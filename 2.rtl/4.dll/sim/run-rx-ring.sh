#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause
#
# tb_rx_ring: tlp_rx_buffer on its own, TLPs back to back, a bad LCRC with
# its replay (#4) and a nullified TLP (#29). Icarus 12 or later; the
# timescale, 1ns/10ps, comes from here (no `timescale in the bench).
#
# usage: bash run-rx-ring.sh
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"
BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/rx-ring"
IVL=${IVL:-iverilog}
VVP=${VVP:-vvp}
mkdir -p "${BUILD}"
# the last build goes first: a failed compile must not run it
rm -f "${BUILD}/tb_rx_ring.vvp"
"${IVL}" -g2012 -c <(echo +timescale+1ns/10ps) -o "${BUILD}/tb_rx_ring.vvp" \
  "${RTL}/top_pkg.sv" "${RTL}/2.pipe/pipe_pkg.sv" "${RTL}/4.dll/dll_pkg.sv" "${RTL}/4.dll/lcrc_pipe.sv" \
  "${RTL}/4.dll/tlp_rx_buffer.sv" "${HERE}/tb_rx_ring.sv" 2>&1 | grep -v "sorry" || true
"${VVP}" -n "${BUILD}/tb_rx_ring.vvp"
