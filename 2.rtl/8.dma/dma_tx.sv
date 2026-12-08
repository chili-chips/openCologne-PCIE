// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_tx: the DMA's TLPs onto TRN TX, and the Tx side shared with what
//   sits below it (hw_pio, trn_bridge):
//
//     TL <--tx_tl-- dma_tx <--tx_dn-- hw_pio <-- trn_bridge <-- SOC
//                     ^-- MRd (dma_tags), MemWr (the Writer), CplD (dma_csr)
//
//   - CplD: dma_csr's, whole TLPs on tx_csr (valid on every beat), passed
//     through; first in the DMA's turn, so register reads stay quick.
//   - pause: no new MRd or MemWr (CplDs still go). The TL sends an MSI only
//     once its user TX queue is empty (cpl_gen app_idle); a DMA that never
//     stops would starve it.
//   - MRd: from dma_tags, a 3-DW or 4-DW header, 2 beats.
//   - MemWr: a header (wr_*), then wr_dw/2 64-bit data words (wd_*), host
//     byte A+k in wd_dat[8k+7:8k]. Behind a 3-DW header the payload sits
//     one DW on: each beat takes the next word's low DW and the word
//     before's high one, and the last beat holds one DW. Behind a 4-DW
//     header each beat is one word, as it comes.
//   - The header: 3 DWs below 4 GB, 4 DWs at 4 GB and above, as LitePCIe
//     does (Base 2.1, 2.2.4.1: below 4 GB a Requester must use the 3-DW
//     format). 4 DWs only with PLUS_DMA_ADDR64 (DMA_ADDR_W 64).
//   - Addresses 8-byte aligned, an even number of DWs; a MemWr at most
//     Max_Payload_Size and inside a 4 KB page, as LitePCIe's Splitter makes
//     them. TC 0, no attributes, all bytes on.
//   - Sharing: trn_bridge sends a TLP whole once it starts, so the DMA
//     takes the Tx side only between TLPs. As hw_pio does: it shows the
//     ones below no Tx room (free_words 0), waits 3 clocks for a TLP they
//     may just have started, and for the one in flight to end. Then it
//     sends up to BURST TLPs, and gives the Tx side back for at least
//     WINDOW clocks, so the SOC and hw_pio get their turn.
//==========================================================================

module dma_tx
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
#(
    parameter  int MAX_DW = DMA_MAX_DW,         // largest MRd: MRRS 512 bytes
    parameter  int BURST  = DMA_TX_BURST,       // DMA TLPs a turn
    parameter  int WINDOW = DMA_TX_WINDOW,      // clocks the Tx side is back below
    localparam int CW     = $clog2(MAX_DW) + 1
) (
    input  logic               clk,
    input  logic               rst_n,
    input  pcie_id_t           requester_id,  // cfg.id
    input  logic               pause,         // an MSI waits: no new MRd or MemWr
    input  logic               bme,           // Bus Master Enable: MRd and MemWr may go

    input  logic               mrd_vld,
    output logic               mrd_rdy,
    input  dma_addr_t          mrd_addr,
    input  logic      [CW-1:0] mrd_dw,
    input  logic      [   7:0] mrd_tag,

    input  logic               wr_vld,
    output logic               wr_rdy,
    input  dma_addr_t          wr_addr,
    input  logic      [CW-1:0] wr_dw,
    input  logic               wd_vld,
    output logic               wd_rdy,
    input  logic      [  63:0] wd_dat,

    trn_tx_if.dst              tx_csr,        // dma_csr's CplDs
    trn_tx_if.src              tx_tl,         // to the TL
    trn_tx_if.dst              tx_dn          // from hw_pio / trn_bridge
);

  typedef logic [CW-1:0] cnt_t;

  // ---- Who has the Tx side ------------------------------------------------

  typedef enum logic [1:0] {
    S_DN   = 2'd0,  // the ones below
    S_HOLD = 2'd1,  // the ones below, no new TLP: wait for a boundary
    S_DMA  = 2'd2   // the DMA
  } own_e;

  own_e       st;
  logic [1:0] hold_cnt;
  typedef logic [$clog2(WINDOW + 1)-1:0] win_t;
  typedef logic [$clog2(BURST + 1)-1:0] ntlp_t;
  localparam win_t  WIN_SET  = win_t'(WINDOW);
  localparam ntlp_t TLP_LAST = ntlp_t'(BURST - 1);  // the turn's last TLP

  win_t  win;
  ntlp_t n_tlp;
  logic  dn_mid;  // a TLP from below is in flight
  logic  pend;

  // Bus Master Enable clear: "the PCI Express Function is not allowed to issue any
  // Memory or I/O Requests" (Base 2.1, 7.5.1.1). The TL holds such a request at the
  // head of its TX queue until the bit is set, and so every TLP behind it: the
  // CplDs of dma_csr and the SOC too, which may not pass a posted MemWr (2.4.1,
  // D2a). So no MRd or MemWr is started here while it is clear; a TLP under way
  // ends. dma_csr's CplDs still go
  logic  hold;  // no new MRd or MemWr
  assign hold = pause | ~bme;
  assign pend = (~hold & (mrd_vld | wr_vld)) | tx_csr.vld;

  // ---- The DMA's TLPs ---------------------------------------------------------

  typedef enum logic [1:0] {
    B_IDLE = 2'd0,
    B_MRD  = 2'd1,
    B_WR   = 2'd2,
    B_CSR  = 2'd3   // dma_csr's CplD, passed through
  } build_e;

  build_e           b;
  logic             pick_csr;
  logic             pick_mrd;
  logic             pick_wr;
  logic             last_wr;  // the last TLP was a MemWr: an MRd goes first next
  cnt_t             j;  // the beat
  cnt_t             n_dw;  // its payload DWs (MemWr), or the read's (MRd)
  logic             hdr_beat;
  logic      [ 7:0] tag;  // the MRd's
  logic      [29:0] addr;  // its address [31:2]
  logic      [31:0] addr_hi;  // ... [63:32]
  logic             a4;  // a 4-DW header: the address is 4 GB or above
  hdr_dw01_t        h01;  // the header, from what is kept of the TLP
  dw2_t             h2;
  logic      [31:0] carry;  // the high DW of the last data word
  logic      [63:0] beat;  // first DW in [31:0]
  logic             b_vld;
  logic             b_eof;
  logic             b_word;  // this beat takes a data word
  logic             b_go;  // a beat moves

  assign pick_csr = (st == S_DMA) & (b == B_IDLE) & tx_csr.vld;
  assign pick_mrd = (st == S_DMA)
                  & (b == B_IDLE)
                  & ~hold
                  & mrd_vld
                  & (~wr_vld | last_wr)
                  & ~pick_csr;
  assign pick_wr = (st == S_DMA) & (b == B_IDLE) & ~hold & wr_vld & ~pick_mrd & ~pick_csr;
  assign mrd_rdy = pick_mrd;
  assign wr_rdy = pick_wr;

  // 3-DW or 4-DW header, all bytes on (2 DWs or more), TC 0, no attributes
  always_comb begin
    h01 = '0;
    if (a4) begin
      h01.dw0.fmt = (b == B_MRD) ? TLP_FMT_4DW : TLP_FMT_4DW_DATA;
    end
    else begin
      h01.dw0.fmt = (b == B_MRD) ? TLP_FMT_3DW : TLP_FMT_3DW_DATA;
    end
    h01.dw0.tlp_type         = TLP_TYPE_MEM;
    h01.dw0.length           = tlp_len_t'(n_dw);
    h01.dw1.req.requester_id = requester_id;
    h01.dw1.req.tag          = (b == B_MRD) ? tag : 8'h00;
    h01.dw1.req.first_be     = 4'hF;
    h01.dw1.req.last_be      = 4'hF;
    h2                       = '0;
    h2.addr_lo.addr          = addr;
  end

  // MemWr, 3-DW header: beats 1 .. n_dw/2 take a word, the last one (n_dw/2
  // + 1) the carry. 4-DW header: beat 1 is DW2 and DW3, beats 2 .. n_dw/2 + 1
  // take a word
  assign b_word = (b == B_WR) & (j != '0) & (a4 ? (j != cnt_t'(1)) : (j <= (n_dw >> 1)));
  always_comb begin
    unique case (b)
      B_MRD:   b_eof = (j == cnt_t'(1));
      B_WR:    b_eof = (j == (n_dw >> 1) + cnt_t'(1));
      B_CSR:   b_eof = tx_csr.eof;
      default: b_eof = 1'b0;
    endcase
  end
  assign b_vld  = (b == B_CSR) ? tx_csr.vld : ((b != B_IDLE) & (~b_word | wd_vld));
  assign b_go   = b_vld & tx_tl.rdy;
  assign wd_rdy = b_word & tx_tl.rdy;

  always_comb begin
    beat = '0;
    if (j == '0) begin
      beat = h01;
    end
    else if (a4 && (j == cnt_t'(1))) begin  // DW2 Address[63:32], DW3 Address[31:2]
      beat = {h2, addr_hi};
    end
    else if (a4) begin
      beat = {dw_byte_swap(wd_dat[63:32]), dw_byte_swap(wd_dat[31:0])};
    end
    else if (b == B_MRD) begin
      beat = {32'h0, h2};
    end
    else if (j == cnt_t'(1)) begin
      beat = {dw_byte_swap(wd_dat[31:0]), h2};
    end
    else if (b_word) begin
      beat = {dw_byte_swap(wd_dat[31:0]), carry};
    end
    else begin
      beat = {32'h0, carry};
    end
  end

  // ---- TRN TX --------------------------------------------------------------

  logic conn;  // the ones below are on tx_tl

  assign conn              = (st != S_DMA);
  assign hdr_beat          = (j == '0);

  assign tx_tl.dat         = conn ? tx_dn.dat : (b == B_CSR) ? tx_csr.dat : trn_dw_swap(beat);
  assign tx_tl.sof         = conn ? tx_dn.sof : (b_vld & hdr_beat);
  assign tx_tl.eof         = conn ? tx_dn.eof : b_eof;
  assign tx_tl.vld         = conn ? tx_dn.vld : b_vld;
  assign tx_dn.rdy         = conn & tx_tl.rdy;
  assign tx_csr.rdy        = ~conn & (b == B_CSR) & tx_tl.rdy;
  assign tx_csr.free_words = '0;  // not used: dma_csr holds its CplD until rdy
  assign tx_dn.free_words  = (st == S_DN) ? tx_tl.free_words : '0;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st       <= S_DN;
      hold_cnt <= '0;
      win      <= '0;
      n_tlp    <= '0;
      dn_mid   <= 1'b0;
      b        <= B_IDLE;
      last_wr  <= 1'b0;
      j        <= '0;
      n_dw     <= '0;
      tag      <= '0;
      addr     <= '0;
      carry    <= '0;
    end
    else begin
      if (conn && tx_dn.vld && tx_tl.rdy) begin
        dn_mid <= ~tx_dn.eof;
      end

      unique case (st)
        S_DN: begin
          hold_cnt <= '0;
          if (win != '0) begin
            win <= win - 1'b1;
          end
          else if (pend) begin
            st <= S_HOLD;
          end
        end
        S_HOLD: begin
          if (hold_cnt != 2'd3) begin
            hold_cnt <= hold_cnt + 2'd1;
          end
          else if (!dn_mid && !tx_dn.vld) begin
            st    <= S_DMA;
            n_tlp <= '0;
          end
        end
        S_DMA: begin
          if (b == B_IDLE && !pend) begin  // nothing more to send
            st  <= S_DN;
            win <= WIN_SET;
          end
          else if (b_go && b_eof) begin
            if ((n_tlp < TLP_LAST) && pend) begin
              n_tlp <= n_tlp + 1'b1;
            end
            else begin
              st  <= S_DN;
              win <= WIN_SET;
            end
          end
        end
        default: st <= S_DN;
      endcase

      // the TLP being built
      if (pick_csr) begin
        b <= B_CSR;
        j <= '0;
      end
      else if (pick_mrd || pick_wr) begin
        b       <= pick_mrd ? B_MRD : B_WR;
        last_wr <= pick_wr;
        j       <= '0;
        n_dw    <= pick_mrd ? mrd_dw : wr_dw;
        tag     <= mrd_tag;
        addr    <= pick_mrd ? mrd_addr[31:2] : wr_addr[31:2];
      end
      else if (b_go) begin
        j <= j + cnt_t'(1);
        if (b_word) begin
          carry <= dw_byte_swap(wd_dat[63:32]);
        end
        if (b_eof) begin
          b <= B_IDLE;
        end
      end
    end
  end

  // The address's upper half, and the header size it calls for: 3 DWs below
  // 4 GB, 4 DWs at or above (Base 2.1, 2.2.4.1: "For Addresses below 4 GB,
  // Requesters must use the 32-bit format")
  if (PLUS_DMA_ADDR64) begin : g_a64
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        addr_hi <= '0;
        a4      <= 1'b0;
      end
      else if (pick_mrd || pick_wr) begin
        addr_hi <= pick_mrd ? mrd_addr[63:32] : wr_addr[63:32];
        a4      <= pick_mrd ? (mrd_addr[63:32] != '0) : (wr_addr[63:32] != '0);
      end
    end
  end
  else begin : g_a32
    assign addr_hi = '0;
    assign a4      = 1'b0;
  end

`ifndef SYNTHESIS
  always @(posedge clk or negedge rst_n) begin : a_cmd
    assert (!(rst_n && pick_mrd && (mrd_dw < cnt_t'(2) || mrd_dw[0] || mrd_addr[2:0] != 3'd0)))
    else begin
      $error("dma_tx: an MRd of %0d DWs at 0x%08h: 8-byte aligned, 2 DWs or more, even", mrd_dw,
             mrd_addr);
    end
    assert (!(rst_n && pick_wr && (wr_dw < cnt_t'(2) || wr_dw[0] || wr_addr[2:0] != 3'd0
                    || (wr_addr[11:0] + 13'({wr_dw, 2'b00}) > 13'h1000))))
    else begin
      $error("dma_tx: a MemWr of %0d DWs at 0x%08h: 8-byte aligned, even, inside a 4 KB page",
             wr_dw, wr_addr);
    end
  end

  always @(posedge clk or negedge rst_n) begin : a_csr_sof
    assert (!(rst_n && pick_csr && !tx_csr.sof))
    else begin
      $error("dma_tx: a CplD from dma_csr without sof on its first beat");
    end
  end

  always @(posedge clk or negedge rst_n) begin : a_dn_lost
    assert (!(rst_n && !conn && tx_dn.vld))
    else begin
      $error("dma_tx: a beat from below while the DMA has the Tx side");
    end
  end
`endif

endmodule : dma_tx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
