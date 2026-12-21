// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_tx: puts the DMA's TLPs onto TRN TX, sharing the Tx side with the
//   blocks below it (hw_pio, trn_bridge; diagram in dma_top).
//
//   TLPs:
//   - CplD: dma_csr's, whole TLPs on tx_csr (valid on every beat), passed
//     through. They go first in the DMA's turn, so register reads stay quick.
//   - MRd: from dma_tags, 2 beats.
//   - MemWr: a header (wr_*), then wr_dw/2 64-bit data words (wd_*). Host
//     byte A+k is in wd_dat[8k+7:8k]. Behind a 3-DW header the payload is
//     one DW on: each beat takes the next word's low DW and the previous
//     word's high one, and the last beat holds one DW. Behind a 4-DW header
//     each beat is one word, as it comes.
//
//   Header: 3 DWs below 4 GB, 4 DWs at 4 GB and above (PLUS_DMA_ADDR64
//   only), as in LitePCIe (Base 2.1, 2.2.4.1).
//
//   Requests come cut by dma_table (a_cmd checks them).
//
//   Sharing: trn_bridge sends a TLP whole once it starts, so the DMA takes
//   the Tx side only between TLPs, as hw_pio does. It shows the blocks below
//   no Tx room (free_words 0), and waits 3 clocks for a TLP they may just
//   have started and for the one in flight to end. Then it sends up to
//   BURST TLPs, and gives the Tx side back for at least WINDOW clocks.
//   The turn ends after 3 clocks with nothing to send, and after the TLP
//   under way when a read went below (dn_req): its Completion waits there.
//
//   Backlog: a MemWr starts only while the TL's TX queue holds fewer than
//   BACKLOG largest TLPs. More would only make the MRds, and every
//   Completion behind them, wait (D2a).
//
//   Reads: an MRd starts only with a non-posted header credit for it
//   (fc_nph). One queued in the TL without a credit would wait at its head,
//   and so would every write and Completion behind it (2.4.1, Table 2-34
//   A3, D3).
//==========================================================================

module dma_tx
  import top_pkg::*;
  import dll_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
#(
    parameter  int MAX_DW  = DMA_MAX_DW,         // largest MRd: MRRS 512 bytes
    parameter  int BURST   = DMA_TX_BURST,       // DMA TLPs a turn
    parameter  int WINDOW  = DMA_TX_WINDOW,      // clocks the Tx side is back below
    parameter  int BACKLOG = DMA_TX_BACKLOG,     // largest TLPs queued in the TL; 0: no limit
    localparam int CW      = $clog2(MAX_DW) + 1
) (
    input  logic               clk,
    input  logic               rst_n,
    input  pcie_id_t           requester_id,  // cfg.id
    input  logic               bme,           // Bus Master Enable: MRd and MemWr may go
    input  logic               dn_req,        // a read went to the blocks below
    input  logic      [7:0]    fc_nph,        // NP header credits for a request (cfg.fc_nph)
    input  logic               nph_in,        // a request the TL took, not in fc_nph yet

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
  logic [1:0] gap;  // idle clocks in the DMA's turn
  typedef logic [$clog2(WINDOW + 1)-1:0] win_t;
  typedef logic [$clog2(BURST + 1)-1:0] ntlp_t;
  localparam win_t  WIN_SET  = win_t'(WINDOW);
  localparam ntlp_t TLP_LAST = ntlp_t'(BURST - 1);  // the turn's last TLP

  win_t  win;
  ntlp_t n_tlp;
  logic  dn_mid;  // a TLP from below is in flight
  logic  pend;

  // The queue's room for BACKLOG largest TLPs gone: 511 - BACKLOG x 34 beats at MPS 256
  localparam int Q_BEATS = (1 << TRN_TX_ADDR_W) - 1;
  logic wr_room;  // the backlog has room
  if (BACKLOG == 0) begin : g_no_backlog
    assign wr_room = 1'b1;
  end
  else begin : g_backlog
    localparam trn_words_t FREE_MIN = trn_words_t'(Q_BEATS - BACKLOG * TRN_TLP_MAX_BEATS);
    assign wr_room = (tx_tl.free_words >= FREE_MIN);
  end

  // Bus Master Enable clear: no Memory Requests (Base 2.1, 7.5.1.1). The TL
  // drops one at the head of its TX queue (tlp_tx). So no MRd or MemWr starts
  // here while it is clear, and none is lost here. A TLP under way ends, and
  // dma_csr's CplDs still go.
  logic  hold;  // no new MRd or MemWr
  logic  wr_go;  // a MemWr may start
  logic  mrd_go;  // an MRd may start
  logic  rd_ok;  // ... it has a credit (below)
  assign hold   = ~bme;
  assign wr_go  = wr_vld & wr_room;
  assign mrd_go = mrd_vld & rd_ok;
  assign pend   = (~hold & (mrd_go | wr_go)) | tx_csr.vld;

  // A read's credit: fc_nph above the requests not in it yet. The TL counts
  // a request 3 clocks after its first beat, ours or one from below. It
  // shows each a clock after its first beat (nph_in), decoded from its own
  // flops; np_fly holds it a clock more. Nothing is decoded here from the Tx
  // data: hw_pio's block RAM drives it. A read that waits ends the turn, and
  // the writes go on.
  //
  // nph_in itself need not count. An MRd is picked only after a clock with
  // no first beat: a TLP has 2 beats or more, and the DMA takes the Tx side
  // only after a clock with none from below (a_np_pick). nph_in comes from
  // the TL's decode, too late for the pick's fan-out: only np_fly takes it.
  logic np_fly;  // nph_in a clock ago: a first beat 2 clocks ago

  assign rd_ok = ~fc_nph[7] & (fc_nph > 8'(np_fly));

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      np_fly <= 1'b0;
    end
    else begin
      np_fly <= nph_in;
    end
  end

  // A read went below: the turn ends after its TLP. Cleared when they
  // start a TLP, or when they let a whole turn go by without one.
  logic dn_want;
  logic dn_armed;  // dn_want was set as their turn began
  logic dn_sent;  // they started a TLP in their turn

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
  assign pick_mrd = (st == S_DMA) & (b == B_IDLE) & ~hold & mrd_go & (~wr_go | last_wr) & ~pick_csr;
  assign pick_wr = (st == S_DMA) & (b == B_IDLE) & ~hold & wr_go & ~pick_mrd & ~pick_csr;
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

  // MemWr, 3-DW header: beats 1 .. n_dw/2 take a word; the last one
  // (n_dw/2 + 1) takes the carry.
  // 4-DW header: beat 1 is DW2 and DW3; beats 2 .. n_dw/2 + 1 take a word.
  // MRd: beats 0 and 1.
  // Both flags are set a beat ahead, from flops: TRN TX valid comes quick.
  logic word_q;  // this beat takes a word
  logic end_q;  // this beat is the MRd's or MemWr's last

  assign b_word = word_q;
  always_comb begin
    unique case (b)
      B_MRD:   b_eof = end_q;
      B_WR:    b_eof = end_q;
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
      gap      <= '0;
      win      <= '0;
      n_tlp    <= '0;
      dn_mid   <= 1'b0;
      dn_want  <= 1'b0;
      dn_armed <= 1'b0;
      dn_sent  <= 1'b0;
      b        <= B_IDLE;
      last_wr  <= 1'b0;
      j        <= '0;
      word_q   <= 1'b0;
      end_q    <= 1'b0;
      n_dw     <= '0;
      tag      <= '0;
      addr     <= '0;
      carry    <= '0;
    end
    else begin
      if (conn && tx_dn.vld && tx_tl.rdy) begin
        dn_mid <= ~tx_dn.eof;
      end
      if (conn && tx_dn.vld && tx_dn.sof && tx_tl.rdy) begin
        dn_sent <= 1'b1;
      end
      if (dn_req) begin
        dn_want  <= 1'b1;
        dn_armed <= 1'b0;  // a new read: it gets a turn of its own
      end
      else if (conn && tx_dn.vld && tx_dn.sof) begin
        dn_want <= 1'b0;
      end
      else if (st == S_HOLD && hold_cnt == 2'd3 && !dn_mid && !tx_dn.vld
               && dn_armed && !dn_sent) begin
        dn_want <= 1'b0;  // their turn went by without a TLP: the read was not theirs to answer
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
            st       <= S_DMA;
            n_tlp    <= '0;
            dn_armed <= 1'b0;
          end
        end
        S_DMA: begin
          gap <= '0;
          if (b == B_IDLE && !pend) begin  // nothing more to send, for now
            if (gap == 2'd2) begin
              st       <= S_DN;
              win      <= WIN_SET;
              dn_armed <= dn_want & ~dn_req;
              dn_sent  <= 1'b0;
            end
            else begin
              gap <= gap + 2'd1;
            end
          end
          else if (b_go && b_eof) begin
            if (n_tlp < TLP_LAST && !dn_want) begin
              n_tlp <= n_tlp + 1'b1;
            end
            else begin
              st       <= S_DN;
              win      <= WIN_SET;
              dn_armed <= dn_want & ~dn_req;
              dn_sent  <= 1'b0;
            end
          end
        end
        default: st <= S_DN;
      endcase

      // the TLP being built
      if (pick_csr) begin
        b      <= B_CSR;
        j      <= '0;
        word_q <= 1'b0;
        end_q  <= 1'b0;
      end
      else if (pick_mrd || pick_wr) begin
        b       <= pick_mrd ? B_MRD : B_WR;
        last_wr <= pick_wr;
        j       <= '0;
        word_q  <= 1'b0;
        end_q   <= 1'b0;
        n_dw    <= pick_mrd ? mrd_dw : wr_dw;
        tag     <= mrd_tag;
        addr    <= pick_mrd ? mrd_addr[31:2] : wr_addr[31:2];
      end
      else if (b_go) begin
        j      <= j + cnt_t'(1);
        // the flags of beat j + 1
        word_q <= ~b_eof & (b == B_WR) & (a4 ? (j != '0) : (j < (n_dw >> 1)));
        end_q  <= (b == B_MRD) ? (j == '0) : (j == (n_dw >> 1));
        if (b_word) begin
          carry <= dw_byte_swap(wd_dat[63:32]);
        end
        if (b_eof) begin
          b <= B_IDLE;
        end
      end
    end
  end

  // the address's upper half sets the header size (above)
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

  always @(posedge clk or negedge rst_n) begin : a_np_pick
    assert (!(rst_n && pick_mrd && nph_in))
    else begin
      $error("dma_tx: an MRd picked a clock after a request's first beat (rd_ok)");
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
