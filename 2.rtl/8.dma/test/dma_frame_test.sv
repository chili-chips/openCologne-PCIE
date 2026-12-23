// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_frame_test: the DMA test (top_pkg PLUS_DMA_TEST). A generator in
//   front of the DMA Writer (EP -> host), a checker behind the Reader
//   (host -> EP), and their registers. Each direction runs alone at full
//   rate, or both at once. Host side: 6.test/1.sw/host/dma-frame-test.
//
//   Idea and first seed: Goran Mahovlic (Intergalaktik), PLUS_DMA_FRAMESRC:
//   a frame source in front of the DMA Writer and a host checker.
//
//   Registers, BAR0 0xC800 (dma_csr), offset in the bank:
//     0x00 id         0x4654_0002 ([7:0] the version), [8] logos built in
//     0x04 ctrl       [0] generator on, [1] checker on, [4:2] scene,
//                     [5] overlay, [6] bufw: buffer words, [7] stop at the
//                     first error, [10:8] pace, [15:11] demo
//     0x08 size       [11:0] width, a multiple of 4; [27:16] height
//     0x0C limit      frames to send, 0: no end
//     0x10 sent       frames sent
//     0x14 fault      [2:0] kind, [31:16] one frame in N
//     0x18 planted    faults planted
//     0x1C bsize      [23:3] the Writer's buffer, bytes (bufw)
//     0x20 frames     frames checked
//     0x24 errs       [7:0] sync, [15:8] seq, [23:16] geom, [31:24] sum
//     0x28 pix        pixel words wrong
//     0x2C first_seq  the first bad frame word: its frame
//     0x30 first_pos  ... its word, [23:0]; [31] valid
//     0x34 us         the time now, microseconds
//     0x38 bufs       buffer words checked
//     0x3C berrs      [7:0] bseq; the first bad one: [30] no FT_BMAGIC, [31] valid
//     0x40-0x4C text  the overlay's characters 16-31, the first in [7:0]
//     0x50 bfirst_exp ... its number expected
//     0x54 bfirst_rcv ... and received
//     0x60-0x88       the first-error record (chk_rec_t): 0x60 [2:0] kind,
//                     [8] halted, [31] valid; 0x64 us; 0x68, 0x6C expected;
//                     0x70, 0x74 received; 0x78 buffer; 0x7C its word;
//                     0x80-0x88 the link counters
//   A generator or checker bit from 0 to 1 restarts that side at frame 0
//   and clears its counts. Set size and scene before; they hold for both.
//
//   Stop (ctrl [7]): at the checker's first error both sides halt: the
//   Reader's stream and the generator wait, so the DMA stops with the bad
//   buffer in host memory. ctrl [7] to 0 goes on; [1] from 0 to 1 restarts.
//==========================================================================

module dma_frame_test
  import top_pkg::*;
  import tl_pkg::*;  // link_cnt_t
  import dma_frame_pkg::*;
(
    input  logic             clk,
    input  logic             rst_n,

    // the registers, from dma_csr: a DW's offset in the bank
    input  logic             we,
    input  logic      [ 8:0] waddr,
    input  logic      [31:0] wdata,
    input  logic      [ 8:0] raddr,
    output logic      [31:0] rdata,

    // EP -> host: to the DMA Writer (dma_word_t)
    output logic             gen_on,
    axis_if.master           m_axis_gen,

    // host -> EP: from the DMA Reader (dma_word_t); tready 0: halted
    output logic             chk_on,
    input  logic             chk_last,    // a buffer's last word (the Reader's retire)
    axis_if.slave            s_axis_chk,

    input  link_cnt_t        lnk          // the link counters (link_counters)
);

  // ---- Registers ----------------------------------------------------------------

  typedef struct packed {
    logic [4:0] demo;     // [15:11]
    logic [2:0] pace;     // [10:8]
    logic       stop;     // [7]
    logic       bufw;     // [6]
    logic       overlay;  // [5]
    scene_e     scene;    // [4:2]
    logic       chk;      // [1]
    logic       gen;      // [0]
  } ctrl_t;

  ctrl_t            ctrl;
  coord_t           w;
  coord_t           h;
  logic     [ 31:0] limit;
  fault_e           f_kind;
  logic     [ 15:0] f_every;
  logic     [ 20:0] bwords;
  logic     [127:0] host_text;
  cfg_t             cfg;
  logic     [ 31:0] sent;
  logic     [ 31:0] planted;
  chk_cnt_t         cnt;
  chk_rec_t         rec;
  logic             halted;
  logic     [ 31:0] us;

  assign gen_on = ctrl.gen;
  assign chk_on = ctrl.chk;
  assign rec = cnt.rec;
  assign halted = ctrl.stop & rec.vld;
  assign s_axis_chk.tready = ~halted;

  // a word a beat: no tkeep, tuser or tlast
  assign m_axis_gen.tkeep = '1;
  assign m_axis_gen.tuser = '0;
  assign m_axis_gen.tlast = 1'b1;

  assign cfg = '{
          w: w,
          h: h,
          scene: ctrl.scene,
          overlay: ctrl.overlay,
          pace: ctrl.pace,
          demo: ctrl.demo,
          logos: DMA_TEST_LOGOS
      };

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ctrl      <= '{scene: SC_BARS, overlay: 1'b1, default: '0};
      w         <= 12'd320;
      h         <= 12'd240;
      limit     <= '0;
      f_kind    <= F_OFF;
      f_every   <= '0;
      bwords    <= '0;
      host_text <= {<<8{"OPENCOLOGNE-PCIE"}};  // the first character in [7:0]
    end
    else if (we) begin
      unique case (waddr)
        9'd1:    ctrl <= ctrl_t'(wdata[15:0]);
        9'd2: begin
          w <= {wdata[11:2], 2'b00};
          h <= wdata[27:16];
        end
        9'd3:    limit <= wdata;
        9'd5: begin
          f_kind  <= fault_e'(wdata[2:0]);
          f_every <= wdata[31:16];
        end
        9'd7:    bwords <= wdata[23:3];
        9'd16:   host_text[31:0] <= wdata;
        9'd17:   host_text[63:32] <= wdata;
        9'd18:   host_text[95:64] <= wdata;
        9'd19:   host_text[127:96] <= wdata;
        default: ;
      endcase
    end
  end

  always_comb begin
    unique case (raddr)
      9'd0:    rdata = FT_ID | {23'd0, DMA_TEST_LOGOS, 8'd0};
      9'd1:    rdata = {16'd0, ctrl};
      9'd2:    rdata = {4'd0, h, 4'd0, w};
      9'd3:    rdata = limit;
      9'd4:    rdata = sent;
      9'd5:    rdata = {f_every, 13'd0, f_kind};
      9'd6:    rdata = planted;
      9'd7:    rdata = {8'd0, bwords, 3'd0};
      9'd8:    rdata = cnt.frames;
      9'd9:    rdata = {cnt.csum, cnt.geom, cnt.seq, cnt.sync};
      9'd10:   rdata = cnt.pix;
      9'd11:   rdata = cnt.first_seq;
      9'd12:   rdata = {cnt.first_vld, 7'd0, cnt.first_pos};
      9'd13:   rdata = us;
      9'd14:   rdata = cnt.bufs;
      9'd15:   rdata = {cnt.bfirst_vld, cnt.bfirst_nomg, 22'd0, cnt.bseq};
      9'd16:   rdata = host_text[31:0];
      9'd17:   rdata = host_text[63:32];
      9'd18:   rdata = host_text[95:64];
      9'd19:   rdata = host_text[127:96];
      9'd20:   rdata = cnt.bfirst_exp;
      9'd21:   rdata = cnt.bfirst_rcv;
      9'd24:   rdata = {rec.vld, 22'd0, halted, 5'd0, rec.kind};
      9'd25:   rdata = rec.us;
      9'd26:   rdata = rec.exp[31:0];
      9'd27:   rdata = rec.exp[63:32];
      9'd28:   rdata = rec.rcv[31:0];
      9'd29:   rdata = rec.rcv[63:32];
      9'd30:   rdata = rec.bnum;
      9'd31:   rdata = {11'd0, rec.boff};
      9'd32:   rdata = {rec.lnk.nak_rcvd, rec.lnk.code_err};
      9'd33:   rdata = {rec.lnk.replay_timeout, rec.lnk.recovery};
      9'd34:   rdata = {16'd0, rec.lnk.link_down};
      default: rdata = '0;
    endcase
  end

  // ---- The time: microseconds, from PCLK -------------------------------------------
  // 4 steps in FT_US_CLKS clocks: 31, 31, 31, 32 at 31.25 MHz

  logic [6:0] us_ph;
  logic       us_stb;

  assign us_stb = (us_ph == 7'(FT_US_CLKS / 4 - 1))
                | (us_ph == 7'(FT_US_CLKS / 2 - 1))
                | (us_ph == 7'(3 * FT_US_CLKS / 4 - 1))
                | (us_ph == 7'(FT_US_CLKS - 1));

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      us_ph <= '0;
      us    <= '0;
    end
    else begin
      us_ph <= (us_ph == 7'(FT_US_CLKS - 1)) ? '0 : us_ph + 7'd1;
      if (us_stb) begin
        us <= us + 32'd1;
      end
    end
  end

  // ---- Generator, checker, the logos -----------------------------------------------

  logic a_en, b_en;
  rom_addr_t a_addr, b_addr;
  rom_byte_t a_q, b_q;

  dma_frame_gen u_gen (
      .clk       (clk),
      .rst_n     (rst_n),
      .en        (ctrl.gen),
      .cfg       (cfg),
      .limit     (limit),
      .f_kind    (f_kind),
      .f_every   (f_every),
      .host_text (host_text),
      .bufw      (ctrl.bufw),
      .bwords    (bwords),
      .us        (us),
      .hold      (halted),             // halted: it sends no more
      .sent      (sent),
      .planted   (planted),
      .rom_en    (a_en),
      .rom_addr  (a_addr),
      .rom_q     (a_q),
      .out_vld   (m_axis_gen.tvalid),
      .out_rdy   (m_axis_gen.tready),
      .out_dat   (m_axis_gen.tdata)
  );

  logic  chk_take;  // a word taken: none while halted
  assign chk_take = s_axis_chk.tvalid & s_axis_chk.tready;

  dma_frame_chk u_chk (
      .clk      (clk),
      .rst_n    (rst_n),
      .en       (ctrl.chk),
      .cfg      (cfg),
      .bufw     (ctrl.bufw),
      .in_vld   (chk_take),
      .in_last  (chk_last),
      .in_dat   (s_axis_chk.tdata),
      .us       (us),
      .lnk      (lnk),
      .cnt      (cnt),
      .rom_en   (b_en),
      .rom_addr (b_addr),
      .rom_q    (b_q)
  );

  if (DMA_TEST_LOGOS) begin : g_logos
    dma_frame_rom u_rom (
        .clk    (clk),
        .a_en   (a_en),
        .a_addr (a_addr),
        .a_q    (a_q),
        .b_en   (b_en),
        .b_addr (b_addr),
        .b_q    (b_q)
    );
  end
  else begin : g_no_logos
    logic  unused;  // no logo is ever hit
    assign unused = ^{a_en, a_addr, b_en, b_addr};
    assign a_q    = '0;
    assign b_q    = '0;
  end

endmodule : dma_frame_test

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
