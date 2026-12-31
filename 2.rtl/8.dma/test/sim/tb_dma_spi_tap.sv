// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_spi_tap: dma_spi_tap between a random stream and an SPI master
//
//   In: a stream with random gaps, and PIO writes at 0xCE00 (waddr 384).
//   Out: an SPI master at PCLK / 12 to PCLK / 40. Every word must come
//   out once and in order. HOLD_W 17: the tap goes off after 4 ms, not 2 s
//==========================================================================

module tb_dma_spi_tap
  import dma_pkg::*;
;

  localparam int          HOLD_W = 17;
  localparam logic [31:0] KEY    = 32'h4F43_5031;
  localparam realtime     T      = 32ns;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  logic spi_rst_n = 1'b0;
  logic link_up = 1'b0;
  logic vld = 1'b0;
  logic rdy;
  dma_word_t dat = '0;
  logic we = 1'b0;
  logic [8:0] waddr = '0;
  logic [31:0] wdata = '0;
  logic [8:0] raddr = '0;
  logic [31:0] rdata;

  always #(T / 2) clk = ~clk;

  dma_spi_tap #(
      .HOLD_W (HOLD_W)
  ) dut (
      .clk       (clk),
      .rst_n     (rst_n),
      .spi_rst_n (spi_rst_n),
      .link_up   (link_up),
      .vld       (vld),
      .dat       (dat),
      .rdy       (rdy),
      .we        (we),
      .waddr     (waddr),
      .wdata     (wdata),
      .raddr     (raddr),
      .rdata     (rdata)
  );

  int errors = 0;
  task automatic check(input string what, input logic ok);
    if (!ok) begin
      errors++;
      $display("%t FAIL: %s", $realtime, what);
    end
  endtask

  // ---- The model: what the tap must give, in order --------------------------------
  int        gap = 0;  // the stream: percent of clocks without a word
  logic      go = 1'b0;  // the stream runs
  int        taken = 0;
  int        halted = 0;  // clocks the stream waited
  dma_word_t want[$];

  logic      p_hi = 1'b0;
  logic      p_new = 1'b0;
  dma_word_t p_w = '0;
  int        p_lost = 0;  // PIO words on a full FIFO

  // PIO: two DWs make a word, low half first. With 4096 words held, it is lost
  always @(posedge clk) begin
    p_new <= 1'b0;
    if (we && waddr >= 9'd384 && dut.on) begin
      p_w[32*p_hi+:32] <= wdata;
      p_hi             <= ~p_hi;
      p_new            <= p_hi;
    end
    if (p_new) begin
      check("the stream waits for a PIO word", !rdy);
      if (want.size() < 4096) begin
        want.push_back(p_w);
        taken++;
      end
      else begin
        p_lost++;
      end
    end
    // the stream: a word taken while the tap is on goes out too
    if (vld && rdy) begin
      if (dut.on) begin
        want.push_back(dat);
        taken++;
      end
    end
    if (vld && !rdy) begin
      halted++;
    end
    if (!vld || rdy) begin
      vld <= go && (int'($urandom_range(99)) >= gap);
      dat <= {$urandom, $urandom};
    end
  end

  // ---- The SPI master, mode 0, MSB first --------------------------------------------
  // The pads have no net: the bench drives the input buffers' outputs
  logic sck = 1'b0;
  logic mosi = 1'b0;
  logic ss_n = 1'b1;
  initial begin
    force dut.sck_i = sck;
    force dut.mosi_i = mosi;
    force dut.ss_n_i = ss_n;
  end

  realtime half = 6 * T;  // half an SCK period: 6 T is PCLK / 12

  // bits out on MOSI, and MISO's bits in, 0 while it is high-Z
  task automatic xfer(input int bits, input logic [63:0] out, output logic [63:0] in);
    in = '0;
    for (int i = bits - 1; i >= 0; i--) begin
      mosi = out[i];
      #(half);
      in  = {in[62:0], dut.miso_z ? 1'b0 : dut.miso};
      sck = 1'b1;
      #(half);
      sck = 1'b0;
    end
  endtask

  int words = 0;  // words read and checked

  // n PIO DWs, back to back or up to 'gaps' clocks apart
  task automatic pio(input int n, input int gaps);
    for (int i = 0; i < n; i++) begin
      @(posedge clk);
      we    <= 1'b1;
      waddr <= 9'd384 + 9'(i % 128);
      wdata <= $urandom;
      if (gaps != 0) begin
        @(posedge clk);
        we <= 1'b0;
        repeat ($urandom_range(gaps)) @(posedge clk);
      end
    end
    @(posedge clk);
    we <= 1'b0;
    repeat (3) @(posedge clk);
  endtask

  // a register at raddr: 256 is 0xCC00, 257 0xCC04
  task automatic reg_is(input logic [8:0] a, input logic [31:0] v);
    raddr = a;
    #1ns;
    check($sformatf("register %0d: %h, not %h", a, rdata, v), rdata == v);
  endtask

  // One SPI frame: the key, the status, then n words; n < 0: those waiting,
  // at most 512. Words past the status's count must be 0
  task automatic frame(input int n, output logic [63:0] st);
    logic [63:0] w;
    dma_word_t   exp;
    dma_word_t   got;
    int          k;
    ss_n = 1'b0;
    #(half);
    xfer(32, 64'(KEY), w);
    xfer(64, '1, st);
    check("status ID", st[63:48] == 16'h5031);
    k = (n < 0) ? ((st[46:32] > 512) ? 512 : int'(st[46:32])) : n;
    for (int i = 0; i < k; i++) begin
      xfer(64, {$urandom, $urandom}, w);
      for (int b = 0; b < 8; b++) begin
        got[8*b+:8] = w[8*(7-b)+:8];
      end
      if (i < int'(st[46:32])) begin
        exp = want.pop_front();
        check($sformatf("word %0d: %h, not %h", words, got, exp), got == exp);
        words++;
      end
      else begin
        check("0 behind the words", w == '0);
      end
    end
    ss_n = 1'b1;
    #(4 * half + T);
  endtask

  // frames until the FIFO is empty
  task automatic drain();
    logic [63:0] s;
    do frame(-1, s); while (s[46:32] > 512);
  endtask

  logic [63:0] st;
  logic [63:0] w;
  int          h0;
  int          t0;

  // ---- The test ----------------------------------------------------------------
  initial begin
    // the SPI side first: it answers while the link is down
    #(10.3 * T);
    spi_rst_n = 1'b1;
    #(10 * T);
    frame(1, st);
    check("link down in the status", !st[47] && st[46:0] == '0);
    rst_n   = 1'b1;
    link_up = 1'b1;
    repeat (20) @(posedge clk);

    // off: no wait, nothing taken
    go = 1'b1;
    repeat (3000) @(posedge clk);
    pio(6, 0);
    check("off, the stream never waits", halted == 0 && taken == 0);
    reg_is(9'd256, 32'h5031_0000);
    reg_is(9'd257, '0);

    // a wrong key: high-Z until SS# rises, even for the right key after it
    ss_n = 1'b0;
    #(half);
    xfer(32, 64'(KEY ^ 32'h100), w);
    check("wrong KEY: high-Z", dut.miso_z);
    xfer(64, 64'(KEY), w);
    check("... and a KEY behind it", dut.miso_z && w == '0);
    ss_n = 1'b1;
    #(half * 4);
    check("wrong KEY: still off", !dut.on);

    // 24 frames at random SCK rates, the stream at three paces; some read 3
    for (int k = 0; k < 24; k++) begin
      half = (6 + $urandom_range(14)) * T + $urandom_range(31) * 1ns;
      gap  = (k % 3 == 0) ? 0 : (k % 3 == 1) ? 90 : 99;
      frame((k % 5 == 4) ? 3 : -1, st);
      check("link up in the status", st[47]);
      check($sformatf("taken %0d of %0d", st[31:0], taken), st[31:0] <= taken);
      repeat ($urandom_range(900)) @(posedge clk);
    end
    check("the stream waited for a full FIFO", halted > 0);

    go   = 1'b0;
    half = 6 * T;
    repeat (4) @(posedge clk);
    drain();
    frame(-1, st);
    frame(4, st);
    check("empty", st[46:32] == '0 && want.size() == 0);
    check("all words", words == taken && st[31:0] == taken);

    // PIO alone: 32 KB fit, 4 words more are lost
    reg_is(9'd256, 32'h5031_8000);
    pio(600, 5);
    reg_is(9'd256, 32'h5031_8000 + 32'd300);
    frame(-1, st);
    pio(8192, 0);
    reg_is(9'd256, 32'h5031_8000 + 32'd4096);
    check("32 KB, none lost", p_lost == 0);
    pio(8, 0);
    check("on a full FIFO, lost", p_lost == 4);
    reg_is(9'd257, taken);
    drain();
    frame(-1, st);
    check("PIO words", words == taken && want.size() == 0);

    // PIO and the stream at once
    go  = 1'b1;
    gap = 50;
    pio(1000, 3);
    go = 1'b0;
    repeat (4) @(posedge clk);
    drain();
    frame(-1, st);
    check("mixed words", words == taken && want.size() == 0);

    // no reader: full, the stream waits; after 2^HOLD_W clocks the tap is off
    // and the stream free. The next key gets only the words after it
    gap = 0;
    go  = 1'b1;
    repeat (4500) @(posedge clk);
    check("full, it waits", !rdy);
    repeat (1 << HOLD_W) @(posedge clk);
    h0 = halted;
    t0 = taken;
    check("off by itself", !dut.on);
    repeat (2000) @(posedge clk);
    check("... and free", halted == h0 && taken == t0);
    want.delete();

    frame(0, st);
    go = 1'b0;
    repeat (4) @(posedge clk);
    words = 0;
    drain();
    frame(-1, st);
    check($sformatf("only the new words: %0d of %0d", words, taken - t0),
          words == taken - t0 && words > 0 && want.size() == 0);

    $display("%0d words, the stream waited %0d clocks: %s", taken, halted,
             (errors == 0) ? "TEST PASSED" : "TEST FAILED");
    if (errors != 0) begin
      $fatal(1);
    end
    $finish;
  end

endmodule : tb_dma_spi_tap

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 25, 2026
// -----------------------------------------------------------------------------
