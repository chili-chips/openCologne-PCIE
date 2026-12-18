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
//   With DMA_TEST_LOGOS (top_pkg) the logos' ROM is in; run-frame.sh
//   --nologos runs without it.
//==========================================================================

module tb_dma_frame
  import top_pkg::*;
  import dma_frame_pkg::*;
  import rnd_pkg::*;
;

  localparam int CLK_PERIOD = 10;

  import "DPI-C" function void ref_cfg(input int w, input int h, input int scene, input int overlay, input int pace,
                                       input int demo, input int logos);
  import "DPI-C" function void ref_gen_start(input int fault, input int every, input int t0, input int t1,
                                             input int t2, input int t3);
  import "DPI-C" function longint ref_gen_word();
  import "DPI-C" function int ref_gen_planted();
  import "DPI-C" function void ref_hchk_word(input longint w);
  import "DPI-C" function longint ref_hchk_count(input int fault);
  import "DPI-C" function longint ref_hchk_frames();
  import "DPI-C" function void ref_src_start(input int fault, input int every, input int t0, input int t1,
                                             input int t2, input int t3);
  import "DPI-C" function longint ref_src_word();
  import "DPI-C" function int ref_src_planted();
  import "DPI-C" function int ref_echk_reg(input int r);
  import "DPI-C" function longint ref_echk_count(input int fault);

  int unsigned n_phases = 40;
  int          errors = 0;

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;

  always #(CLK_PERIOD / 2 * 1ns) clk = ~clk;

  // ---- The DUT ---------------------------------------------------------------------

  logic        we = 1'b0;
  logic [ 8:0] waddr = '0;
  logic [31:0] wdata = '0;
  logic [ 8:0] raddr = '0;
  logic [31:0] rdata;
  logic        gen_on, gen_vld, gen_rdy = 1'b0;
  logic [63:0] gen_dat;
  logic        chk_on, chk_vld = 1'b0;
  logic [63:0] chk_dat = '0;

  dma_frame_test u_dut (
      .clk     (clk),
      .rst_n   (rst_n),
      .we      (we),
      .waddr   (waddr),
      .wdata   (wdata),
      .raddr   (raddr),
      .rdata   (rdata),
      .gen_on  (gen_on),
      .gen_vld (gen_vld),
      .gen_rdy (gen_rdy),
      .gen_dat (gen_dat),
      .chk_on  (chk_on),
      .chk_vld (chk_vld),
      .chk_dat (chk_dat)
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

  int unsigned w, h, scene, overlay, pace, demo, gap;
  int          text[4];
  logic [31:0] ctrl;

  // the Writer: takes the generator's words in random gaps, each checked
  bit          gen_run = 1'b0;
  longint      gen_words;
  logic [63:0] gen_hold;
  bit          gen_held = 1'b0;

  always @(posedge clk) begin
    if (gen_run && gen_vld && gen_rdy) begin
      logic [63:0] e;
      e = 64'(ref_gen_word());
      ref_hchk_word(longint'(gen_dat));
      if (gen_dat != e) begin
        if (errors < 10) begin
          $display("ERROR %0t: generator word %0d is %h, expected %h", $time, gen_words, gen_dat, e);
        end
        errors++;
      end
      gen_words++;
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

  // the Reader: the model's frames, in random gaps
  bit chk_run = 1'b0;

  always @(negedge clk) begin
    chk_vld <= 1'b0;
    if (chk_run && urnd_range(gap) == 0) begin
      chk_vld <= 1'b1;
      chk_dat <= 64'(ref_src_word());
    end
  end

  task automatic phase(input int p);
    int unsigned mode, fault, every, clocks;
    int          errors0 = errors;
    logic [31:0] v, id;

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
    for (int i = 0; i < 4; i++) begin
      text[i] = int'(urnd());
    end
    ctrl = 32'({demo[4:0], pace[2:0], 2'b00, overlay[0], scene[2:0], 2'b00});

    // the settings; generator and checker off, so on restarts them
    wr(32'h04, ctrl);
    wr(32'h08, {4'd0, h[11:0], 4'd0, w[11:0]});
    wr(32'h0C, 0);
    wr(32'h14, (mode == 1) ? 0 : {every[15:0], 13'd0, fault[2:0]});
    for (int i = 0; i < 4; i++) begin
      wr(32'h40 + 4 * i, text[i]);
    end
    rd(32'h00, id);
    check(id == (FT_ID | {23'd0, DMA_TEST_LOGOS, 8'd0}), $sformatf("id reads %h", id));
    rd(32'h08, v);
    check(v == {4'd0, h[11:0], 4'd0, w[11:0]}, $sformatf("size reads %h", v));

    ref_cfg(int'(w), int'(h), int'(scene), int'(overlay), int'(pace), int'(demo), int'(DMA_TEST_LOGOS));
    if (mode != 1) begin
      ref_gen_start((mode == 1) ? 0 : int'(fault), int'(every), text[0], text[1], text[2], text[3]);
    end
    if (mode != 0) begin
      ref_src_start(int'(fault), int'(every), 'h20504F48, 'h45204F54, 'h2020, 0);
    end
    gen_words = 0;

    // run: enough clocks for a few frames at the slowest gap, two faults planted
    clocks = (7 + w * h / 4) * (gap + 1) * (p % 5 == 4 ? 2 * every + 1 : 4 * every + 1) + 40;
    gen_run = (mode != 1);
    wr(32'h04, ctrl | ((mode != 1) ? 1 : 0) | ((mode != 0) ? 2 : 0));
    chk_run = (mode != 0);  // from the clock the checker is on
    check(gen_on == (mode != 1) && chk_on == (mode != 0), "gen_on, chk_on not as ctrl says");
    repeat (clocks) @(negedge clk);
    chk_run = 1'b0;
    gen_run = 1'b0;
    repeat (4) @(negedge clk);  // the checker's last words through

    // the generator: the model's checker saw the planted faults, or none
    if (mode != 1) begin
      rd(32'h10, v);
      check((fault != F_OFF) || (v == 32'(ref_hchk_frames())) || (v == 32'(ref_hchk_frames()) + 1),  // one in flight
            $sformatf("sent %0d, the model checked %0d", v, ref_hchk_frames()));
      rd(32'h18, v);
      check((v == 32'(ref_gen_planted())) || (v == 32'(ref_gen_planted()) + 1),  // one in flight
            $sformatf("planted %0d, the model %0d", v, ref_gen_planted()));
      if (fault == F_OFF) begin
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
    end

    // the checker: its registers as the model's
    if (mode != 0) begin
      int unsigned regs[5] = '{32'h20, 32'h24, 32'h28, 32'h2C, 32'h30};
      for (int r = 0; r < 5; r++) begin
        rd(int'(regs[r]), v);
        check(v == 32'(ref_echk_reg(r)), $sformatf("checker register %h is %h, the model's %h", regs[r], v,
                                                   ref_echk_reg(r)));
      end
      rd(32'h20, v);
      check(v > 0, "checker: no frame");
      if (fault != F_OFF) begin  // the last may be cut off
        check(ref_echk_count(int'(fault)) >= longint'(ref_src_planted()) - 1 && ref_src_planted() > 0,
              $sformatf("checker: %0d faults of kind %0d planted, %0d caught", ref_src_planted(), fault,
                        ref_echk_count(int'(fault))));
      end
    end
    $display("phase %2d: %4s %3dx%-3d scene %0d ovl %0d pace %0d demo %0d gap %0d fault %0d/%0d: %0s", p,
             (mode == 0) ? "gen" : (mode == 1) ? "chk" : "both", w, h, scene, overlay, pace, demo, gap, fault, every, (errors > errors0) ? "errors" : "ok");

    wr(32'h04, ctrl);  // both off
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
