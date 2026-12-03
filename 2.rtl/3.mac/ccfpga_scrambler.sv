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
//   since that COM, or since the word began
// - Advancing is linear: each bit of the LFSR any number of steps on, and so
//   each scramble bit (its top bit), is an XOR of first_lfsr bits, which ones
//   a constant. All 72 scramble bits from first_lfsr on are computed side by
//   side, then c picks a byte's 8: one XOR tree and one pick, no XOR behind it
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

  // the LFSR n steps on
  function automatic lfsr_t steps(lfsr_t s0, int n);
    lfsr_t s;
    s = s0;
    for (int k = 0; k < n; k++) begin
      s = {s[LFSR_WIDTH-2:0], 1'b0} ^ (s[LFSR_WIDTH-1] ? SCRAMBLER_POLY : '0);
    end
    return s;
  endfunction

  // which first_lfsr bits make bit b of the LFSR n steps on
  function automatic lfsr_t mask(int n, logic [3:0] b);
    lfsr_t m;
    for (int j = 0; j < LFSR_WIDTH; j++) begin
      lfsr_t r;
      r    = steps(lfsr_t'(1) << j, n);
      m[j] = r[b];
    end
    return m;
  endfunction

  localparam int KEY_W = DATA_WIDTH + 8;  // the scramble bits of DATA_BYTES + 1 bytes
  typedef logic [KEY_W-1:0] key_t;

  key_t key_first;  // scramble bit k: the top bit of first_lfsr k steps on
  key_t key_seed;  // ... of the seed: constants
  pipe_flags_t adv;  // per byte: it advances the LFSR
  lfsr_t from_first[DATA_BYTES+1];  // first_lfsr advanced 0 to DATA_BYTES bytes
  lfsr_t from_seed[DATA_BYTES+1];  // ... the seed: constants
  lfsr_t lfsr_out;  // the next word's first LFSR

  assign adv = ~i_sym_com & ~i_sym_skp & {DATA_BYTES{i_scrambler_en}};

  // Plain arrays: Icarus takes no variable index into a struct member
  scr_count_t [DATA_BYTES:0] sel_adv_n;
  logic [DATA_BYTES:0] sel_com_before;
  assign               sel_adv_n      = i_sym_sel.adv_n;
  assign               sel_com_before = i_sym_sel.com_before;

  for (genvar k = 0; k < KEY_W; k++) begin : g_key
    localparam lfsr_t M = mask(k, 4'(LFSR_WIDTH - 1));
    localparam lfsr_t S = steps(SCRAMBLER_SEED, k);
    assign key_first[k] = ^(first_lfsr & M);
    assign key_seed[k]  = S[LFSR_WIDTH-1];
  end

  for (genvar c = 0; c <= DATA_BYTES; c++) begin : g_adv
    assign from_seed[c] = steps(SCRAMBLER_SEED, 8 * c);
    for (genvar b = 0; b < LFSR_WIDTH; b++) begin : g_bit
      localparam lfsr_t M = mask(8 * c, 4'(b));
      assign from_first[c][b] = ^(first_lfsr & M);
    end
  end

  // the count and the COM come from flops (i_sym_sel): only the 9:1 picks are
  // left in the LFSR's loop and in the data's path (#15)
  always_comb begin
    scr_count_t n_adv;
    lfsr_value = '0;
    for (int i = 0; i < DATA_BYTES; i++) begin
      n_adv = i_scrambler_en ? sel_adv_n[i] : '0;
      if (adv[i]) begin
        lfsr_value[i*8+:8] = sel_com_before[i] ? key_seed[{n_adv, 3'b000}+:8]
                                               : key_first[{n_adv, 3'b000}+:8];
      end
    end
    n_adv    = i_scrambler_en ? sel_adv_n[DATA_BYTES] : '0;
    lfsr_out = sel_com_before[DATA_BYTES] ? from_seed[n_adv] : from_first[n_adv];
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
  assign first_lfsr_next = lfsr_out;
  assign o_sym_out.kcode = kcode_d;

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
