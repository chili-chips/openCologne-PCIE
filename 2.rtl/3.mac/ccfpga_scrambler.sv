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
//========================================================================================

module ccfpga_scrambler
  import pipe_pkg::*;
  import mac_pkg::*;
(
    input  logic                             i_clk,
    input  logic                             i_reset,
    input  logic                             i_scrambler_en,
    input  pipe_sym_t                        i_sym_in,
    input  pipe_flags_t                      i_sym_com,       // per symbol of i_sym_in: COM
    input  pipe_flags_t                      i_sym_skp,       // ... SKP
    input  logic        [DATA_BYTES - 1 : 0] i_sym_is_ts,

    output pipe_sym_t                        o_sym_out
);

  localparam int LFSR_WIDTH = 16;

  logic [DATA_WIDTH - 1 : 0] scrambled_data;
  logic [DATA_BYTES - 1 : 0] kcode_d;
  logic [              15:0] first_lfsr;

  logic [DATA_WIDTH - 1 : 0] scrambled_data_next;
  logic [              15:0] first_lfsr_next;
  logic [DATA_WIDTH - 1 : 0] lfsr_value;

  typedef logic [LFSR_WIDTH-1:0] lfsr_t;
  typedef logic [3:0] count_t;  // 0 to DATA_BYTES advancing bytes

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

  // the advancing bytes in [0, n) whose LFSR steps count for byte n: after
  // the last COM before n
  function automatic pipe_flags_t since_com(pipe_flags_t adv, pipe_flags_t com, int n);
    pipe_flags_t live;
    for (int k = 0; k < DATA_BYTES; k++) begin
      live[k] = (k < n);
      for (int j = k + 1; j < n; j++) begin
        live[k] = live[k] & ~com[j];
      end
    end
    return adv & live;
  endfunction

  // set bits of a byte lane mask, as an adder tree
  function automatic count_t ones(pipe_flags_t f);
    count_t c01, c23, c45, c67;
    c01 = count_t'(f[0]) + count_t'(f[1]);
    c23 = count_t'(f[2]) + count_t'(f[3]);
    c45 = count_t'(f[4]) + count_t'(f[5]);
    c67 = count_t'(f[6]) + count_t'(f[7]);
    return (c01 + c23) + (c45 + c67);
  endfunction

  pipe_flags_t adv;  // per byte: it advances the LFSR
  lfsr_t from_first[DATA_BYTES+1];  // first_lfsr advanced 0 to DATA_BYTES bytes
  lfsr_t from_seed[DATA_BYTES+1];  // ... the seed: constants
  lfsr_t lfsr_in[DATA_BYTES+1];  // the LFSR entering byte i; [DATA_BYTES]: the next word's

  assign adv = ~i_sym_com & ~i_sym_skp & {DATA_BYTES{i_scrambler_en}};

  always_comb begin
    from_first[0] = first_lfsr;
    from_seed[0]  = SCRAMBLER_SEED;
    for (int c = 1; c <= DATA_BYTES; c++) begin
      from_first[c] = step_byte(from_first[c-1]);
      from_seed[c]  = step_byte(from_seed[c-1]);
    end
    for (int i = 0; i <= DATA_BYTES; i++) begin
      count_t n_adv;
      logic   com_before;  // a COM in bytes [0, i)
      n_adv      = ones(since_com(adv, i_sym_com, i));
      com_before = |(i_sym_com & pipe_flags_t'((1 << i) - 1));
      lfsr_in[i] = com_before ? from_seed[n_adv] : from_first[n_adv];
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
