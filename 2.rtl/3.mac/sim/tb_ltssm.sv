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
//   And what waits for the PHY's PhyStatus (#12), the PHY's answers given late
//   or not at all:
//     6. after reset: no receiver detection before the PHY is ready
//     7. detection: found, Polling; not found, Detect.Quiet at once, and the next
//        one after a pause of 1 us
//     8. P1 to P0: electrical idle until it is done; a PHY that never answers
//     9. P0 to P1: no detection before it is done
//==========================================================================

module tb_ltssm
  import pipe_pkg::*;
  import mac_pkg::*;
;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5ns clk = ~clk;

  logic phy_status = 1'b1;
  rx_status_e rx_status = RX_OK;
  logic timeout = 1'b0, rx_os = 1'b0, os_valid = 1'b0, rx_idle = 1'b0, tx_os = 1'b0, tx_idle = 1'b0, tx_poll = 1'b0;
  logic retrain = 1'b0, elec_idle = 1'b1, link_det = 1'b0, lane_det = 1'b0;
  logic tx_det, tx_idle_o, p0;
  logic tx_det_q = 1'b0, p0_q = 1'b0;
  ltssm_state_e st;
  int errors = 0;

  ccfpga_LTSSM_fsm dut (
      .i_reset_n(rst_n), .i_pclk(clk), .i_phy_status(phy_status), .i_rx_status(rx_status), .i_timeout_clk(timeout), .i_timeout_os(1'b0),
      .i_rx_os_flag(rx_os), .i_os_valid(os_valid), .i_rx_idle_flag(rx_idle), .i_tx_os_flag(tx_os),
      .i_tx_idle_flag(tx_idle), .i_tx_poll_flag(tx_poll), .i_rx_rec_cfg_flag(1'b0), .i_rx_rec_idle_flag(1'b0),
      .i_retrain(retrain), .i_rx_elec_idle(elec_idle), .i_link_detected(link_det), .i_lane_detected(lane_det),
      .o_tx_detect_rx(tx_det), .o_p0(p0), .o_tx_elec_idle(tx_idle_o), .o_tx_compliance(/*LINT:OK*/),
      .o_send_os_trigger(/*LINT:OK*/), .o_send_idle_trigger(/*LINT:OK*/), .o_send_data_trigger(/*LINT:OK*/),
      .o_fsm_state(st), .o_timeout_clk_rst(/*LINT:OK*/), .o_timeout_os_rst(/*LINT:OK*/), .o_rx_flag_rst(/*LINT:OK*/),
      .o_tx_flag_rst(/*LINT:OK*/), .o_tx_poll_flag_rst(/*LINT:OK*/), .o_rx_rec_cfg_flag_rst(/*LINT:OK*/),
      .o_rx_rec_idle_flag_rst(/*LINT:OK*/), .o_link_detected_rst(/*LINT:OK*/), .o_lane_detected_rst(/*LINT:OK*/)
  );

  // PIPE 7.1, 8.7: TxDetectRx goes low before the power state changes, and is
  // high only in P1
  always @(posedge clk) begin
    tx_det_q <= tx_det;
    p0_q     <= p0;
    if (rst_n && ((p0 != p0_q) && tx_det_q || p0 && tx_det)) begin
      $display("ERROR: PowerDown changes with TxDetectRx high in the clock before, or detection in P0");
      errors++;
    end
  end

  task automatic expect_st(input string what, input ltssm_state_e want);
    if (st != want) begin
      $display("ERROR: %s: %s, expected %s", what, st.name(), want.name());
      errors++;
    end
  endtask

  task automatic expect_out(input string what, input logic det, input logic idle);
    if (tx_det != det || tx_idle_o != idle) begin
      $display("ERROR: %s: TxDetectRx %0d TxElecIdle %0d, expected %0d %0d", what, tx_det, tx_idle_o, det, idle);
      errors++;
    end
  endtask

  // on to the next detection: not before so many clocks, and within 40
  task automatic to_active(input string what, input int least);
    int n;
    n = 0;
    while (st != DETECT_ACTIVE && n < 40) begin
      @(negedge clk);
      n++;
    end
    expect_st(what, DETECT_ACTIVE);
    if (n < least) begin
      $display("ERROR: %s: after %0d clocks, at least %0d expected", what, n, least);
      errors++;
    end
  endtask

  // the PHY's answer: a receiver
  task automatic detected();
    rx_status  = RX_DETECTED;
    phy_status = 1'b1;
    @(negedge clk);
    rx_status  = RX_OK;
    phy_status = 1'b0;
  endtask

  task automatic stays(input string what, input ltssm_state_e want);
    repeat (60) begin
      @(negedge clk);
      expect_st(what, want);
    end
  endtask

  // every condition met, until the state is there; then none. PhyStatus is a
  // pulse in the PHY, but here high all the way: each wait ends in a clock
  task automatic walk_to(input ltssm_state_e want);
    int n;
    n         = 0;
    rx_status  = RX_DETECTED;
    phy_status = 1'b1;
    elec_idle = 1'b0;
    {rx_os, tx_os, tx_poll, rx_idle, tx_idle, link_det, lane_det} = '1;
    while (st != want && n < 200) begin
      @(negedge clk);
      n++;
    end
    {rx_os, tx_os, tx_poll, rx_idle, tx_idle, link_det, lane_det} = '0;
    phy_status = 1'b0;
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
    rst_n     = 1'b1;
    elec_idle = 1'b0;  // the partner is there: Detect.Quiet waits for the PHY only

    stays("6: PhyStatus still high", DETECT_QUIET);
    phy_status = 1'b0;
    to_active("6: the PHY ready", 0);
    expect_out("6: detection asked", 1'b1, 1'b1);

    stays("7: no answer yet", DETECT_ACTIVE);
    timeout = 1'b1;  // a PHY that never answers
    @(negedge clk);
    timeout = 1'b0;
    expect_st("7: no answer at all", PRE_DETECT_QUIET);
    to_active("7: asked again", 31);
    rx_status = RX_DETECTED;  // without PhyStatus it means nothing
    @(negedge clk);
    expect_st("7: RxStatus alone", DETECT_ACTIVE);
    rx_status  = RX_OK;
    phy_status = 1'b1;
    @(negedge clk);
    phy_status = 1'b0;
    expect_st("7: not found", PRE_DETECT_QUIET);
    to_active("7: again, after a pause", 31);
    detected();
    expect_st("7: found", PRE_POLLING_ACTIVE);

    stays("8: not in P0 yet", PRE_POLLING_ACTIVE);
    expect_out("8: electrical idle", 1'b0, 1'b1);
    phy_status = 1'b1;
    @(negedge clk);
    phy_status = 1'b0;
    @(negedge clk);
    expect_st("8: in P0", POLLING_ACTIVE);
    expect_out("8: out of electrical idle", 1'b0, 1'b0);

    timeout = 1'b1;  // Polling fails: back to Detect, and to P1
    @(negedge clk);
    timeout = 1'b0;
    stays("9: not in P1 yet", DETECT_QUIET);
    expect_out("9: no detection asked", 1'b0, 1'b1);
    phy_status = 1'b1;  // RxStatus 000 with it: no detection's result
    @(negedge clk);
    phy_status = 1'b0;
    to_active("9: in P1", 0);

    detected();
    repeat (20) @(negedge clk);
    timeout = 1'b1;
    @(negedge clk);
    timeout = 1'b0;
    expect_st("8: the PHY never in P0", PRE_DETECT_QUIET);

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
