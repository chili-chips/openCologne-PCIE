// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   rnd_pkg: the block benches' random stimulus, one generator of their own
//   (xorshift64*), seeded by +seed=N (default 1). Verilator's +verilator+seed
//   seeds only the start values of registers without a reset (INIT_SEED,
//   init-seed.sh), so the two vary apart: a failure that one INIT_SEED finds
//   and another does not is the start values', not the stimulus'.
//==========================================================================

package rnd_pkg;

  longint unsigned rnd_s = 64'd0;  // the generator's state; 0 until the first call

  // A random 32-bit value, as $urandom
  function automatic int unsigned urnd();
    if (rnd_s == 64'd0) begin
      int unsigned seed = 1;
      void'($value$plusargs("seed=%d", seed));
      rnd_s = 64'h9E37_79B9_7F4A_7C15 ^ {32'd0, seed};  // never 0
    end
    rnd_s = rnd_s ^ (rnd_s >> 12);
    rnd_s = rnd_s ^ (rnd_s << 25);
    rnd_s = rnd_s ^ (rnd_s >> 27);
    return 32'((rnd_s * 64'h2545_F491_4F6C_DD1D) >> 32);
  endfunction

  // 0 to hi, as $urandom_range(hi)
  function automatic int unsigned urnd_range(input int unsigned hi);
    return (hi == '1) ? urnd() : urnd() % (hi + 1);
  endfunction

endpackage : rnd_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 6, 2026
// -----------------------------------------------------------------------------
