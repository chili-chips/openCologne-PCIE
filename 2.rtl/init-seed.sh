# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Sourced by the Verilator run scripts in */sim/. INIT_SEED: registers with
#   no initial value start at random values, so a missing reset shows; those
#   with an asynchronous reset too, until the first clock edge in reset (a
#   reset that starts low never falls), so a bench samples outputs only out
#   of reset; the seed is printed (default: a random one). INIT_SEED=<n> repeats
#   a run, INIT_SEED=off starts them at 0. It seeds nothing else: the
#   stimulus comes from the bench's own seed (--seed, +seed=) through
#   sim/rnd_pkg.sv, so a failure one INIT_SEED finds and another does not is
#   the start values'.
#==========================================================================

INIT_SEED=${INIT_SEED:-$((RANDOM + 1))}
echo "INIT_SEED=${INIT_SEED}"
INIT_ARGS=()
[ "${INIT_SEED}" = off ] || INIT_ARGS=(+verilator+rand+reset+2 "+verilator+seed+${INIT_SEED}")

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 5, 2026
# -----------------------------------------------------------------------------
