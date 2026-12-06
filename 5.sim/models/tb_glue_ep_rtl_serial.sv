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
    parameter bit DUMP = 1'b0  // tb's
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

bind tb tb_glue_ep_rtl_serial #(.DUMP(DUMP)) u_glue ();

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 24, 2026
// -----------------------------------------------------------------------------
