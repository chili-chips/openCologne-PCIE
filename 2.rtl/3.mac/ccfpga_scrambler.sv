// SPDX-FileCopyrightText: 2025-2026 Cologne Chip AG
//
// SPDX-License-Identifier: BSD-3-Clause

// Refined in the NLnet-funded openCologne-PCIE project,
// executed by Chili.CHIPS and Intergalaktik doo

//----------------------------------------------------------------------------------------
// Description: Top module for the parallel scrambler
// - LFSR with polynomial x^16 + x^5 + x^4 +x^3 +1
// - Flat, not a chain of 8 bytes (the critical path, 2026-11-30; Goran
//   Mahovlic's P3): a byte advances the LFSR 8 steps when it is a data
//   symbol with the scrambler on (not COM, not SKP), and COM restarts it at
//   the seed. So the LFSR entering byte i is the word's first LFSR, or the
//   seed if a COM came before i, advanced by c bytes: c the advancing bytes
//   since that COM, or since the word began. All 9 advances are computed side
//   by side, c picks one. Advancing is linear (XOR), so each is an XOR tree
// - c and the COM before each byte come from flops: scr_sel() in mac_pkg,
//   computed a clock early beside the COM and SKP flags (#15)
//========================================================================================

module ccfpga_scrambler
  import pipe_pkg::*;
  import mac_pkg::*;
(
    input logic i_clk,
    input logic i_reset,
    input logic i_scrambler_en,
    input pipe_sym_t i_sym_in,
    input pipe_flags_t i_sym_com,  // per symbol of i_sym_in: COM
    input pipe_flags_t i_sym_skp,  // ... SKP
    input scr_sel_t i_sym_sel,  // ... scr_sel() of them, a clock early too
    input logic [DATA_BYTES - 1 : 0] i_sym_is_ts,

    output pipe_sym_t o_sym_out
);

  localparam int LFSR_WIDTH = 16;

  logic [DATA_WIDTH - 1 : 0] scrambled_data;
  logic [DATA_BYTES - 1 : 0] kcode_d;
  logic [              15:0] first_lfsr;

  logic [DATA_WIDTH - 1 : 0] scrambled_data_next;
  logic [              15:0] first_lfsr_next;
  logic [DATA_WIDTH - 1 : 0] lfsr_value;

  typedef logic [LFSR_WIDTH-1:0] lfsr_t;

  // the LFSR after one byte: 8 steps, bit 0 first
  function automatic lfsr_t step_byte(lfsr_t s);
    for (int k = 0; k < 8; k++) begin
      s = {s[LFSR_WIDTH-2:0], 1'b0} ^ (s[LFSR_WIDTH-1] ? SCRAMBLER_POLY : '0);
    end
    return s;
  endfunction

  // a byte's 8 scramble bits from the LFSR it starts with: its top bit, step by step
  function automatic logic [7:0] scramble_bits(lfsr_t s);
    logic [7:0] b;
    for (int k = 0; k < 8; k++) begin
      b[k] = s[LFSR_WIDTH-1];
      s    = {s[LFSR_WIDTH-2:0], 1'b0} ^ (s[LFSR_WIDTH-1] ? SCRAMBLER_POLY : '0);
    end
    return b;
  endfunction

  pipe_flags_t adv;  // per byte: it advances the LFSR
  lfsr_t from_first[DATA_BYTES+1];  // first_lfsr advanced 0 to DATA_BYTES bytes
  lfsr_t from_seed[DATA_BYTES+1];  // ... the seed: constants
  lfsr_t lfsr_in[DATA_BYTES+1];  // the LFSR entering byte i; [DATA_BYTES]: the next word's

  assign adv = ~i_sym_com & ~i_sym_skp & {DATA_BYTES{i_scrambler_en}};

  // Plain arrays: Icarus takes no variable index into a struct member
  scr_count_t [DATA_BYTES:0] sel_adv_n;
  logic [DATA_BYTES:0] sel_com_before;
  assign               sel_adv_n      = i_sym_sel.adv_n;
  assign               sel_com_before = i_sym_sel.com_before;

  always_comb begin
    from_first[0] = first_lfsr;
    from_seed[0]  = SCRAMBLER_SEED;
    for (int c = 1; c <= DATA_BYTES; c++) begin
      from_first[c] = step_byte(from_first[c-1]);
      from_seed[c]  = step_byte(from_seed[c-1]);
    end
    // the count and the COM come from flops (i_sym_sel): only the 9:1 pick
    // of the LFSR is left in its loop (#15)
    for (int i = 0; i <= DATA_BYTES; i++) begin
      scr_count_t n_adv;
      n_adv      = i_scrambler_en ? sel_adv_n[i] : '0;
      lfsr_in[i] = sel_com_before[i] ? from_seed[n_adv] : from_first[n_adv];
    end
    for (int i = 0; i < DATA_BYTES; i++) begin
      lfsr_value[i*8+:8] = adv[i] ? scramble_bits(lfsr_in[i]) : 8'h00;
    end
  end

  always_ff @(posedge i_clk or posedge i_reset) begin
    if (i_reset) begin
      first_lfsr     <= SCRAMBLER_SEED;
      scrambled_data <= {DATA_WIDTH{1'b0}};
    end
    else begin
      first_lfsr     <= first_lfsr_next;
      scrambled_data <= scrambled_data_next;
    end
  end

  always_ff @(posedge i_clk or posedge i_reset) begin
    if (i_reset) begin
      kcode_d <= {DATA_BYTES{1'b0}};
    end
    else begin
      kcode_d <= i_sym_in.kcode;
    end
  end

  ccfpga_scrambler_data u_scrambler_data (
      .i_data_in       (i_sym_in.data),
      .i_data_in_kcode (i_sym_in.kcode),
      .i_sym_is_ts     (i_sym_is_ts),
      .i_scrambler_en  (i_scrambler_en),
      .i_lfsr_value    (lfsr_value),
      .o_data_out      (scrambled_data_next)
  );

  assign o_sym_out.data  = scrambled_data;
  assign first_lfsr_next = lfsr_in[DATA_BYTES];
  assign o_sym_out.kcode = kcode_d;

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
