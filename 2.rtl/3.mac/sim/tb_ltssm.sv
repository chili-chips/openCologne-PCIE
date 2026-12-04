// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_ltssm: ccfpga_LTSSM_fsm on its own, its timeouts and counters driven
//   by hand, so 24 ms take a clock. Where Recovery.RcvrLock goes
//   (PCIe 2.1, 4.2.6.4.1, #46):
//     1. timeout, no TS1/TS2 with our Link and Lane numbers: Detect
//     2. timeout, one seen, however long ago: Configuration
//     3. one seen in L0 or on the way in, none since: Detect
//     4. one seen in the RcvrLock before, none in this one: Detect
//     5. eight in a row, on the timeout's clock too: Recovery.RcvrCfg
//==========================================================================

module tb_ltssm
  import pipe_pkg::*;
  import mac_pkg::*;
;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5ns clk = ~clk;

  rx_status_e rx_status = RX_OK;
  logic timeout = 1'b0, rx_os = 1'b0, os_valid = 1'b0, rx_idle = 1'b0, tx_os = 1'b0, tx_idle = 1'b0, tx_poll = 1'b0;
  logic retrain = 1'b0, elec_idle = 1'b1, link_det = 1'b0, lane_det = 1'b0;
  ltssm_state_e st;
  int errors = 0;

  ccfpga_LTSSM_fsm dut (
      .i_reset_n(rst_n), .i_pclk(clk), .i_rx_status(rx_status), .i_timeout_clk(timeout), .i_timeout_os(1'b0),
      .i_rx_os_flag(rx_os), .i_os_valid(os_valid), .i_rx_idle_flag(rx_idle), .i_tx_os_flag(tx_os),
      .i_tx_idle_flag(tx_idle), .i_tx_poll_flag(tx_poll), .i_rx_rec_cfg_flag(1'b0), .i_rx_rec_idle_flag(1'b0),
      .i_retrain(retrain), .i_rx_elec_idle(elec_idle), .i_link_detected(link_det), .i_lane_detected(lane_det),
      .o_tx_detect_rx(/*LINT:OK*/), .o_tx_elec_idle(/*LINT:OK*/), .o_tx_compliance(/*LINT:OK*/),
      .o_send_os_trigger(/*LINT:OK*/), .o_send_idle_trigger(/*LINT:OK*/), .o_send_data_trigger(/*LINT:OK*/),
      .o_fsm_state(st), .o_timeout_clk_rst(/*LINT:OK*/), .o_timeout_os_rst(/*LINT:OK*/), .o_rx_flag_rst(/*LINT:OK*/),
      .o_tx_flag_rst(/*LINT:OK*/), .o_tx_poll_flag_rst(/*LINT:OK*/), .o_rx_rec_cfg_flag_rst(/*LINT:OK*/),
      .o_rx_rec_idle_flag_rst(/*LINT:OK*/), .o_link_detected_rst(/*LINT:OK*/), .o_lane_detected_rst(/*LINT:OK*/)
  );

  task automatic expect_st(input string what, input ltssm_state_e want);
    if (st != want) begin
      $display("ERROR: %s: %s, expected %s", what, st.name(), want.name());
      errors++;
    end
  endtask

  // every condition met, until the state is there; then none
  task automatic walk_to(input ltssm_state_e want);
    int n;
    n         = 0;
    rx_status = RX_DETECTED;
    elec_idle = 1'b0;
    {rx_os, tx_os, tx_poll, rx_idle, tx_idle, link_det, lane_det} = '1;
    while (st != want && n < 200) begin
      @(negedge clk);
      n++;
    end
    {rx_os, tx_os, tx_poll, rx_idle, tx_idle, link_det, lane_det} = '0;
    expect_st("walk", want);
  endtask

  task automatic to_rcvrlock();
    walk_to(L0);
    retrain = 1'b1;
    @(negedge clk);
    retrain = 1'b0;
    @(negedge clk);
    expect_st("retrain", RECOVERY_RCVRLOCK);
  endtask

  task automatic see_ts();
    os_valid = 1'b1;
    @(negedge clk);
    os_valid = 1'b0;
  endtask

  task automatic time_out(input string what, input ltssm_state_e want);
    repeat (20) @(negedge clk);
    expect_st({what, ", before the timeout"}, RECOVERY_RCVRLOCK);
    timeout = 1'b1;
    @(negedge clk);
    timeout = 1'b0;
    expect_st(what, want);
  endtask

  initial begin
    repeat (4) @(negedge clk);
    rst_n = 1'b1;

    to_rcvrlock();
    time_out("1: no TS", PRE_DETECT_QUIET);

    to_rcvrlock();
    see_ts();
    time_out("2: one TS", PRE_CONFIG_LINKWIDTH_START);

    walk_to(L0);
    see_ts();
    retrain  = 1'b1;
    os_valid = 1'b1;
    @(negedge clk);
    retrain = 1'b0;
    @(negedge clk);
    os_valid = 1'b0;
    time_out("3: a TS in L0 and on the way in", PRE_DETECT_QUIET);

    to_rcvrlock();
    see_ts();
    rx_os = 1'b1;
    @(negedge clk);
    rx_os = 1'b0;
    expect_st("4: eight TS", PRE_RECOVERY_RCVRCFG);
    walk_to(RECOVERY_IDLE);
    timeout = 1'b1;  // the first Idle timeout: to RcvrLock again (#34)
    @(negedge clk);
    timeout = 1'b0;
    @(negedge clk);
    time_out("4: a TS in the RcvrLock before", PRE_DETECT_QUIET);

    to_rcvrlock();
    see_ts();
    rx_os   = 1'b1;
    timeout = 1'b1;
    @(negedge clk);
    rx_os   = 1'b0;
    timeout = 1'b0;
    expect_st("5: eight TS with the timeout", PRE_RECOVERY_RCVRCFG);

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
