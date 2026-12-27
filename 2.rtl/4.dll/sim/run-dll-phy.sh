#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   DLL over a real PHY (tb_dll_phy.sv), Icarus Verilog: an Endpoint and a Root
#   Complex, each DLL + MAC/LTSSM + PIPE + opensource SerDes BFM (pcie_stack.sv),
#   connected by a bit-level serial link in both directions.
#
#   usage:  bash run-dll-phy.sh [--dump] [--scramble] [--inject=stp|end]
#
#   --inject: a TLP with its STP or END corrupted at the RC's receiver, in place
#   of steps 4 to 7: no Nak comes, the EP's REPLAY_TIMER replays it (#3).
#
#   Build products and the waveform go to $SERDES_BUILD_DIR/dll (default
#   ~/.cache/opencologne-pcie).
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${HERE}/../../.." && pwd)"
PHY_DIR="${REPO_ROOT}/2.rtl/1.phy"
MODEL_DIR="${PHY_DIR}/2.openSERDES_BFM/1.gatemate/1.model"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/dll"

IVL=${IVL:-iverilog}
# Icarus 14 or later: the PIPE, MAC and DLL take SystemVerilog interface ports
case "$("${IVL}" -V 2>&1 | head -1)" in
  *"version 1"[4-9]*|*"version "[2-9][0-9]*) ;;
  *) echo "$(basename "$0"): Icarus 14 or later needed (interface ports), e.g. the OSS CAD Suite's; set IVL" >&2; exit 2 ;;
esac
VVP=${VVP:-vvp}

DUMP=""
DEFS=""
PLUS=""
for arg in "$@"; do
  case "$arg" in
    --dump)     DUMP="-DDUMP" ;;
    --scramble) DEFS="${DEFS} -DSCRAMBLE" ;;
    --inject=*) PLUS="+inject=${arg#--inject=}" ;;
    -h|--help)  echo "usage: $0 [--dump] [--scramble] [--inject=stp|end]"; exit 0 ;;
    *) echo "unknown option: $arg"; exit 1 ;;
  esac
done

mkdir -p "${BUILD}/sim"

# the sources: tb_dll_phy.filelist, rendered (4.build/hw_build/filelist.sh)
bash "${REPO_ROOT}/4.build/hw_build/filelist.sh" "${HERE}/tb_dll_phy.filelist" > "${BUILD}/sources.f"
${IVL} -g2012 -c <(echo +timescale+1ns/10ps) -gspecify -Ttyp ${DUMP} ${DEFS} \
       -I "${MODEL_DIR}" \
       -o "${BUILD}/dll_phy.vvp" \
       -c "${BUILD}/sources.f"

cd "${BUILD}"
${VVP} -N dll_phy.vvp ${DUMP:+-fst} ${PLUS} | tee run.log
if [ -n "${DUMP}" ]; then
  echo "waveform: ${BUILD}/sim/dll_phy.fst"
fi
grep -q "TEST PASSED" run.log || exit 1

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 13, 2026
# -----------------------------------------------------------------------------
