// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_tx: puts the DMA's TLPs onto the TX stream, sharing it with the
//   blocks below it (hw_pio, trn_bridge; diagram in dma_top).
//
//   TLPs:
//   - CplD: dma_csr's, whole TLPs on tx_csr (tvalid on every beat), passed
//     through. They go first in the DMA's turn, so register reads stay quick.
//   - MRd: from dma_tags, 2 beats.
//   - MemWr: a header (s_axis_wr), then wr.dw / 2 64-bit data words (s_axis_wd). Host
//     byte A+k is in wd[8k+7:8k]. Behind a 3-DW header the payload is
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
//   no Tx room (tx_dn_free 0), and waits 3 clocks for a TLP they may just
//   have started and for the one in flight to end. Then it sends up to
//   BURST TLPs, and gives the Tx side back for at least WINDOW clocks.
//   MemWr payload counts too: the turn ends once it reaches BURST_BYTES.
//   That caps the turn's time on the line at any MPS: 6 MemWr of 256
//   bytes, 3 of 512. At 128 and 256 the TLP count ends it first.
//   The turn ends after 3 clocks with nothing to send, and after the TLP
//   under way when a read went below (dn_req): its Completion waits there.
//
//   MRds first: an MRd that may go is picked before a MemWr. It is 2 beats,
//   and dma_tags holds 8 at most. So the reads keep up with the writes when
//   they are smaller (MRRS below MPS), and host to EP does not starve while
//   EP to host runs.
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
  import dma_pkg::*;
#(
    parameter int BURST       = DMA_TX_BURST,        // DMA TLPs a turn
    parameter int BURST_BYTES = DMA_TX_BURST_BYTES,  // ... MemWr bytes a turn
    parameter int WINDOW      = DMA_TX_WINDOW,       // clocks the Tx side is back below
    parameter int BACKLOG     = DMA_TX_BACKLOG       // largest TLPs queued in the TL; 0: no limit
) (
    input  logic       clk,
    input  logic       rst_n,
    input  pcie_id_t   id,          // cfg.id: our Requester ID
    input  logic       bme,         // Bus Master Enable: MRd and MemWr may go
    input  logic       dn_req,      // a read went to the blocks below
    input  fc_hdr_t    fc_nph,      // NP header credits for a request (cfg.fc_nph)
    input  logic       nph_in,      // a request the TL took, not in fc_nph yet

    axis_if.slave      s_axis_mrd,  // from dma_tags (dma_mrd_t)
    axis_if.slave      s_axis_wr,   // the Writer's MemWr (dma_req_t) ...
    axis_if.slave      s_axis_wd,   // ... and its data (dma_word_t)

    axis_if.slave      tx_csr,      // dma_csr's CplDs
    axis_if.master     tx_tl,       // to the TL
    input  trn_words_t tx_tl_free,  // the TL's free TX beats
    axis_if.slave      tx_dn,       // from hw_pio / trn_bridge
    output trn_words_t tx_dn_free   // ... as they may see them
);

  typedef dma_dw_t cnt_t;

  // the streams' words
  dma_mrd_t  mrd;
  dma_req_t  wr;
  dma_word_t wd;

  assign mrd = dma_mrd_t'(s_axis_mrd.tdata);
  assign wr  = dma_req_t'(s_axis_wr.tdata);
  assign wd  = s_axis_wd.tdata;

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

  // MemWr DWs in the turn, counted as each is picked: one more largest
  // MemWr past BURST_BYTES at most
  localparam int    BURST_DW = BURST_BYTES / 4;
  typedef logic [$clog2(BURST_DW + PCIE_MPS_BYTES / 4)-1:0] turn_dw_t;
  localparam turn_dw_t TURN_DW = turn_dw_t'(BURST_DW);

  win_t     win;
  ntlp_t    n_tlp;
  turn_dw_t n_wdw;  // MemWr DWs picked in this turn
  logic     dn_mid;  // a TLP from below is in flight
  logic     pend;

  // The queue's room for BACKLOG largest TLPs gone: 511 - BACKLOG x 34 beats at MPS 256
  localparam int Q_BEATS = (1 << TRN_TX_ADDR_W) - 1;
  logic wr_room;  // the backlog has room
  if (BACKLOG == 0) begin : g_no_backlog
    assign wr_room = 1'b1;
  end
  else begin : g_backlog
    localparam trn_words_t FREE_MIN = trn_words_t'(Q_BEATS - BACKLOG * TRN_TLP_MAX_BEATS);
    assign wr_room = (tx_tl_free >= FREE_MIN);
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
  assign wr_go  = s_axis_wr.tvalid & wr_room;
  assign mrd_go = s_axis_mrd.tvalid & rd_ok;
  assign pend   = (~hold & (mrd_go | wr_go)) | tx_csr.tvalid;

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
  cnt_t             j;  // the beat
  cnt_t             n_dw;  // its payload DWs (MemWr), or the read's (MRd)
  tlp_tag_t         tag;  // the MRd's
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

  assign pick_csr          = (st == S_DMA) & (b == B_IDLE) & tx_csr.tvalid;
  assign pick_mrd          = (st == S_DMA) & (b == B_IDLE) & ~hold & mrd_go & ~pick_csr;
  assign pick_wr           = (st == S_DMA) & (b == B_IDLE) & ~hold & wr_go & ~pick_mrd & ~pick_csr;
  assign s_axis_mrd.tready = pick_mrd;
  assign s_axis_wr.tready  = pick_wr;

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
    h01.dw1.req.requester_id = id;
    h01.dw1.req.tag          = (b == B_MRD) ? tag : '0;
    h01.dw1.req.first_be     = 4'hF;
    h01.dw1.req.last_be      = 4'hF;
    h2                       = '0;
    h2.addr_lo.addr          = addr;
  end

  // MemWr, 3-DW header: beats 1 .. n_dw/2 take a word; the last one
  // (n_dw/2 + 1) takes the carry.
  // 4-DW header: beat 1 is DW2 and DW3; beats 2 .. n_dw/2 + 1 take a word.
  // MRd: beats 0 and 1.
  // Both flags are set a beat ahead, from flops: tx_tl.tvalid comes quick.
  logic word_q;  // this beat takes a word
  logic end_q;  // this beat is the MRd's or MemWr's last

  assign b_word = word_q;
  always_comb begin
    unique case (b)
      B_MRD:   b_eof = end_q;
      B_WR:    b_eof = end_q;
      B_CSR:   b_eof = tx_csr.tlast;
      default: b_eof = 1'b0;
    endcase
  end
  assign b_vld = (b == B_CSR) ? tx_csr.tvalid : ((b != B_IDLE) & (~b_word | s_axis_wd.tvalid));
  assign b_go = b_vld & tx_tl.tready;
  assign s_axis_wd.tready = b_word & tx_tl.tready;

  always_comb begin
    beat = '0;
    if (j == '0) begin
      beat = h01;
    end
    else if (a4 && (j == cnt_t'(1))) begin  // DW2 Address[63:32], DW3 Address[31:2]
      beat = {h2, addr_hi};
    end
    else if (a4) begin
      beat = {dw_byte_swap(wd[63:32]), dw_byte_swap(wd[31:0])};
    end
    else if (b == B_MRD) begin
      beat = {32'h0, h2};
    end
    else if (j == cnt_t'(1)) begin
      beat = {dw_byte_swap(wd[31:0]), h2};
    end
    else if (b_word) begin
      beat = {dw_byte_swap(wd[31:0]), carry};
    end
    else begin
      beat = {32'h0, carry};
    end
  end

  // ---- The TX stream ----------------------------------------------------

  logic conn;  // the ones below are on tx_tl
  logic dn_sof;  // ... and a TLP of theirs starts

  // our MRd and MemWr: marked the DMA's, so the TL knows whose a drop is
  localparam core_tx_user_t OWN_USER = '{dma: 1'b1};

  assign conn          = (st != S_DMA);
  assign dn_sof        = tx_dn.tvalid & ~dn_mid;

  assign tx_tl.tdata   = conn ? tx_dn.tdata : (b == B_CSR) ? tx_csr.tdata : beat;
  assign tx_tl.tkeep   = conn ? tx_dn.tkeep : (b == B_CSR) ? tx_csr.tkeep : '1;
  assign tx_tl.tuser   = conn ? tx_dn.tuser : (b == B_CSR) ? tx_csr.tuser : OWN_USER;
  assign tx_tl.tlast   = conn ? tx_dn.tlast  : b_eof;
  assign tx_tl.tvalid  = conn ? tx_dn.tvalid : b_vld;
  assign tx_dn.tready  = conn & tx_tl.tready;
  assign tx_csr.tready = ~conn & (b == B_CSR) & tx_tl.tready;
  assign tx_dn_free    = (st == S_DN) ? tx_tl_free : '0;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st       <= S_DN;
      hold_cnt <= '0;
      gap      <= '0;
      win      <= '0;
      n_tlp    <= '0;
      n_wdw    <= '0;
      dn_mid   <= 1'b0;
      dn_want  <= 1'b0;
      dn_armed <= 1'b0;
      dn_sent  <= 1'b0;
      b        <= B_IDLE;
      j        <= '0;
      word_q   <= 1'b0;
      end_q    <= 1'b0;
      n_dw     <= '0;
      tag      <= '0;
      addr     <= '0;
      carry    <= '0;
    end
    else begin
      if (conn && tx_dn.tvalid && tx_tl.tready) begin
        dn_mid <= ~tx_dn.tlast;
      end
      if (conn && dn_sof && tx_tl.tready) begin
        dn_sent <= 1'b1;
      end
      if (dn_req) begin
        dn_want  <= 1'b1;
        dn_armed <= 1'b0;  // a new read: it gets a turn of its own
      end
      else if (conn && dn_sof) begin
        dn_want <= 1'b0;
      end
      else if (st == S_HOLD && hold_cnt == 2'd3 && !dn_mid && !tx_dn.tvalid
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
          else if (!dn_mid && !tx_dn.tvalid) begin
            st       <= S_DMA;
            n_tlp    <= '0;
            n_wdw    <= '0;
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
            if (n_tlp < TLP_LAST && n_wdw < TURN_DW && !dn_want) begin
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
        b      <= pick_mrd ? B_MRD : B_WR;
        j      <= '0;
        word_q <= 1'b0;
        end_q  <= 1'b0;
        n_dw   <= pick_mrd ? mrd.dw : wr.dw;
        if (pick_wr) begin
          n_wdw <= n_wdw + turn_dw_t'(wr.dw);
        end
        tag  <= mrd.tag;
        addr <= pick_mrd ? mrd.addr[31:2] : wr.addr[31:2];
      end
      else if (b_go) begin
        j      <= j + cnt_t'(1);
        // the flags of beat j + 1
        word_q <= ~b_eof & (b == B_WR) & (a4 ? (j != '0) : (j < (n_dw >> 1)));
        end_q  <= (b == B_MRD) ? (j == '0) : (j == (n_dw >> 1));
        if (b_word) begin
          carry <= dw_byte_swap(wd[63:32]);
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
        addr_hi <= pick_mrd ? mrd.addr[63:32] : wr.addr[63:32];
        a4      <= pick_mrd ? (mrd.addr[63:32] != '0) : (wr.addr[63:32] != '0);
      end
    end
  end
  else begin : g_a32
    assign addr_hi = '0;
    assign a4      = 1'b0;
  end

`ifndef SYNTHESIS
  always @(posedge clk or negedge rst_n) begin : a_cmd
    assert (!(rst_n && pick_mrd && (mrd.dw < cnt_t'(2) || mrd.dw[0] || mrd.addr[2:0] != 3'd0)))
    else begin
      $error("dma_tx: an MRd of %0d DWs at 0x%08h: 8-byte aligned, 2 DWs or more, even", mrd.dw,
             mrd.addr);
    end
    assert (!(rst_n && pick_wr
        && (wr.dw < cnt_t'(2) || wr.dw[0] || wr.addr[2:0] != 3'd0
            || (wr.addr[11:0] + 13'({wr.dw, 2'b00}) > 13'h1000))))
    else begin
      $error("dma_tx: a MemWr of %0d DWs at 0x%08h: 8-byte aligned, even, inside a 4 KB page",
             wr.dw, wr.addr);
    end
  end

  // a CplD from dma_csr under way
  logic csr_mid;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      csr_mid <= 1'b0;
    end
    else if (tx_csr.tvalid && tx_csr.tready) begin
      csr_mid <= ~tx_csr.tlast;
    end
  end

  always @(posedge clk or negedge rst_n) begin : a_csr_sof
    assert (!(rst_n && pick_csr && csr_mid))
    else begin
      $error("dma_tx: a CplD from dma_csr picked up inside a TLP");
    end
  end

  always @(posedge clk or negedge rst_n) begin : a_np_pick
    assert (!(rst_n && pick_mrd && nph_in))
    else begin
      $error("dma_tx: an MRd picked a clock after a request's first beat (rd_ok)");
    end
  end

  always @(posedge clk or negedge rst_n) begin : a_dn_lost
    assert (!(rst_n && !conn && tx_dn.tvalid))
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
