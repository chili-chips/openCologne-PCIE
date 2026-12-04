// SPDX-FileCopyrightText: 2025-2026 Cologne Chip AG
//
// SPDX-License-Identifier: BSD-3-Clause

// Refined in the NLnet-funded openCologne-PCIE project,
// executed by Chili.CHIPS and Intergalaktik doo

//----------------------------------------------------------------------------
// Description: This module defines the LTSSM for PCIe
// - It handles the state transitions and based on input flags and conditions
// - Outputs appropriate triggers for OS, IDLE, and data transmission
// - Outputs reset flags for timeouts, Rx/Tx counters, and link/lane detection
//============================================================================

module ccfpga_LTSSM_fsm
  import pipe_pkg::*;
  import mac_pkg::*;
(
    input logic       i_reset_n,           // Asynchronous Reset
    input logic       i_pclk,              // Parallel Interface Clock
    input logic       i_phy_status,        // PIPE PhyStatus
    input rx_status_e i_rx_status,         // Receiver Status
    // The Idle states take the Idle flags, the others the ordered set ones, and
    // each state its own timeout. One flag picked by the state outside, then
    // read by state here, decoded the state twice in one PCLK: the worst path
    input logic       i_timeout_clk,       // Timeout Flag: the time
    input logic       i_timeout_os,        // Timeout Flag: TS1 with PAD Link and Lane
    input logic       i_rx_os_flag,        // Rx Flag, ordered sets
    input logic       i_os_valid,          // a TS1/TS2 with our Link and Lane numbers (a pulse)
    input logic       i_rx_idle_flag,      // Rx Flag, Idle
    input logic       i_tx_os_flag,        // Tx Flag, ordered sets
    input logic       i_tx_idle_flag,      // Tx Flag, Idle
    // Separate tx/rx flags due to different handling in these states
    input logic       i_tx_poll_flag,      // Polling Active Tx flag
    input logic       i_rx_rec_cfg_flag,   // Recovery Rcvrcfg Rx flag
    input logic       i_rx_rec_idle_flag,  // Recovery Idle Rx flag
    input logic       i_retrain,           // L0 to Recovery: the DLL, or a deaf receiver

    input logic i_rx_elec_idle,   // Electrical Idle at Receiver
    input logic i_link_detected,  // Link number Detected
    input logic i_lane_detected,  // Lane number Detected

    output logic o_tx_detect_rx,  // Receiver Detection (P1)/Loopback (P0)
    output logic o_p0,  // PowerDown: P0, or P1
    output logic o_tx_elec_idle,  // Electrical Idle
    output logic [DATA_BYTES-1:0] o_tx_compliance,  // Compliance Pattern
    output logic o_send_os_trigger,  // Trigger the sending of OS
    output logic o_send_idle_trigger,  // Trigger the sending of IDLE
    output logic o_send_data_trigger,  // Trigger the sending of data
    output ltssm_state_e o_fsm_state,  // fsm status
    output logic o_timeout_clk_rst,  // Timeout Reset
    output logic o_timeout_os_rst,  // OS Timeout Reset
    output logic o_rx_flag_rst,  // Rx Flag Reset
    output logic o_tx_flag_rst,  // Tx Flag Reset
    // Separate tx/rx flags due to different handling in these states
    output logic o_tx_poll_flag_rst,  // Polling Active Tx flag Reset
    output logic o_rx_rec_cfg_flag_rst,  // Recovery Rcvrcfg Rx flag Reset
    output logic o_rx_rec_idle_flag_rst,  // Recovery Idle Rx flag Reset

    output logic o_link_detected_rst,  // Link Detected Reset
    output logic o_lane_detected_rst   // Lane Detected Reset
);

  // FSM states: ltssm_state_e in mac_pkg
  ltssm_state_e s_state, s_next_state;

  // idle_to_rlock_transitioned (PCIe 2.1, 4.2.6.3.6, 4.2.6.4.5): set when an
  // Idle state's 2 ms timeout goes to Recovery.RcvrLock; with it set, the
  // next such timeout goes to Detect. L0 and Detect clear it (#34)
  logic idle_to_rlock;
  logic idle_timeout;  // the timeout in Configuration.Idle or Recovery.Idle

  assign idle_timeout = i_timeout_clk & ((s_state == CONFIG_IDLE) | (s_state == RECOVERY_IDLE));

  always_ff @(posedge i_pclk, negedge i_reset_n) begin
    if (!i_reset_n) begin
      idle_to_rlock <= 1'b0;
    end
    else if ((s_state == L0) | (s_state == DETECT_QUIET)) begin
      idle_to_rlock <= 1'b0;
    end
    else if (idle_timeout & (s_next_state == PRE_RECOVERY_RCVRLOCK)) begin
      idle_to_rlock <= 1'b1;
    end
  end

  // At least one TS1 or TS2 with our Link and Lane numbers in this
  // Recovery.RcvrLock: its 24 ms timeout then goes to Configuration, not
  // Detect (4.2.6.4.1, #46)
  logic rlock_seen;

  always_ff @(posedge i_pclk, negedge i_reset_n) begin
    if (!i_reset_n) begin
      rlock_seen <= 1'b0;
    end
    else begin
      rlock_seen <= (s_state == RECOVERY_RCVRLOCK) & (rlock_seen | i_os_valid);
    end
  end

  // PhyStatus (#12): high from reset until the PHY is ready (PIPE 7.1, 8.2), then
  // a pulse as each power-state change (8.3.1) or receiver detection (8.7) ends.
  // Required: nothing new before it, so no detection and no TS1 while the PHY
  // still changes its power state (8.3.1)
  logic phy_up;  // the PHY is out of reset
  logic phy_p0;  // the power state it is in: P0, or P1
  logic want_p0;  // the one we ask for: PowerDown
  logic poll_q;  // in PRE_POLLING_ACTIVE for a clock: TxDetectRx is low, PowerDown may change (8.7)
  logic phy_ready;

  always_comb begin
    unique case (s_state)
      DETECT_QUIET, DETECT_ACTIVE, PRE_DETECT_ACTIVE, PRE_DETECT_QUIET: want_p0 = 1'b0;
      PRE_POLLING_ACTIVE:                                               want_p0 = poll_q;
      default:                                                          want_p0 = 1'b1;
    endcase
  end

  assign o_p0      = want_p0;
  assign phy_ready = phy_up & (phy_p0 == want_p0);

  always_ff @(posedge i_pclk, negedge i_reset_n) begin
    if (!i_reset_n) begin
      poll_q <= 1'b0;
    end
    else begin
      poll_q <= (s_state == PRE_POLLING_ACTIVE);
    end
  end

  always_ff @(posedge i_pclk, negedge i_reset_n) begin
    if (!i_reset_n) begin
      phy_up <= 1'b0;
      phy_p0 <= 1'b0;  // P1 after reset
    end
    else if (!phy_up) begin
      phy_up <= ~i_phy_status;
    end
    else if (i_phy_status) begin  // a detection's pulse changes nothing: P1 is there and asked for
      phy_p0 <= want_p0;
    end
  end

  // Our choice: Detect.Quiet lasts 32 clocks at least, 1 us, so that the line
  // settles between two receiver detections, also while the partner already
  // sends. Base 2.1, 4.2.6.1.1 has no minimum at 2.5 GT/s: 12 ms, or Electrical
  // Idle broken
  logic [4:0] quiet_cnt;
  logic       quiet_ok;

  assign quiet_ok = (quiet_cnt == '1);

  always_ff @(posedge i_pclk, negedge i_reset_n) begin
    if (!i_reset_n) begin
      quiet_cnt <= '0;
    end
    else if (s_state != DETECT_QUIET) begin
      quiet_cnt <= '0;
    end
    else if (!quiet_ok) begin
      quiet_cnt <= quiet_cnt + 5'd1;
    end
  end

  assign o_fsm_state = s_state;


  //State Register
  always_ff @(posedge i_pclk, negedge i_reset_n) begin
    if (!i_reset_n) begin
      s_state <= DETECT_QUIET;
    end
    else begin
      s_state <= s_next_state;
    end
  end

  //Transition logic
  always_comb begin
    s_next_state = s_state;
    unique case (s_state)
      DETECT_QUIET: begin
        if ((i_timeout_clk | ~i_rx_elec_idle) & phy_ready & quiet_ok) begin
          s_next_state = PRE_DETECT_ACTIVE;
        end
        else begin
          s_next_state = DETECT_QUIET;
        end
      end
      PRE_DETECT_ACTIVE: begin
        s_next_state = DETECT_ACTIVE;
      end
      PRE_DETECT_QUIET: begin
        s_next_state = DETECT_QUIET;
      end
      DETECT_ACTIVE: begin
        // PhyStatus ends the detection, RxStatus is its result (4.2.6.1.2)
        if (i_phy_status & (i_rx_status == RX_DETECTED)) begin
          s_next_state = PRE_POLLING_ACTIVE;
        end
        else if (i_phy_status | i_timeout_clk) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      PRE_POLLING_ACTIVE: begin
        if (phy_ready & poll_q) begin  // in P0: we may leave electrical idle
          s_next_state = POLLING_ACTIVE;
        end
        else if (i_timeout_clk) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      POLLING_ACTIVE: begin
        if ((i_rx_os_flag == 1'b1) && (i_tx_poll_flag == 1'b1)) begin
          s_next_state = PRE_POLLING_CONFIG;
        end
        else if (i_timeout_clk == 1'b1) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      PRE_POLLING_CONFIG: begin
        s_next_state = POLLING_CONFIG;
      end
      POLLING_CONFIG: begin
        if ((i_rx_os_flag == 1'b1) && (i_tx_os_flag == 1'b1)) begin
          s_next_state = PRE_CONFIG_LINKWIDTH_START;
        end
        else if (i_timeout_clk == 1'b1) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      PRE_CONFIG_LINKWIDTH_START: begin
        s_next_state = CONFIG_LINKWIDTH_START_LINKNUM;
      end
      CONFIG_LINKWIDTH_START_LINKNUM: begin
        if (i_link_detected == 1'b1) begin
          s_next_state = PRE_CONFIG_LINKWIDTH_START_CNT;
        end
        else if (i_timeout_clk == 1'b1) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      PRE_CONFIG_LINKWIDTH_START_CNT: begin
        s_next_state = CONFIG_LINKWIDTH_START;
      end
      CONFIG_LINKWIDTH_START: begin
        if (i_rx_os_flag == 1'b1) begin
          s_next_state = PRE_CONFIG_LINKWIDTH_ACCEPT;
        end
        else if (i_timeout_clk == 1'b1) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      PRE_CONFIG_LINKWIDTH_ACCEPT: begin
        s_next_state = CONFIG_LINKWIDTH_ACCEPT_LANENUM;
      end
      CONFIG_LINKWIDTH_ACCEPT_LANENUM: begin
        if (i_lane_detected == 1'b1) begin
          s_next_state = PRE_CONFIG_LINKWIDTH_ACCEPT_CNT;
        end
        else if (i_timeout_clk == 1'b1) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      PRE_CONFIG_LINKWIDTH_ACCEPT_CNT: begin
        s_next_state = CONFIG_LINKWIDTH_ACCEPT;
      end
      CONFIG_LINKWIDTH_ACCEPT: begin
        if (i_rx_os_flag == 1'b1) begin
          s_next_state = PRE_CONFIG_LANENUM_ACCEPT;
        end
        else if (i_timeout_clk | i_timeout_os) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      PRE_CONFIG_LANENUM_ACCEPT: begin
        s_next_state = CONFIG_LANENUM_ACCEPT;
      end
      CONFIG_LANENUM_WAIT: begin
        if (i_rx_os_flag == 1'b1) begin
          s_next_state = PRE_CONFIG_LANENUM_ACCEPT;
        end
        else if (i_timeout_clk | i_timeout_os) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      CONFIG_LANENUM_ACCEPT: begin
        if (i_rx_os_flag == 1'b1) begin
          s_next_state = PRE_CONFIG_COMPLETE;
        end
        else if (i_timeout_os == 1'b1) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      PRE_CONFIG_COMPLETE: begin
        s_next_state = CONFIG_COMPLETE;
      end
      CONFIG_COMPLETE: begin
        if ((i_rx_os_flag == 1'b1) && (i_tx_os_flag == 1'b1)) begin
          s_next_state = PRE_CONFIG_IDLE;
        end
        else if (i_timeout_clk == 1'b1) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      PRE_CONFIG_IDLE: begin
        s_next_state = CONFIG_IDLE;
      end
      CONFIG_IDLE: begin
        if ((i_rx_idle_flag == 1'b1) && (i_tx_idle_flag == 1'b1)) begin
          s_next_state = PRE_L0;
        end
        else if (i_timeout_clk == 1'b1) begin  // first to Recovery.RcvrLock (#34)
          if (idle_to_rlock) begin  // if/else: Icarus takes no ?: of enum values (#18)
            s_next_state = PRE_DETECT_QUIET;
          end
          else begin
            s_next_state = PRE_RECOVERY_RCVRLOCK;
          end
        end
      end
      PRE_L0: begin
        s_next_state = L0;
      end
      L0: begin
        // PCIe 2.1, 4.2.6.5. Required: a TS1 or TS2 from the partner; we
        // take two TS1. "If directed to this state": REPLAY_NUM rolled over in
        // the DLL (3.5.2.1).
        // Optional: no symbol lock (4.2.4.6), or no SKP Ordered Set for 128 us
        // (Electrical Idle inferred, Table 4-6): mac_rx_watch
        if (i_rx_os_flag || i_retrain) begin
          s_next_state = PRE_RECOVERY_RCVRLOCK;
        end
      end
      PRE_RECOVERY_RCVRLOCK: begin
        s_next_state = RECOVERY_RCVRLOCK;
      end
      RECOVERY_RCVRLOCK: begin
        if (i_rx_os_flag == 1'b1) begin
          s_next_state = PRE_RECOVERY_RCVRCFG;
        end
        else if (i_timeout_clk == 1'b1) begin
          if (rlock_seen) begin  // if/else: Icarus takes no ?: of enum values (#18)
            s_next_state = PRE_CONFIG_LINKWIDTH_START;
          end
          else begin
            s_next_state = PRE_DETECT_QUIET;
          end
        end
      end
      PRE_RECOVERY_RCVRCFG: begin
        s_next_state = RECOVERY_RCVRCFG;
      end
      RECOVERY_RCVRCFG: begin
        if ((i_rx_os_flag == 1'b1) && (i_tx_os_flag == 1'b1)) begin
          s_next_state = PRE_RECOVERY_IDLE;
        end
        // Received 2 consecutive TS1 with PAD-Lane
        else if ((i_rx_rec_cfg_flag == 1'b1) && (i_tx_os_flag == 1'b1)) begin
          s_next_state = PRE_CONFIG_LINKWIDTH_START;
        end
        else if (i_timeout_clk == 1'b1) begin
          s_next_state = PRE_DETECT_QUIET;
        end
      end
      PRE_RECOVERY_IDLE: begin
        s_next_state = RECOVERY_IDLE;
      end
      RECOVERY_IDLE: begin
        if ((i_rx_idle_flag == 1'b1) && (i_tx_idle_flag == 1'b1)) begin
          s_next_state = PRE_L0;
        end
        else if ( i_rx_rec_idle_flag == 1'b1 ) // Received 2 consecutive TS1 with PAD-Lane
               begin
          s_next_state = PRE_CONFIG_LINKWIDTH_START;
        end
        else if (i_timeout_clk == 1'b1) begin  // first to Recovery.RcvrLock (#34)
          if (idle_to_rlock) begin  // if/else: Icarus takes no ?: of enum values (#18)
            s_next_state = PRE_DETECT_QUIET;
          end
          else begin
            s_next_state = PRE_RECOVERY_RCVRLOCK;
          end
        end
      end
      default: ;
    endcase
  end

  // Output logic
  always_comb begin
    o_tx_detect_rx         = 1'b0;
    o_tx_elec_idle         = 1'b0;
    o_tx_compliance        = {DATA_BYTES{1'b0}};
    o_timeout_os_rst       = 1'b1;
    o_timeout_clk_rst      = 1'b1;
    o_rx_flag_rst          = 1'b1;
    o_tx_flag_rst          = 1'b1;
    o_tx_poll_flag_rst     = 1'b1;
    o_rx_rec_cfg_flag_rst  = 1'b1;
    o_rx_rec_idle_flag_rst = 1'b1;
    o_send_os_trigger      = 1'b0;
    o_send_idle_trigger    = 1'b0;
    o_send_data_trigger    = 1'b0;
    o_lane_detected_rst    = 1'b1;
    o_link_detected_rst    = 1'b1;
    unique case (s_state)
      DETECT_QUIET: begin
        o_tx_detect_rx    = 1'b0;
        o_tx_elec_idle    = 1'b1;
        o_timeout_clk_rst = 1'b0;  // Start counting 12ms
      end
      PRE_DETECT_ACTIVE: begin
        o_tx_elec_idle = 1'b1;
      end
      PRE_DETECT_QUIET: begin
        o_tx_elec_idle = 1'b1;
      end
      DETECT_ACTIVE: begin
        o_tx_detect_rx    = 1'b1;
        o_tx_elec_idle    = 1'b1;
        o_timeout_clk_rst = 1'b0;  // Start counting 12ms
      end
      PRE_POLLING_ACTIVE: begin
        o_tx_elec_idle    = 1'b1;
        o_timeout_clk_rst = 1'b0;  // Start counting 2ms: a PHY that does not answer (our limit)
      end
      POLLING_ACTIVE: begin
        o_send_os_trigger  = 1'b1;
        o_rx_flag_rst      = 1'b0;
        o_tx_poll_flag_rst = 1'b0;
        o_timeout_clk_rst  = 1'b0;  // Start counting 24ms
      end
      PRE_POLLING_CONFIG: begin
        o_send_os_trigger = 1'b1;
      end
      POLLING_CONFIG: begin
        o_send_os_trigger = 1'b1;
        o_rx_flag_rst     = 1'b0;
        o_tx_flag_rst     = 1'b0;
        o_timeout_clk_rst = 1'b0;  // Start counting 48ms
      end
      CONFIG_LINKWIDTH_START_LINKNUM: begin
        o_send_os_trigger   = 1'b1;
        o_link_detected_rst = 1'b0;
        o_timeout_clk_rst   = 1'b0;  // Start counting 24ms
      end
      CONFIG_LINKWIDTH_START: begin
        o_send_os_trigger = 1'b1;
        o_rx_flag_rst     = 1'b0;
        o_timeout_clk_rst = 1'b0;  // Start counting 24ms
      end
      CONFIG_LINKWIDTH_ACCEPT_LANENUM: begin
        o_send_os_trigger   = 1'b1;
        o_lane_detected_rst = 1'b0;
        o_timeout_clk_rst   = 1'b0;  // Start counting 2ms
      end
      CONFIG_LINKWIDTH_ACCEPT: begin
        o_send_os_trigger = 1'b1;
        o_rx_flag_rst     = 1'b0;
        o_timeout_clk_rst = 1'b0;  // Start counting 2ms
        o_timeout_os_rst  = 1'b0;  // Start counting 2 consecutive TS1 with PAD Link and Lane
      end
      CONFIG_LANENUM_WAIT: begin
        o_send_os_trigger = 1'b1;
        o_rx_flag_rst     = 1'b0;
        o_timeout_clk_rst = 1'b0;  // Start counting 2ms
        o_timeout_os_rst  = 1'b0;  // Start counting 2 consecutive TS1 with PAD Link and Lane
      end
      CONFIG_LANENUM_ACCEPT: begin
        o_send_os_trigger = 1'b1;
        o_rx_flag_rst     = 1'b0;
        o_timeout_os_rst  = 1'b0;  // 2 consecutive TS1 with PAD Link and Lane
      end
      CONFIG_COMPLETE: begin
        o_send_os_trigger = 1'b1;
        o_rx_flag_rst     = 1'b0;
        o_tx_flag_rst     = 1'b0;
        o_timeout_clk_rst = 1'b0;  // Start counting 2ms
      end
      CONFIG_IDLE: begin
        o_send_idle_trigger = 1'b1;
        o_rx_flag_rst       = 1'b0;
        o_tx_flag_rst       = 1'b0;
        o_timeout_clk_rst   = 1'b0;  // Start counting 2ms
      end
      L0: begin
        // Normal Operation
        o_send_data_trigger = 1'b1;
        o_rx_flag_rst       = 1'b0;
      end
      RECOVERY_RCVRLOCK: begin
        o_send_os_trigger = 1'b1;
        o_rx_flag_rst     = 1'b0;
        o_timeout_clk_rst = 1'b0;  // Start counting 24ms
      end
      RECOVERY_RCVRCFG: begin
        o_send_os_trigger     = 1'b1;
        o_rx_flag_rst         = 1'b0;
        o_tx_flag_rst         = 1'b0;
        o_rx_rec_cfg_flag_rst = 1'b0;
        o_timeout_clk_rst     = 1'b0;  // Start counting 48ms
      end
      RECOVERY_IDLE: begin
        o_send_idle_trigger    = 1'b1;
        o_rx_flag_rst          = 1'b0;
        o_tx_flag_rst          = 1'b0;
        o_rx_rec_idle_flag_rst = 1'b0;
        o_timeout_clk_rst      = 1'b0;  // Start counting 2ms
      end
      // The one-PCLK steps between two states that send ordered sets: the
      // next one starts here, so they go back to back, with no empty word
      // between them (4.2.7.1, #7)
      PRE_CONFIG_LINKWIDTH_START, PRE_CONFIG_LINKWIDTH_START_CNT, PRE_CONFIG_LINKWIDTH_ACCEPT,
      PRE_CONFIG_LINKWIDTH_ACCEPT_CNT, PRE_CONFIG_LANENUM_WAIT, PRE_CONFIG_LANENUM_ACCEPT,
      PRE_CONFIG_COMPLETE, PRE_RECOVERY_RCVRLOCK, PRE_RECOVERY_RCVRCFG: begin
        o_send_os_trigger = 1'b1;
      end
      default: ;
    endcase
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
