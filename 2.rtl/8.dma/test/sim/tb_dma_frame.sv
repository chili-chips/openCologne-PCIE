// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_frame: the DMA test (dma_frame_test) against the host's own model,
//   6.test/1.sw/host/dma_frame.h, through tb_dma_frame_dpi.c.
//
//   Each phase: random size, scene, overlay, pace, demo and host text,
//   through the registers. Then one of:
//     gen   the generator, the Writer taking words in random gaps: every
//           word as the model's; the model's checker, fed the same, must
//           find no error, or each planted fault
//     chk   the checker, fed the model's frames in random gaps, with a fault
//           planted or not: its registers as the model's checker's
//     both  both at once
//   Faults: each kind in turn, one frame in 1 to 4. Sizes stay small, so
//   the slide goes round often; the logos still show (frames up to 260 x
//   200, logos at 0 .. 188, 0 .. 189).
//   Buffers: random sizes, buffer words on or off. The Reader's part is
//   played here: each buffer's last word marked. Stale phases: every 2nd or 3rd buffer a copy of the
//   one before; bseq must count each, while sync and sum only show noise.
//   The first-error record: as the model's, with the time and the link
//   counters of its clock. Stop phases: halted at the first error.
//   With DMA_TEST_LOGOS (top_pkg) the logos' ROM is in; run-frame.sh
//   --nologos runs without it.
//==========================================================================

module tb_dma_frame
  import top_pkg::*;
  import tl_pkg::*;
  import dma_pkg::*;
  import dma_frame_pkg::*;
  import rnd_pkg::*;
;

  localparam int CLK_PERIOD = 10;

  import "DPI-C" function void ref_cfg(input int w, input int h, input int scene, input int overlay, input int pace,
                                       input int demo, input int logos);
  import "DPI-C" function void ref_buf(input int words, input int on, input int stale_every);
  import "DPI-C" function void ref_gen_start(input int fault, input int every, input int t0, input int t1,
                                             input int t2, input int t3);
  import "DPI-C" function longint ref_gen_word(input int us);
  import "DPI-C" function int ref_gen_planted();
  import "DPI-C" function void ref_hchk_word(input longint w);
  import "DPI-C" function void ref_hchk_flush();
  import "DPI-C" function longint ref_hchk_count(input int fault);
  import "DPI-C" function longint ref_hchk_frames();
  import "DPI-C" function void ref_src_start(input int fault, input int every, input int t0, input int t1,
                                             input int t2, input int t3);
  import "DPI-C" function longint ref_src_word();
  import "DPI-C" function int ref_src_last();
  import "DPI-C" function int ref_src_planted();
  import "DPI-C" function int ref_stale_planted(input int ep);
  import "DPI-C" function longint ref_chk_val(input int ep, input int f);
  import "DPI-C" function int ref_echk_reg(input int r);
  import "DPI-C" function longint ref_echk_count(input int fault);

  int unsigned n_phases = 40;
  int          errors = 0;

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  longint      clocks_run = 0;

  always #(CLK_PERIOD / 2 * 1ns) clk = ~clk;

  always @(posedge clk) begin
    clocks_run <= clocks_run + 1;
  end

  // ---- The DUT ---------------------------------------------------------------------

  logic        we = 1'b0;
  logic [ 8:0] waddr = '0;
  logic [31:0] wdata = '0;
  logic [ 8:0] raddr = '0;
  logic [31:0] rdata;
  logic        gen_on, gen_vld, gen_rdy = 1'b0;
  logic [63:0] gen_dat;
  logic        chk_on, chk_rdy, chk_vld = 1'b0, chk_last = 1'b0;
  logic [63:0] chk_dat = '0;
  link_cnt_t   lnk = '0;

  // the bench's flat signals on the DUT's streams
  axis_if #(.DATA_W(DMA_WORD_W)) gen ();
  axis_if #(.DATA_W(DMA_WORD_W)) chk ();

  assign gen_vld    = gen.tvalid;
  assign gen_dat    = gen.tdata;
  assign gen.tready = gen_rdy;
  assign chk.tvalid = chk_vld;
  assign chk.tdata  = chk_dat;
  assign chk_rdy    = chk.tready;
  // a word a beat: no tkeep, tuser or tlast
  assign chk.tkeep = '1;
  assign chk.tuser = '0;
  assign chk.tlast = 1'b1;

  dma_frame_test u_dut (
      .clk      (clk),
      .rst_n    (rst_n),
      .we       (we),
      .waddr    (waddr),
      .wdata    (wdata),
      .raddr    (raddr),
      .rdata    (rdata),
      .gen_on   (gen_on),
      .m_axis_gen (gen),
      .chk_on   (chk_on),
      .chk_last (chk_last),
      .s_axis_chk (chk),
      .lnk      (lnk)
  );

  // ---- Registers ---------------------------------------------------------------------

  task automatic wr(input int r, input logic [31:0] v);
    @(negedge clk);
    we    = 1'b1;
    waddr = 9'(r / 4);
    wdata = v;
    @(negedge clk);
    we = 1'b0;
  endtask

  task automatic rd(input int r, output logic [31:0] v);
    @(negedge clk);
    raddr = 9'(r / 4);
    #1;
    v = rdata;
  endtask

  function automatic void check(input bit ok, input string what);
    if (!ok) begin
      errors++;
      $display("ERROR %0t: %s", $time, what);
    end
  endfunction

  // ---- A phase -------------------------------------------------------------------------

  int unsigned w, h, scene, overlay, pace, demo, gap, bl, stale;
  bit          bufw, stop;
  int          text[4];
  logic [31:0] ctrl;
  // the Writer: takes the generator's words in random gaps, each checked
  bit          gen_run = 1'b0;
  longint      gen_words;
  logic [63:0] gen_hold;
  bit          gen_held = 1'b0;
  int          gen_after;  // words taken while halted: the one offered at most
  logic [31:0] us_last_hdr;  // the generator's time words: never back, never ahead

  always @(posedge clk) begin
    if (gen_run && gen_vld && gen_rdy) begin
      logic [63:0] e;
      e = 64'(ref_gen_word(int'(u_dut.u_gen.f_us)));
      ref_hchk_word(longint'(gen_dat));
      if (gen_dat != e) begin
        if (errors < 10) begin
          $display("ERROR %0t: generator word %0d is %h, expected %h", $time, gen_words, gen_dat, e);
        end
        errors++;
      end
      check(u_dut.u_gen.f_us >= us_last_hdr && u_dut.u_gen.f_us <= u_dut.us,
            $sformatf("generator: time word %0d after %0d, now %0d", u_dut.u_gen.f_us, us_last_hdr, u_dut.us));
      us_last_hdr = u_dut.u_gen.f_us;
      gen_words++;
      gen_after += int'(u_dut.halted);
    end
    // a word offered must stay until taken
    if (gen_run && gen_held) begin
      check(gen_vld && gen_dat == gen_hold, "generator: a word offered changed before it was taken");
    end
    gen_held <= gen_run & gen_vld & ~gen_rdy;
    gen_hold <= gen_dat;
  end

  always @(negedge clk) begin
    gen_rdy <= gen_run && (urnd_range(gap) == 0);
  end

  // the Reader: the model's buffers, in random gaps; a word waits while not
  // taken (halted)
  bit   chk_run = 1'b0;
  logic rdy_e = 1'b1;  // chk_rdy at the last edge: the word then was taken

  always @(posedge clk) begin
    rdy_e <= chk_rdy;
  end

  always @(negedge clk) begin
    if (!chk_run) begin
      chk_vld <= 1'b0;
    end
    else if (!(chk_vld && !rdy_e)) begin
      chk_vld <= 1'b0;
      if (urnd_range(gap) == 0) begin
        chk_vld  <= 1'b1;
        chk_dat  <= 64'(ref_src_word());
        chk_last <= (ref_src_last() != 0);
      end
    end
  end

  // the link counters: new values every clock. The record must hold those of
  // the clock it was made in, and the time then
  logic       [63:0] lc = 64'h1234_5678_9ABC_DEF0;
  bit                rec_seen = 1'b0;
  link_cnt_t         lnk_e, rec_lnk;
  logic       [31:0] us_e, rec_us;

  always @(negedge clk) begin
    lc  <= lc + 64'h0001_0003_0005_0007;
    lnk <= '{
        rsvd: 16'h0000,
        link_down: lc[63:48],
        replay_timeout: lc[47:32],
        recovery: lc[31:16],
        nak_rcvd: lc[15:0] ^ 16'hA5A5,
        code_err: lc[15:0]
    };
  end

  always @(posedge clk) begin
    if (!rec_seen && u_dut.cnt.rec.vld) begin
      rec_seen = 1'b1;
      rec_lnk  = lnk_e;
      rec_us   = us_e;
    end
    lnk_e = lnk;
    us_e  = u_dut.us;
  end

  task automatic phase(input int p);
    int unsigned mode, fault, every, clocks;
    int          errors0 = errors;
    logic [31:0] v, id, us0, rec_v;
    longint      clk0;
    bit          stale_ph;

    w       = 4 * (1 + urnd_range(p % 5 == 4 ? 64 : 15));
    h       = 1 + urnd_range(p % 5 == 4 ? 199 : 15);
    scene   = urnd_range(7);
    overlay = urnd_range(1);
    pace    = urnd_range(2);
    demo    = (urnd_range(2) == 0) ? 1 + urnd_range(2) : 0;
    gap     = urnd_range(3);
    mode    = p % 3;
    fault   = (p / 3) % 8;  // every kind with every mode
    every   = 2 + urnd_range(2);  // a fault in every frame: no frame to resync on
    bl      = 2 + urnd_range(p % 5 == 4 ? 60 : 14);
    stale_ph = (fault == F_OFF) && ((p / 24) % 2 == 1);
    bufw    = stale_ph || (urnd_range(2) != 0);
    stale   = stale_ph ? 2 + urnd_range(1) : 0;
    stop    = (p % 7 == 3) && (fault != F_OFF) && (mode != 0);
    for (int i = 0; i < 4; i++) begin
      text[i] = int'(urnd());
    end
    ctrl = 32'({demo[4:0], pace[2:0], stop, bufw, overlay[0], scene[2:0], 2'b00});

    // the settings; generator and checker off, so on restarts them
    wr(32'h04, ctrl);
    wr(32'h08, {4'd0, h[11:0], 4'd0, w[11:0]});
    wr(32'h0C, 0);
    wr(32'h14, (mode == 1) ? 0 : {every[15:0], 13'd0, fault[2:0]});
    wr(32'h1C, 8 * bl);
    for (int i = 0; i < 4; i++) begin
      wr(32'h40 + 4 * i, text[i]);
    end
    rd(32'h00, id);
    check(id == (FT_ID | {23'd0, DMA_TEST_LOGOS, 8'd0}), $sformatf("id reads %h", id));
    rd(32'h08, v);
    check(v == {4'd0, h[11:0], 4'd0, w[11:0]}, $sformatf("size reads %h", v));
    rd(32'h1C, v);
    check(v == 8 * bl, $sformatf("bsize reads %h", v));

    ref_cfg(int'(w), int'(h), int'(scene), int'(overlay), int'(pace), int'(demo), int'(DMA_TEST_LOGOS));
    ref_buf(int'(bl), int'(bufw), int'(stale));
    if (mode != 1) begin
      ref_gen_start((mode == 1) ? 0 : int'(fault), int'(every), text[0], text[1], text[2], text[3]);
    end
    if (mode != 0) begin
      ref_src_start(int'(fault), int'(every), 'h20504F48, 'h45204F54, 'h2020, 0);
    end
    gen_words   = 0;
    gen_after   = 0;
    us_last_hdr = '0;
    us0         = u_dut.us;
    clk0        = clocks_run;

    // run: enough clocks for a few frames at the slowest gap, two faults
    // planted; twice as many with buffer words (half of them at 2 a buffer)
    clocks = (8 + w * h / 4) * (gap + 1) * (p % 5 == 4 ? 2 * every + 1 : 4 * every + 1) + 40;
    clocks = bufw ? 2 * clocks : clocks;
    gen_run = (mode != 1);
    wr(32'h04, ctrl | ((mode != 1) ? 1 : 0) | ((mode != 0) ? 2 : 0));
    chk_run = (mode != 0);  // from the clock the checker is on
    @(posedge clk);
    @(negedge clk);
    rec_seen = 1'b0;  // the counts are cleared now
    check(gen_on == (mode != 1) && chk_on == (mode != 0), "gen_on, chk_on not as ctrl says");
    repeat (clocks) @(negedge clk);
    chk_run = 1'b0;
    gen_run = 1'b0;
    repeat (4) @(negedge clk);  // the checker's last words through
    ref_hchk_flush();

    // the time: 1 us every 31.25 clocks, within a microsecond
    begin
      longint dus = longint'(u_dut.us - us0), dclk = clocks_run - clk0;
      check((dus * 125 - dclk * 4 <= 125) && (dclk * 4 - dus * 125 <= 125),
            $sformatf("time: %0d us in %0d clocks", dus, dclk));
    end

    // the generator: the model's checker saw the planted faults, or none
    if (mode != 1 && !stop) begin
      rd(32'h10, v);
      check((fault != F_OFF) || stale_ph || (v == 32'(ref_hchk_frames()))
            || (v == 32'(ref_hchk_frames()) + 1),  // one in flight
            $sformatf("sent %0d, the model checked %0d", v, ref_hchk_frames()));
      rd(32'h18, v);
      check((v == 32'(ref_gen_planted())) || (v == 32'(ref_gen_planted()) + 1),  // one in flight
            $sformatf("planted %0d, the model %0d", v, ref_gen_planted()));
      if (stale_ph) begin  // bseq counts each stale buffer, and only those
        check(ref_chk_val(0, 0) == longint'(ref_stale_planted(0)) && ref_stale_planted(0) > 0,
              $sformatf("generator: %0d stale buffers, bseq %0d (sync %0d, sum %0d)", ref_stale_planted(0),
                        ref_chk_val(0, 0), ref_chk_val(0, 2), ref_chk_val(0, 5)));
      end
      else if (fault == F_OFF) begin
        for (int f = 1; f < 8; f++) begin
          check(ref_hchk_count(f) == 0, $sformatf("generator: %0d errors of kind %0d", ref_hchk_count(f), f));
        end
        check(ref_hchk_frames() > 0, "generator: no frame");
      end
      else begin
        check(ref_hchk_count(int'(fault)) >= longint'(ref_gen_planted()) - 1 && ref_gen_planted() > 0,
              $sformatf("generator: %0d faults of kind %0d planted, %0d caught", ref_gen_planted(), fault,
                        ref_hchk_count(int'(fault))));
      end
      if (!stale_ph) begin  // the card's faults: in the frames, never in the buffer words
        check(ref_chk_val(0, 0) == 0, $sformatf("generator: bseq %0d", ref_chk_val(0, 0)));
      end
      check(!bufw || ref_chk_val(0, 1) > 0, "generator: no buffer word");
    end

    // the checker: its registers as the model's
    if (mode != 0) begin
      int unsigned regs[16] = '{
          32'h20, 32'h24, 32'h28, 32'h2C, 32'h30, 32'h38, 32'h3C, 32'h50,
          32'h54, 32'h60, 32'h68, 32'h6C, 32'h70, 32'h74, 32'h78, 32'h7C
      };
      // stopped: the record only, the rest stopped where it was
      for (int r = stop ? 9 : 0; r < 16; r++) begin
        rd(int'(regs[r]), v);
        if (r == 9) begin
          check(v[8] == (stop && v[31]), $sformatf("checker: halted %0d", v[8]));
          v[8] = 1'b0;
        end
        check(v == 32'(ref_echk_reg(r)), $sformatf("checker register %h is %h, the model's %h", regs[r], v,
                                                   ref_echk_reg(r)));
      end
      rd(32'h60, rec_v);
      if (rec_v[31]) begin  // the record: the time and the link counters then
        logic [31:0] lo, hi;
        rd(32'h64, v);
        check(rec_seen && v == rec_us, $sformatf("record: time %0d, expected %0d", v, rec_us));
        rd(32'h80, lo);
        rd(32'h84, hi);
        rd(32'h88, v);
        check({v[15:0], hi, lo} == rec_lnk[79:0], $sformatf("record: link counters %h, expected %h",
                                                     {v[15:0], hi, lo}, rec_lnk[79:0]));
      end
      if (stop) begin  // halted: nothing moves, both sides; ctrl [7] to 0 goes on
        logic [31:0] f0, f1;
        check(rec_v[31] && !chk_rdy && gen_after <= 1,
              $sformatf("stop: not halted, %0d words after", gen_after));
        rd(32'h20, f0);
        repeat (20) @(negedge clk);
        rd(32'h20, f1);
        check(f0 == f1, "stop: the checker moved on");
        wr(32'h04, ctrl & ~32'h80 | 32'h2);
        check(chk_rdy, "stop: ctrl [7] to 0, still halted");
      end
      else begin
        rd(32'h20, v);
        check(v > 0, "checker: no frame");
        if (stale_ph) begin  // each stale buffer in bseq, the frames' errors beside
          check(ref_chk_val(1, 0) == longint'(ref_stale_planted(1)) && ref_stale_planted(1) > 0,
                $sformatf("checker: %0d stale buffers, bseq %0d (sync %0d, sum %0d)", ref_stale_planted(1),
                          ref_chk_val(1, 0), ref_chk_val(1, 2), ref_chk_val(1, 5)));
        end
        else begin  // the host's frame faults: in the frames, never in the buffer words
          check(ref_chk_val(1, 0) == 0, $sformatf("checker: bseq %0d", ref_chk_val(1, 0)));
        end
        if (fault != F_OFF) begin  // the last may be cut off
          check(ref_echk_count(int'(fault)) >= longint'(ref_src_planted()) - 1 && ref_src_planted() > 0,
                $sformatf("checker: %0d faults of kind %0d planted, %0d caught", ref_src_planted(), fault,
                          ref_echk_count(int'(fault))));
        end
      end
    end
    $display("phase %2d: %4s %3dx%-3d scene %0d ovl %0d pace %0d demo %0d gap %0d fault %0d/%0d buf %0d%s%s%s: %0s",
             p, (mode == 0) ? "gen" : (mode == 1) ? "chk" : "both", w, h, scene, overlay, pace, demo, gap, fault,
             every, bl, bufw ? " bufw" : "", stale_ph ? $sformatf(" stale 1/%0d", stale) : "",
             stop ? " stop" : "", (errors > errors0) ? "errors" : "ok");

    for (int ep = 0; ep < 2; ep++) begin  // stale buffers: bseq names them, the frames only show noise
      if (stale_ph && (ep ? (mode != 0) : (mode != 1))) begin
        $display("          %s: %0d stale buffers, bseq %0d; frames: sync %0d, seq %0d, sum %0d, pixel words %0d",
                 ep ? "EP checker  " : "host checker", ref_stale_planted(ep), ref_chk_val(ep, 0),
                 ref_chk_val(ep, 2), ref_chk_val(ep, 3), ref_chk_val(ep, 5), ref_chk_val(ep, 6));
      end
    end

    wr(32'h04, ctrl & ~32'h80);  // both off
  endtask

  initial begin
    void'($value$plusargs("phases=%d", n_phases));
`ifdef DUMP
    $dumpfile("tb_dma_frame.fst");
    $dumpvars(0, tb_dma_frame);
`endif
    repeat (4) @(negedge clk);
    rst_n = 1'b1;
    for (int p = 0; p < int'(n_phases) && errors < 10; p++) begin
      phase(p);
    end
    $display("%s: %0d errors", errors ? "TEST FAILED" : "TEST PASSED", errors);
    $finish;
  end

endmodule : tb_dma_frame

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
