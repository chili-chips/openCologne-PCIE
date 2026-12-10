#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_soc on Verilator: the SOC alone, eduBOS5 with its RVFI outputs
#   (RISCV_FORMAL), running 4.build/sw_build/firmware.hex. Writes tb_soc.fst
#   here, for tb_soc.RISCV-ISA.wavecrux; a test (tx, rx, cpl) writes its own
#   into its build folder.
#
#   usage:  bash run-soc.sh       the EP firmware, 4.build/sw_build/firmware.hex
#           bash run-soc.sh tx    the Tx test: 3.sw/tests/soc_tx (3-DW and 4-DW
#                                 requests), built here; tb_soc checks every
#                                 s_axis_tx beat
#           bash run-soc.sh rx    the Rx test: 3.sw/tests/soc_rx, a burst of TLPs
#                                 through the RX ring, sent back in Tx batches
#           bash run-soc.sh cpl   the EP firmware (3.sw/EP), built here: MemRds
#                                 split into CplDs at the RCB, and a UR
#
#   SOC_BUILD (default ~/.cache/opencologne-pcie/soc-<hash of the checkout>) is
#   the build directory.
#==========================================================================

set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
R=$(cd "$HERE/../.." && pwd)
# one per checkout: two checkouts never share (and break) a build
B=${SOC_BUILD:-$HOME/.cache/opencologne-pcie/soc-$(printf '%s' "$R" | md5sum | cut -c1-8)}
mkdir -p "$B"
# the sources: tb_soc.filelist, rendered (4.build/hw_build/filelist.sh)
bash "$R/../4.build/hw_build/filelist.sh" "$HERE/tb_soc.filelist" > "$B/sources.f"
verilator --cc --exe --build --prefix Vtb --timing --trace-fst -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
  --assert -DRISCV_FORMAL --top-module tb_soc --Mdir "$B/obj" -o Vtb_soc \
  -f "$B/sources.f" "$HERE/vmain.cpp" > "$B/build.log" 2>&1 || { tail -20 "$B/build.log"; exit 1; }
ARGS=()
RUN=$HERE  # the tracked tb_soc.fst: the default run only; a test's goes to its build folder
if [ "${1:-}" = tx ] || [ "${1:-}" = rx ] || [ "${1:-}" = cpl ]; then
  T=soc_$1
  S=tests/$T
  if [ "$1" = cpl ]; then S=EP; fi
  mkdir -p "$B/$T"
  make -s -C "$R/../4.build/sw_build" SW_DIR=../../3.sw/$S OUT="$B/$T" > "$B/$T.log" 2>&1 ||
    { tail -20 "$B/$T.log"; exit 1; }
  RUN=$B/$T
  ARGS=(+$1_check)
else
  cp "$R/../4.build/sw_build/firmware.hex" "$HERE/"
fi
cd "$RUN"
. "$HERE/../../init-seed.sh"
"$B/obj/Vtb_soc" "${ARGS[@]}" "${INIT_ARGS[@]}" 2>&1 | tee "$RUN/run.log" || true
if [ "$RUN" = "$HERE" ]; then rm -f "$HERE/firmware.hex"; fi
echo "waveform: $RUN/tb_soc.fst"
# a test (tx, rx, cpl) fails the script unless tb_soc printed TEST PASSED
if [ ${#ARGS[@]} -gt 0 ] && ! grep -aq "TEST PASSED" "$RUN/run.log"; then exit 1; fi

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 18, 2026
# -----------------------------------------------------------------------------
