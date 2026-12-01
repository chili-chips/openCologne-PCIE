// SPDX-FileCopyrightText: 2025-2026 Cologne Chip AG
//
// SPDX-License-Identifier: BSD-3-Clause

// Refined in the NLnet-funded openCologne-PCIE project,
// executed by Chili.CHIPS and Intergalaktik doo

//----------------------------------------------------------------------------------------
// Description: This module handles the Rx MAC data forwarding to DLL
// - Forwards the bytes of a packet to the DLL: from its STP or SDP to its
//   END or EDB, across words, byte by byte
// - Every other byte goes as D0.0 (data 00, K flag 0): Logical Idle, and the
//   COM and SKP of an SKP Ordered Set, which belong to the Physical Layer
//   (PCIe 2.1, 4.2.7.2; #8)
// - No alignment support for now
//========================================================================================

module ccfpga_rx_MAC_data
  import pipe_pkg::*;
  import mac_pkg::*;
(
    input  logic      i_clk,         // Clock
    input  logic      i_reset,       // Asynchronous reset
    input  logic      i_l0_enabled,  // packets pass: L0, PRE_L0, Configuration.Idle, Recovery.Idle
    input  pipe_sym_t i_rx_sym,      // Rx data and K flags
    input  logic      i_rx_err,      // a Receiver Error in the word

    output pipe_sym_t o_rx_sym_dll,  // Data and K flags forwarded to DLL
    output logic      o_rx_err_dll   // ... and the Receiver Error, with them
);


  logic [DATA_BYTES - 1 : 0] char_is_start;  // STP or SDP detected in received data
  logic [DATA_BYTES - 1 : 0] char_is_end;  // END or EDB detected in received data
  logic [DATA_BYTES - 1 : 0] in_packet;  // the byte is a packet's: its start, end or between
  logic                      open_after;  // a packet still open after the word
  logic [DATA_WIDTH - 1 : 0] rx_masked;  // the word, D0.0 outside packets

  logic                      receiving_data;  // a packet open before the word

  // Byte by byte, byte 0 first: a byte belongs to a packet when one is open
  // before it, or when it is the packet's start or end symbol
  always_comb begin
    open_after = receiving_data;
    for (int b = 0; b < DATA_BYTES; b++) begin
      in_packet[b] = open_after | char_is_start[b] | char_is_end[b];
      open_after   = (open_after | char_is_start[b]) & ~char_is_end[b];
    end
  end

  // Forwarding the packet bytes to the DLL, the others as D0.0
  // No alignment support for now - the bytes keep their places in the word
  // A Receiver Error goes with a word that holds packet bytes: in a packet it
  // is the DLL's to act on (PCIe 2.1 3.5.3.1); between packets there is none
  // to drop
  always_ff @(posedge i_clk or posedge i_reset) begin
    if (i_reset) begin
      receiving_data <= 1'b0;
      o_rx_sym_dll   <= '0;
      o_rx_err_dll   <= 1'b0;
    end
    else if (i_l0_enabled == 1'b0) begin
      receiving_data <= 1'b0;
      o_rx_sym_dll   <= '0;
      o_rx_err_dll   <= 1'b0;
    end
    else begin
      receiving_data     <= open_after;
      o_rx_sym_dll.data  <= rx_masked;
      o_rx_sym_dll.kcode <= char_is_start | char_is_end;
      o_rx_err_dll       <= i_rx_err & (|in_packet);
    end
  end

  // Detection of special characters (STP, SDP, END or EDB) in all symbol positions
  generate
    genvar j;
    for (j = 0; j < DATA_BYTES; j = j + 1) begin : g_start_detect
      assign char_is_start[j] = i_rx_sym.kcode[j]
                              & (  (i_rx_sym.data[8*j+:8] == K_STP)
                                 | (i_rx_sym.data[8*j+:8] == K_SDP));
      // END, or EDB: the end of a nullified TLP (PCIe 2.1, Table 4-1). Its K
      // flag must reach the DLL, which drops such a TLP quietly (3.5.3.1, #29)
      assign char_is_end[j] = i_rx_sym.kcode[j]
                            & ((i_rx_sym.data[8*j+:8] == K_END) | (i_rx_sym.data[8*j+:8] == K_EDB));
      assign rx_masked[8*j+:8] = in_packet[j] ? i_rx_sym.data[8*j+:8] : 8'h00;
    end
  endgenerate

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
