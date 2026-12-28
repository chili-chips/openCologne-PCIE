// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_glue_ep_rtl_serial: EP=rtl IFACE=serial, tb.g_ep_rtl_serial. The SerDes
//   pins of top, which are not its ports (no GateMate netlist reaches
//   them): its nets, by hierarchy. And the dump (make DUMP=1).
//   Compiled only with that mode (Makefile TB_GLUE) and bound into tb:
//   its dotted references reach a module the other modes do not compile,
//   and Verilator resolves those even in a generate block not taken (tb.sv).
//==========================================================================

module tb_glue_ep_rtl_serial #(
    parameter bit DUMP = 1'b0,  // tb's
    parameter bit SSC  = 1'b0   // tb's
) ();

  // the core reset, for tb.sv's $asserton
  assign tb.dut_mac_rst_n = tb.g_ep_rtl_serial.dut.u_pcie_top.mac_rst_n;

  // Power-up. On the chip an asynchronous reset acts on its level: from
  // configuration on, the reset chain holds the EP's flops in reset before
  // their first clock. Here it acts on an edge, and with random start values
  // (INIT_SEED) a reset source may start released, or at its reset level
  // with no edge: the first PCLK would then clock the SOC on random state (a
  // random store into its RAM). So each reset source falls once, at 1 ns,
  // before any clock, and keeps 0 until its own logic moves it
  initial begin
    force tb.g_ep_rtl_serial.dut.u_pcie_top.u_clk_rst_gen.rst_pipe_q = 1'b1;
    force tb.g_ep_rtl_serial.dut.u_pcie_top.u_clk_rst_gen.mac_rst_q  = 1'b1;
    force tb.g_ep_rtl_serial.dut.u_pcie_top.u_core.core_rst_n        = 1'b1;
    #(1 * 1ns);
    force tb.g_ep_rtl_serial.dut.u_pcie_top.u_clk_rst_gen.rst_pipe_q = 1'b0;
    force tb.g_ep_rtl_serial.dut.u_pcie_top.u_clk_rst_gen.mac_rst_q  = 1'b0;
    force tb.g_ep_rtl_serial.dut.u_pcie_top.u_core.core_rst_n        = 1'b0;
    #(1 * 1ns);
    release tb.g_ep_rtl_serial.dut.u_pcie_top.u_clk_rst_gen.rst_pipe_q;
    release tb.g_ep_rtl_serial.dut.u_pcie_top.u_clk_rst_gen.mac_rst_q;
    release tb.g_ep_rtl_serial.dut.u_pcie_top.u_core.core_rst_n;
  end

  assign tb.g_ep_rtl_serial.dut.refclk  = tb.refclk;
  assign tb.g_ep_rtl_serial.dut.ser_rxp = tb.ser_dn_p;
  assign tb.g_ep_rtl_serial.dut.ser_rxn = tb.ser_dn_n;
  assign tb.ser_up                      = tb.g_ep_rtl_serial.dut.ser_txp;
  assign tb.ser_up_n                    = tb.g_ep_rtl_serial.dut.ser_txn;

  // SSC (make SSC=1): the SerDes PLL must follow the spread REFCLK (#82).
  // A cycle slip, the PLL's phase off by a whole REFCLK period, fails the
  // run at once. The end gives the phase range against REFCLK (+ late)
  if (SSC) begin : g_ssc_check
    real ph_lo = 0.0;
    real ph_hi = 0.0;

    always @(tb.g_ep_rtl_serial.dut.u_phy_top.u_serdes.pll_phase_err) begin
      if (tb.g_ep_rtl_serial.dut.u_phy_top.u_serdes.pll_phase_err < ph_lo) begin
        ph_lo = tb.g_ep_rtl_serial.dut.u_phy_top.u_serdes.pll_phase_err;
      end
      if (tb.g_ep_rtl_serial.dut.u_phy_top.u_serdes.pll_phase_err > ph_hi) begin
        ph_hi = tb.g_ep_rtl_serial.dut.u_phy_top.u_serdes.pll_phase_err;
      end
    end

    always @(tb.g_ep_rtl_serial.dut.u_phy_top.u_serdes.pll_slips) begin
      if (tb.g_ep_rtl_serial.dut.u_phy_top.u_serdes.pll_slips != 0) begin
        $fatal(1, "SSC CHECK: FAIL, the SerDes PLL slipped a cycle against REFCLK (PLL_CI %0d, phase %.2f to %.2f ns)",
               tb.g_ep_rtl_serial.dut.u_phy_top.u_serdes.pll_ci, ph_lo, ph_hi);
      end
    end

    final begin
      $display("SSC CHECK: PLL_CI %0d, %0d PLL cycle slips, phase %.2f to %.2f ns",
               tb.g_ep_rtl_serial.dut.u_phy_top.u_serdes.pll_ci,
               tb.g_ep_rtl_serial.dut.u_phy_top.u_serdes.pll_slips, ph_lo, ph_hi);
    end
  end : g_ssc_check

  if (DUMP) begin : g_dump
    initial begin
      $dumpfile("tb_rtl_serial.fst");
      $dumpvars(1, tb);
      $dumpvars(1, tb.g_rc_serial.u_rc);
      $dumpvars(2, tb.g_ep_rtl_serial.dut.u_pcie_top.u_core.wavecrux);
      $dumpvars(1, tb.g_ep_rtl_serial.dut.u_pcie_top.u_soc.cpu_view);
    end
  end : g_dump

endmodule : tb_glue_ep_rtl_serial

bind tb tb_glue_ep_rtl_serial #(.DUMP(DUMP), .SSC(SSC)) u_glue ();

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 24, 2026
// -----------------------------------------------------------------------------
