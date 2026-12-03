// SPDX-FileCopyrightText: 2025-2026 Cologne Chip AG
//
// SPDX-License-Identifier: BSD-3-Clause

// Refined in the NLnet-funded openCologne-PCIE project,
// executed by Chili.CHIPS and Intergalaktik doo

//----------------------------------------------------------------------------------------
// Description: Top module for Tx side of PHY/MAC
// - It handles the transmission of Ordered Sets, data, IDLE sequences and SKP sequences
// - It counts the number of transmitted Ordered Sets and IDLE sequences
//========================================================================================

module ccfpga_tx_MAC
  import pipe_pkg::*;
  import mac_pkg::*;
(
    input logic i_clk,   // Clock
    input logic i_reset, // Asynchronous i_reset

    input pipe_sym_t i_tx_sym_dll,  // Data and K flags from DLL

    input logic i_tx_os_flag_rst,    // Transmitter OS flag Reset
    input logic i_tx_idle_flag_rst,  // Transmitter IDLE flag Reset
    input logic i_tx_poll_flag_rst,  // Polling active flag Reset

    input logic i_os_valid,             // Ordered Set valid indication
    // non-matched Link/Lane Ordered Set detected in Recovery Config state
    input logic i_os_rec_cfg_detected,
    input logic i_idle_detected,        // IDLE detected indication
    input logic i_l0_enabled,           // L0 state enabled indication

    input logic           i_send_os_trigger,    // Trigger to send Ordered Set
    input logic           i_send_idle_trigger,  // Trigger to send IDLE
    input os_type_e       i_os_type,            // Type of OS to send
    input logic     [4:0] i_max_count,          // Max count for transmitted Ordered Set

    input logic     [7:0] i_link_num,  // Expected link number in Ordered Set
    input logic     [7:0] i_lane_num,  // Expected lane number in Ordered Set
    input ts_ctrl_t       i_ts_ctrl,   // Expected control

    output logic o_tx_os_flag,    // Max count for transmitted OS reached
    output logic o_tx_idle_flag,  // Max count for transmitted IDLE reached
    output logic o_tx_poll_flag,  // Max count for transmitted polling active reached

    output pipe_sym_t   o_tx_sym,   // Data and K flags to be transmitted
    output pipe_flags_t o_tx_com,   // ... per symbol: COM, decoded a clock early (scrambler)
    output pipe_flags_t o_tx_skp,   // ... per symbol: SKP
    output scr_sel_t    o_tx_sel,   // ... scr_sel() of COM and SKP, for the scrambler (#15)
    output logic        o_skp_due,  // a SKP waits for a word without data (#42)
    output logic        o_tx_is_ts  // ... an ordered set's word: not scrambled (#7)
);

  logic os_sent;  // Ordered Set sent indication
  logic idle_sent;  // IDLE sent indication
  logic sending_os;  // the OS word goes out now
  logic skp_go;  // an SKP word goes out next (#7)
  logic os_busy;  // the next word belongs to the ordered set going out
  logic sending_idle;  // Sending IDLE indication

  // Transmitter counter
  ccfpga_tx_count #(
      .COUNT_WIDTH (5)
  ) u_tx_count (
      .i_clk                 (i_clk),
      .i_tx_os_flag_rst      (i_tx_os_flag_rst),
      .i_tx_idle_flag_rst    (i_tx_idle_flag_rst),
      .i_tx_poll_flag_rst    (i_tx_poll_flag_rst),
      .i_os_sent             (os_sent),
      .i_os_valid            (i_os_valid),
      .i_os_rec_cfg_detected (i_os_rec_cfg_detected),
      .i_idle_sent           (idle_sent),
      .i_idle_detected       (i_idle_detected),
      .i_max_count           (i_max_count),

      .o_tx_os_flag   (o_tx_os_flag),
      .o_tx_idle_flag (o_tx_idle_flag),
      .o_tx_poll_flag (o_tx_poll_flag)
  );

  // Sending modules
  // Send OS module
  pipe_sym_t tx_sym_os;

  ccfpga_send_OS u_send_os (
      .i_clk             (i_clk),
      .i_send_os_trigger (i_send_os_trigger),
      .i_reset           (i_reset),
      .i_link_num        (i_link_num),
      .i_lane_num        (i_lane_num),
      .i_ts_ctrl         (i_ts_ctrl),
      .i_os_type         (i_os_type),
      .i_skp_go          (skp_go),

      .o_tx_sym     (tx_sym_os),
      .o_os_sent    (os_sent),
      .o_sending_os (sending_os),
      .o_os_busy    (os_busy)
  );

  logic      sending_data;  // Sending Data indication
  // a data word goes out after the next edge: a SKP must not go there (#6). One
  // word between two packets is enough for it (#42)
  logic      data_next;
  logic      sending_skp;  // Sending SKP indication

  // Send IDLE module
  pipe_sym_t tx_sym_idle;

  ccfpga_send_IDLE u_send_idle (
      .i_clk               (i_clk),
      .i_send_idle_trigger (i_send_idle_trigger),
      .i_reset             (i_reset),
      .i_skp_go            (skp_go),

      .o_tx_sym       (tx_sym_idle),
      .o_idle_sent    (idle_sent),
      .o_sending_idle (sending_idle)
  );

  // Send Data
  pipe_sym_t tx_sym_data;

  ccfpga_send_data u_send_data (
      .i_clk        (i_clk),
      .i_reset      (i_reset),
      .i_l0_enabled (i_l0_enabled),
      .i_tx_sym_dll (i_tx_sym_dll),

      .o_tx_sym       (tx_sym_data),
      .o_sending_data (sending_data),
      .o_data_next    (data_next)
  );

  // SKP Generator
  pipe_sym_t tx_sym_skp;

  ccfpga_SKP_generator #(
      .SKP_WIDTH (32)
  ) u_skp_generator (
      .i_clk       (i_clk),
      .i_reset     (i_reset),
      .i_l0        (i_l0_enabled),
      .i_data_next (data_next),
      .i_os_busy   (os_busy),

      .o_tx_sym      (tx_sym_skp),
      .o_skp_go      (skp_go),
      .o_skp_due     (o_skp_due),
      .o_sending_skp (sending_skp)
  );

  // Transmitted data multiplexer: the first source sending wins. Its COM and
  // SKP symbols are decoded here, a clock before the scrambler needs them:
  // the 8-bit compares leave the scrambler's LFSR chain (the critical path,
  // 2026-11-30)
  pipe_sym_t   tx_sym_next;
  pipe_flags_t tx_com_next;
  pipe_flags_t tx_skp_next;

  always_comb begin
    if (sending_data) begin
      tx_sym_next = tx_sym_data;
    end
    else if (sending_os) begin
      tx_sym_next = tx_sym_os;
    end
    else if (sending_idle) begin
      tx_sym_next = tx_sym_idle;
    end
    else if (sending_skp) begin
      tx_sym_next = tx_sym_skp;
    end
    else begin
      tx_sym_next = '0;
    end
  end

  // Plain vectors: Icarus takes no variable part-select of a struct member
  logic [DATA_WIDTH-1:0] tx_next_data;
  logic [DATA_BYTES-1:0] tx_next_k;
  assign                 tx_next_data = tx_sym_next.data;
  assign                 tx_next_k    = tx_sym_next.kcode;

  always_comb begin
    for (int b = 0; b < DATA_BYTES; b++) begin
      tx_com_next[b] = tx_next_k[b] & (tx_next_data[8*b+:8] == K_COM);
      tx_skp_next[b] = tx_next_k[b] & (tx_next_data[8*b+:8] == K_SKP);
    end
  end

  always_ff @(posedge i_clk or posedge i_reset) begin
    if (i_reset) begin
      o_tx_sym   <= '0;
      o_tx_com   <= '0;
      o_tx_skp   <= '0;
      o_tx_sel   <= '0;
      o_tx_is_ts <= 1'b0;
    end
    else begin
      o_tx_sym   <= tx_sym_next;
      o_tx_com   <= tx_com_next;
      o_tx_skp   <= tx_skp_next;
      o_tx_sel   <= scr_sel(tx_com_next, tx_skp_next);
      // with its word, as the mux chose it: the scrambler leaves an ordered
      // set's data symbols alone (4.2.3); sending_os is a PCLK ahead (#7)
      o_tx_is_ts <= ~sending_data & sending_os;
    end
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
