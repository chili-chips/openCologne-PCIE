// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_rx_watch: mac_rx_watch on its own (#48).
//     1. a SKP Ordered Set every 1538 symbols and 4 KB, in every place of the
//        word and across two, with three SKPs or one: never lost
//     2. none any more: lost after 128 us, not before, and not 10% after
//     3. COM alone, or SKP alone, is no SKP Ordered Set
//     4. RxValid low: lost after 2 us; a clock less, not
//     5. outside L0: never; and L0 entered anew starts from 0
//==========================================================================

module tb_rx_watch
  import pipe_pkg::*;
;

  localparam int SKP_CLKS = 128_000 / 32;  // the spec's window, in clocks of 32 ns
  localparam int GAP_CLKS = (1538 + 4096 + 28) / 8;  // the longest between two SKP Ordered Sets

  logic clk = 1'b0;
  logic rst = 1'b1;
  always #16ns clk = ~clk;

  logic l0 = 1'b0, rx_valid = 1'b1, lost;
  pipe_flags_t com = '0, skp = '0;
  int errors = 0;

  mac_rx_watch #(.CYCLE_TIME(32)) dut (.clk(clk), .rst(rst), .l0(l0), .rx_valid(rx_valid), .com(com), .skp(skp), .lost(lost));

  task automatic check(input string what, input logic want);
    if (lost !== want) begin
      $display("ERROR: %s: lost %0d, expected %0d", what, lost, want);
      errors++;
    end
  endtask

  // a SKP Ordered Set, its COM in the given place, with so many SKPs
  task automatic skp_os(input int at, input int skps);
    logic [15:0] c, s;
    c = 16'd1 << at;
    s = ((16'd1 << skps) - 16'd1) << (at + 1);
    com = c[7:0];
    skp = s[7:0];
    @(negedge clk);
    com = c[15:8];
    skp = s[15:8];
    @(negedge clk);
    com = '0;
    skp = '0;
  endtask

  // clocks until it is lost, at most so many
  task automatic until_lost(input int most, output int n);
    n = 0;
    while (!lost && n < most) begin
      @(negedge clk);
      n++;
    end
  endtask

  // out of L0 for two clocks, and in again
  task automatic again();
    l0 = 1'b0;
    repeat (2) @(negedge clk);
    check("out of L0", 1'b0);
    l0 = 1'b1;
  endtask

  initial begin
    int n;
    repeat (4) @(negedge clk);
    rst = 1'b0;
    l0  = 1'b1;

    for (int skps = 1; skps <= 3; skps += 2) begin
      for (int at = 0; at < 8; at++) begin
        repeat (8) begin
          skp_os(at, skps);
          repeat (GAP_CLKS) @(negedge clk);
        end
        check($sformatf("1: SKP Ordered Sets, COM in %0d, %0d SKP", at, skps), 1'b0);
      end
    end

    skp_os(0, 3);
    until_lost(2 * SKP_CLKS, n);
    if (n < SKP_CLKS || n > SKP_CLKS * 11 / 10) begin
      $display("ERROR: 2: lost after %0d clocks, %0d to 10%% more expected", n, SKP_CLKS);
      errors++;
    end
    skp_os(0, 3);
    check("2: held until L0 is left", 1'b1);

    again();
    for (int i = 0; i < 2 * SKP_CLKS; i++) begin
      com = (i % 4 == 0) ? 8'h81 : '0;
      skp = (i % 4 == 2) ? 8'h81 : '0;
      @(negedge clk);
    end
    com = '0;
    skp = '0;
    check("3: COM or SKP alone", 1'b1);

    again();
    skp_os(0, 3);
    rx_valid = 1'b0;
    until_lost(1000, n);
    if (n < 2000 / 32 || n > 2500 / 32) begin
      $display("ERROR: 4: lost after %0d clocks without RxValid", n);
      errors++;
    end
    rx_valid = 1'b1;
    again();
    repeat (20) begin  // 62 clocks low, then high
      rx_valid = 1'b0;
      repeat (2000 / 32) @(negedge clk);
      rx_valid = 1'b1;
      skp_os(3, 3);
      check("4: RxValid back in time", 1'b0);
    end

    l0       = 1'b0;
    rx_valid = 1'b0;
    repeat (2 * SKP_CLKS) begin
      @(negedge clk);
      check("5: outside L0", 1'b0);
    end
    rx_valid = 1'b1;
    l0       = 1'b1;
    repeat (SKP_CLKS) begin
      @(negedge clk);
      check("5: L0 anew", 1'b0);
    end

    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
