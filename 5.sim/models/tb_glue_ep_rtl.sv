// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_glue_ep_rtl: EP=rtl IFACE=pipe, tb.g_ep_rtl. The dump (make DUMP=1).
//   Compiled only with that mode (Makefile TB_GLUE) and bound into tb:
//   its dotted references reach a module the other modes do not compile,
//   and Verilator resolves those even in a generate block not taken (tb.sv).
//==========================================================================

module tb_glue_ep_rtl #(
    parameter bit DUMP = 1'b0  // tb's
) ();

  // the core reset, for tb.sv's $asserton
  assign tb.dut_mac_rst_n = tb.g_ep_rtl.dut.mac_rst_n;

  // Power-up. On the chip an asynchronous reset acts on its level: from
  // configuration on, the reset chain holds the EP's flops in reset before
  // their first clock. Here it acts on an edge, and with random start values
  // (INIT_SEED) a reset source may start released, or at its reset level
  // with no edge: the first PCLK would then clock the SOC on random state (a
  // random store into its RAM). So each reset source falls once, at 1 ns,
  // before any clock, and keeps 0 until its own logic moves it
  initial begin
    force tb.g_ep_rtl.dut.u_clk_rst_gen.rst_pipe_q = 1'b1;
    force tb.g_ep_rtl.dut.u_clk_rst_gen.mac_rst_q  = 1'b1;
    force tb.g_ep_rtl.dut.u_core.core_rst_n        = 1'b1;
    #(1 * 1ns);
    force tb.g_ep_rtl.dut.u_clk_rst_gen.rst_pipe_q = 1'b0;
    force tb.g_ep_rtl.dut.u_clk_rst_gen.mac_rst_q  = 1'b0;
    force tb.g_ep_rtl.dut.u_core.core_rst_n        = 1'b0;
    #(1 * 1ns);
    release tb.g_ep_rtl.dut.u_clk_rst_gen.rst_pipe_q;
    release tb.g_ep_rtl.dut.u_clk_rst_gen.mac_rst_q;
    release tb.g_ep_rtl.dut.u_core.core_rst_n;
  end

  if (DUMP) begin : g_dump
    initial begin
      $dumpfile("tb_rtl.fst");
      $dumpvars(1, tb);
      $dumpvars(1, tb.g_rc.u_rc);
      $dumpvars(2, tb.g_ep_rtl.dut.u_core.wavecrux);
      $dumpvars(1, tb.g_ep_rtl.dut.u_soc.cpu_view);
    end
  end : g_dump

endmodule : tb_glue_ep_rtl

bind tb tb_glue_ep_rtl #(.DUMP(DUMP)) u_glue ();

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 24, 2026
// -----------------------------------------------------------------------------
