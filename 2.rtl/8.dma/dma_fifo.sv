// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_fifo: a block RAM FIFO that shows its oldest word (first word fall
//   through). One word a clock in and out. level counts every word held.
//
//   PLUS_CC_FIFO_HM 1: GateMate's own FIFO controller in one 40K block RAM
//   (CC_FIFO_40K, DS1001 2.4.9), SYNC, SDP, 512 x 80 bits; a second one
//   beside it for words of 81 to 160 bits. Its output register holds the
//   head: a pop reads the next word into it in the same clock.
//
//   PLUS_CC_FIFO_HM 0: the same in the fabric, around a plain block RAM.
//   The head is in registers, as the RAM reads in the clock after its address.
//==========================================================================

module dma_fifo
  import top_pkg::*;
#(
    parameter  int W     = 64,
    parameter  int DEPTH = 256,
    localparam int AW    = $clog2(DEPTH),
    localparam int LW    = $clog2(DEPTH + 3)
) (
    input  logic          clk,
    input  logic          rst_n,
    input  logic          clr,     // empty it
    axis_if.slave         s_axis,  // words in, W bits of tdata a beat
    axis_if.master        m_axis,  // the oldest word out
    output logic [LW-1:0] level
);

  // A word a beat: tdata only, of W bits (the streams' DATA_W). Out: no
  // tkeep, tuser or tlast
  logic         in_vld;
  logic         in_rdy;
  logic [W-1:0] in_dat;
  logic         out_vld;
  logic         out_rdy;
  logic [W-1:0] out_dat;

  assign in_vld        = s_axis.tvalid;
  assign in_dat        = s_axis.tdata;
  assign s_axis.tready = in_rdy;
  assign m_axis.tvalid = out_vld;
  assign m_axis.tdata  = out_dat;
  assign m_axis.tkeep  = '1;
  assign m_axis.tuser  = '0;
  assign m_axis.tlast  = 1'b1;
  assign out_rdy       = m_axis.tready;

  logic  unused_last;  // a word a beat: tlast is not read
  assign unused_last = s_axis.tlast;

  logic push;
  logic pop;

  assign push = in_vld & in_rdy;
  assign pop  = out_vld & out_rdy;

  if (PLUS_CC_FIFO_HM) begin : g_hw
    // ---- CC_FIFO_40K ------------------------------------------------------------------
    // BEWARE (#56): nextpnr does not time the FIFO's F_ ports, so no logic
    // reads its flags. cnt (words held) and hv (one on the output) stand in
    // for its empty flag, on the same clock (DS1001 2.4.9).
    // Reset: F_RST_N "is synchronized into clock domain internally" (DS1001).
    // A flip-flop drives it, and the FIFO is used 3 clocks after it rises.
    // At most DEPTH words of its 512, so level keeps its width.
    localparam int NB = (W > 80) ? 2 : 1;  // blocks side by side, 80 bits each

    logic             f_rst_n;
    logic [      1:0] f_wait;  // clocks since F_RST_N rose
    logic             f_ok;
    logic             hv;  // the head is on the FIFO's output
    logic             rd;  // A_EN: pop the FIFO's next word onto its output
    logic [NB*80-1:0] f_di;
    logic [NB*80-1:0] f_do;
    logic [NB*80-1:0] f_bm;
    logic             f_one;
    logic [   LW-1:0] cnt;

    // not in the clock after a clr either: F_RST_N is low then, f_wait not yet 0
    assign f_ok    = (f_wait == 2'd3) & f_rst_n & ~clr;
    assign in_rdy  = f_ok & (cnt != LW'(DEPTH));
    assign rd      = f_ok & (cnt != LW'(hv)) & (~hv | pop);
    assign out_vld = hv;
    assign out_dat = f_do[W-1:0];
    assign level   = cnt;
    assign f_bm    = '1;
    assign f_one   = 1'b1;

    // the word, padded to the blocks' width
    if (W == NB * 80) begin : g_di_full
      assign f_di = in_dat;
    end
    else begin : g_di_pad
      assign f_di = (NB * 80)'(in_dat);
    end

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        f_rst_n <= 1'b0;
        f_wait  <= '0;
        hv      <= 1'b0;
        cnt     <= '0;
      end
      else begin
        f_rst_n <= ~clr;
        if (!f_rst_n) begin
          f_wait <= '0;
        end
        else if (f_wait != 2'd3) begin
          f_wait <= f_wait + 2'd1;
        end
        if (clr) begin
          hv  <= 1'b0;
          cnt <= '0;
        end
        else begin
          hv  <= rd | (hv & ~pop);
          cnt <= cnt + LW'(push) - LW'(pop);
        end
      end
    end

    CC_FIFO_40K #(
        .RAM_MODE  ("SDP"),
        .FIFO_MODE ("SYNC"),
        .A_WIDTH   (80),
        .B_WIDTH   (80)
    ) u_fifo (
        .A_ECC_1B_ERR          (  /*LINT:OK*/),
        .B_ECC_1B_ERR          (  /*LINT:OK*/),
        .A_ECC_2B_ERR          (  /*LINT:OK*/),
        .B_ECC_2B_ERR          (  /*LINT:OK*/),
        .A_DO                  (f_do[39:0]),
        .B_DO                  (f_do[79:40]),
        .A_CLK                 (clk),
        .A_EN                  (rd),
        .A_DI                  (f_di[39:0]),
        .B_DI                  (f_di[79:40]),
        .A_BM                  (f_bm[39:0]),
        .B_BM                  (f_bm[79:40]),
        .B_CLK                 (clk),
        .B_EN                  (push),
        .B_WE                  (f_one),
        .F_RST_N               (f_rst_n),        // BEWARE (#56): not timed
        .F_ALMOST_FULL_OFFSET  (15'd0),          // BEWARE (#56): not timed
        .F_ALMOST_EMPTY_OFFSET (15'd0),          // BEWARE (#56): not timed
        .F_FULL                (  /*LINT:OK*/),  // BEWARE (#56): not timed
        .F_EMPTY               (  /*LINT:OK*/),  // BEWARE (#56): not timed
        .F_ALMOST_FULL         (  /*LINT:OK*/),  // BEWARE (#56): not timed
        .F_ALMOST_EMPTY        (  /*LINT:OK*/),  // BEWARE (#56): not timed
        .F_RD_ERROR            (  /*LINT:OK*/),  // BEWARE (#56): not timed
        .F_WR_ERROR            (  /*LINT:OK*/),  // BEWARE (#56): not timed
        .F_RD_PTR              (  /*LINT:OK*/),  // BEWARE (#56): not timed
        .F_WR_PTR              (  /*LINT:OK*/)   // BEWARE (#56): not timed
    );

    // bits 80 and up: the same FIFO again, on the same controls
    if (NB > 1) begin : g_hi
      CC_FIFO_40K #(
          .RAM_MODE  ("SDP"),
          .FIFO_MODE ("SYNC"),
          .A_WIDTH   (80),
          .B_WIDTH   (80)
      ) u_fifo (
          .A_ECC_1B_ERR          (  /*LINT:OK*/),
          .B_ECC_1B_ERR          (  /*LINT:OK*/),
          .A_ECC_2B_ERR          (  /*LINT:OK*/),
          .B_ECC_2B_ERR          (  /*LINT:OK*/),
          .A_DO                  (f_do[119:80]),
          .B_DO                  (f_do[159:120]),
          .A_CLK                 (clk),
          .A_EN                  (rd),
          .A_DI                  (f_di[119:80]),
          .B_DI                  (f_di[159:120]),
          .A_BM                  (f_bm[119:80]),
          .B_BM                  (f_bm[159:120]),
          .B_CLK                 (clk),
          .B_EN                  (push),
          .B_WE                  (f_one),
          .F_RST_N               (f_rst_n),        // BEWARE (#56): not timed
          .F_ALMOST_FULL_OFFSET  (15'd0),          // BEWARE (#56): not timed
          .F_ALMOST_EMPTY_OFFSET (15'd0),          // BEWARE (#56): not timed
          .F_FULL                (  /*LINT:OK*/),  // BEWARE (#56): not timed
          .F_EMPTY               (  /*LINT:OK*/),  // BEWARE (#56): not timed
          .F_ALMOST_FULL         (  /*LINT:OK*/),  // BEWARE (#56): not timed
          .F_ALMOST_EMPTY        (  /*LINT:OK*/),  // BEWARE (#56): not timed
          .F_RD_ERROR            (  /*LINT:OK*/),  // BEWARE (#56): not timed
          .F_WR_ERROR            (  /*LINT:OK*/),  // BEWARE (#56): not timed
          .F_RD_PTR              (  /*LINT:OK*/),  // BEWARE (#56): not timed
          .F_WR_PTR              (  /*LINT:OK*/)   // BEWARE (#56): not timed
      );
    end

`ifndef SYNTHESIS
    always @(posedge clk or negedge rst_n) begin : a_rst
      assert (!(rst_n && push && !f_rst_n))
      else begin
        $error("dma_fifo: a word pushed while the FIFO's F_RST_N is low: lost");
      end
    end

    always @(posedge clk) begin : a_depth
      if (DEPTH > 512 || W > 160) begin
        $error("dma_fifo: DEPTH %0d, W %0d: a CC_FIFO_40K holds 512 words of 80 bits, two 160",
               DEPTH, W);
      end
    end
`endif
  end
  else begin : g_fabric
    // ---- In the fabric ------------------------------------------------------------------
    // 2^AW words, as the pointers wrap. DEPTH need not be a power of 2
    // (dma_table: DMA_TABLE_DEPTH + 1); cnt keeps the RAM at DEPTH words,
    // and the head registers hold up to 2 more.
    logic [W-1:0] mem[1 << AW];
    logic [AW-1:0] wp;
    logic [AW-1:0] rp;
    logic [LW-1:0] cnt;  // in the RAM, up to DEPTH: level's width
    logic rd_q;  // a word on its way out of the RAM
    logic [W-1:0] rdata;
    logic [W-1:0] head[2];  // the oldest words outside the RAM
    logic [1:0] h_cnt;
    logic h_rp;
    logic h_wp;
    logic rd;

    assign in_rdy  = (cnt != LW'(DEPTH));
    assign out_vld = (h_cnt != '0);
    assign out_dat = head[h_rp];
    // fetch while the head has room for it, counting the one in flight
    assign rd      = (cnt != '0) & (({1'b0, rd_q} + h_cnt - {1'b0, pop}) < 2'd2);
    assign level   = cnt + LW'(rd_q) + LW'(h_cnt);  // at most DEPTH + 2

    always_ff @(posedge clk) begin
      if (push) begin
        mem[wp] <= in_dat;
      end
      if (rd) begin
        rdata <= (push & (wp == rp)) ? 'x : mem[rp];  // never: a_mem_rw
      end
      if (rd_q) begin
        head[h_wp] <= rdata;
      end
    end

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        wp    <= '0;
        rp    <= '0;
        cnt   <= '0;
        rd_q  <= 1'b0;
        h_cnt <= '0;
        h_rp  <= 1'b0;
        h_wp  <= 1'b0;
      end
      else if (clr) begin
        wp    <= '0;
        rp    <= '0;
        cnt   <= '0;
        rd_q  <= 1'b0;
        h_cnt <= '0;
        h_rp  <= 1'b0;
        h_wp  <= 1'b0;
      end
      else begin
        if (push) begin
          wp <= wp + 1'b1;
        end
        if (rd) begin
          rp <= rp + 1'b1;
        end
        cnt   <= cnt + LW'(push) - LW'(rd);
        rd_q  <= rd;
        h_cnt <= h_cnt + 2'(rd_q) - 2'(pop);
        if (rd_q) begin
          h_wp <= ~h_wp;
        end
        if (pop) begin
          h_rp <= ~h_rp;
        end
      end
    end

`ifndef SYNTHESIS
    // no read-first mode in GateMate block RAM (4.build/README.md)
    always @(posedge clk or negedge rst_n) begin : a_mem_rw
      assert (!(rst_n && push && rd && (wp == rp)))
      else begin
        $error("dma_fifo: a read meets a write at %0d", rp);
      end
    end
`endif
  end

endmodule : dma_fifo

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
