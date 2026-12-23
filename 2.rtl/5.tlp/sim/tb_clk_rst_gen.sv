// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_clk_rst_gen: the EP's resets (2.rtl/clk_rst_gen.sv), PCLK running all
//   the time, and phy_rdy driven by the bench, not a SerDes:
//     1. out of configuration and PERST#: rst_pipe_n on clk_aon, then
//        mac_rst_n on PCLK once phy_rdy is high
//     2. PERST# with phy_rdy held high: mac_rst_n asserts at once, and is
//        released on PCLK after rst_pipe_n. A SerDes that keeps TX_RESET_DONE
//        through its PLL reset must not keep the MAC out of reset
//     3. phy_rdy low alone: mac_rst_n asserts, rst_pipe_n stays high
//   Every release of mac_rst_n comes at a PCLK edge, of rst_pipe_n at a
//   clk_aon edge.
//==========================================================================

module tb_clk_rst_gen;

  logic clk_brd = 1'b0;
  logic pclk = 1'b0;
  // Both start high and fall: with random start values (INIT_SEED) an
  // asynchronous reset needs an edge, as the chip gives it at power-up
  logic perst_n = 1'b1;
  logic phy_rdy = 1'b1;
  logic clk_aon, rst_pipe_n, mac_rst_n;
  int   errors = 0;

  always #20ns clk_brd = ~clk_brd;  // 25 MHz, the ULX5M-M2
  initial begin
    #7ns;
    forever #16ns pclk = ~pclk;  // 31.25 MHz, not in step with clk_brd
  end

  clk_rst_gen dut (
      .clk_brd(clk_brd), .perst_n(perst_n), .pclk(pclk), .phy_rdy(phy_rdy), .clk_aon(clk_aon),
      .rst_pipe_n(rst_pipe_n), .mac_rst_n(mac_rst_n)
  );

  task automatic fail(input string what);
    $display("[%0t] ERROR: %s", $time, what);
    errors++;
  endtask

  task automatic is_1(input string what, input logic got, input logic want);
    if (got !== want) fail($sformatf("%s: %b, expected %b", what, got, want));
  endtask

  // Releases only at their own clock's edge
  time t_pclk = 0, t_aon = 0;
  always @(posedge pclk) t_pclk = $time;
  always @(posedge clk_aon) t_aon = $time;
  always @(posedge mac_rst_n) if ($time != t_pclk) fail("mac_rst_n released off a PCLK edge");
  always @(posedge rst_pipe_n) if ($time != t_aon) fail("rst_pipe_n released off a clk_aon edge");

  // mac_rst_n follows rst_pipe_n: never out of reset while it is low. Checked
  // between edges: a reset that starts low takes effect at the first one
  always @(negedge pclk) if (rst_pipe_n === 1'b0 && mac_rst_n !== 1'b0) fail("mac_rst_n high in PIPE Reset#");

  initial begin
    //---- 1. out of reset ----
    #3ns;
    perst_n = 1'b0;
    phy_rdy = 1'b0;
    #300ns;
    is_1("rst_pipe_n in PERST#", rst_pipe_n, 1'b0);
    is_1("mac_rst_n in PERST#", mac_rst_n, 1'b0);
    perst_n = 1'b1;
    #200ns;
    is_1("rst_pipe_n after PERST#", rst_pipe_n, 1'b1);
    is_1("mac_rst_n before phy_rdy", mac_rst_n, 1'b0);
    @(negedge pclk);
    phy_rdy = 1'b1;
    #200ns;
    is_1("mac_rst_n after phy_rdy", mac_rst_n, 1'b1);

    //---- 2. PERST#, phy_rdy held high ----
    #3ns;
    perst_n = 1'b0;
    #1ns;
    is_1("rst_pipe_n, PERST# asserted", rst_pipe_n, 1'b0);
    is_1("mac_rst_n, PERST# asserted", mac_rst_n, 1'b0);
    #500ns;
    is_1("mac_rst_n held in PERST#", mac_rst_n, 1'b0);
    perst_n = 1'b1;
    @(posedge rst_pipe_n);
    #1ns;
    is_1("mac_rst_n: not with rst_pipe_n", mac_rst_n, 1'b0);
    #200ns;
    is_1("mac_rst_n after PERST#", mac_rst_n, 1'b1);

    //---- 3. phy_rdy low alone ----
    #5ns;
    phy_rdy = 1'b0;
    #1ns;
    is_1("mac_rst_n, phy_rdy low", mac_rst_n, 1'b0);
    is_1("rst_pipe_n, phy_rdy low", rst_pipe_n, 1'b1);
    #300ns;
    phy_rdy = 1'b1;
    #200ns;
    is_1("mac_rst_n, phy_rdy back", mac_rst_n, 1'b1);

    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_clk_rst_gen

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 23, 2026
// -----------------------------------------------------------------------------
