// SPDX-FileCopyrightText: 2025-2026 Cologne Chip AG
//
// SPDX-License-Identifier: BSD-3-Clause

// Refined in the NLnet-funded openCologne-PCIE project,
// executed by Chili.CHIPS and Intergalaktik doo

//----------------------------------------------------------------------------------------
// Description: This module handles the Rx MAC IDLE detection and counting
// - Counts the number of consecutive IDLE symbols received
// - Generates IDLE detected and count maxed signals
//========================================================================================

module ccfpga_rx_MAC_IDLE
  import pipe_pkg::*;
  import mac_pkg::*;
(
    input  logic      i_clk,               // Clock
    input  logic      i_rx_idle_flag_rst,  // IDLE count reset flag
    input  pipe_sym_t i_rx_sym,            // the received word, aligned and descrambled

    output logic      o_idle_detected,     // IDLE detected signal
    output logic      o_rx_idle_flag       // IDLE count maxed signal
);

  // Idle data: D0.0 data symbols, descrambled 00h with no K (PCIe 2.1,
  // 4.2.6.3.6, 4.2.6.4.5). Eight in a row, across PCLK words (a word may
  // start anywhere in the symbol stream), set the flag, held until the Idle
  // state ends (i_rx_idle_flag_rst). A word is eight symbols (DATA_BYTES),
  // symbol 0 first: eight in a row are the whole word, or the last t of the
  // word before and the first 8 - t of this one; AND/OR only, no adders
  localparam pipe_flags_t ALL = '1;

  // the word's data and K flags as plain vectors to index (Icarus: iverilog#1895)
  pipe_data_t  rx_data;
  pipe_flags_t rx_k;
  pipe_flags_t idle_sym;  // per symbol: Idle data
  pipe_flags_t idle_prev;  // ... in the word before
  logic        eight;  // eight in a row end in this word

  assign rx_data = i_rx_sym.data;
  assign rx_k    = i_rx_sym.kcode;

  always_comb begin
    for (int b = 0; b < DATA_BYTES; b++) begin
      idle_sym[b] = (rx_data[8*b+:8] == 8'h00) & ~rx_k[b];
    end
    eight = &idle_sym;
    for (int t = 1; t < DATA_BYTES; t++) begin
      eight = eight | ((&(idle_prev | ~(ALL << (DATA_BYTES - t)))) & (&(idle_sym | ~(ALL >> t))));
    end
  end

  always_ff @(posedge i_clk or posedge i_rx_idle_flag_rst) begin
    if (i_rx_idle_flag_rst) begin
      idle_prev       <= '0;
      o_idle_detected <= 1'b0;
      o_rx_idle_flag  <= 1'b0;
    end
    else begin
      idle_prev <= idle_sym;
      if (eight) begin
        o_idle_detected <= 1'b1;
        o_rx_idle_flag  <= 1'b1;
      end
    end
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
