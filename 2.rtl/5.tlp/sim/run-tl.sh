#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_tl_top: tl_top with trn_bridge above it (Verilator).
#
#   usage:  bash run-tl.sh [--dump] [--seed N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/tl"

VERILATOR=${VERILATOR:-verilator}

DUMP=""
SEED=1
while [ $# -gt 0 ]; do
  case "$1" in
    --dump)    DUMP="-DDUMP --trace-fst" ;;
    --seed)    shift; SEED="$1" ;;
    -h|--help) echo "usage: $0 [--dump] [--seed N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

mkdir -p "${BUILD}/sim"
cd "${BUILD}"

# the sources: tb_tl_top.filelist, rendered (4.build/hw_build/filelist.sh)
bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_tl_top.filelist" > sources.f
${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
    --top-module tb_tl_top -Mdir obj -o tb_tl_top \
    -f sources.f > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_tl_top +seed="${SEED}" "${INIT_ARGS[@]}" | tee run.log
if [ -n "${DUMP}" ]; then
  echo "waveform: ${BUILD}/sim/tb_tl_top.fst"
fi
grep -q "TEST PASSED" run.log || exit 1

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 21, 2026
# -----------------------------------------------------------------------------
