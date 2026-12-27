#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   dma_tx block bench (Verilator): the DMA's MRds and MemWrs and the TLPs
#   from below (trn_bridge's way) on one Tx side; every TLP checked whole.
#
#   usage: bash run-tx.sh [--dump] [--addr64] [--seed N] [--ops N]
#     --addr64  64-bit DMA addresses: top_pkg with PLUS_DMA_ADDR64 = 1
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/dma_tx"

VERILATOR=${VERILATOR:-verilator}

DUMP=""
ADDR64=0
SEED=1
OPS=3000
while [ $# -gt 0 ]; do
  case "$1" in
    --dump)    DUMP="-DDUMP --trace-fst" ;;
    --addr64)  ADDR64=1 ;;
    --seed)    shift; SEED="$1" ;;
    --ops)     shift; OPS="$1" ;;
    -h|--help) echo "usage: $0 [--dump] [--addr64] [--seed N] [--ops N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

[ $ADDR64 = 1 ] && BUILD="${BUILD}64"
mkdir -p "${BUILD}"
cd "${BUILD}"

# the sources: tb_dma_tx.filelist, rendered (4.build/hw_build/filelist.sh);
# --addr64: a copy of top_pkg with PLUS_DMA_ADDR64 = 1 in its place
bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_dma_tx.filelist" > sources.f
[ $ADDR64 = 1 ] && . "${HERE}/addr64.sh"
${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
    --top-module tb_dma_tx -Mdir obj -o tb_dma_tx \
    -f sources.f > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_dma_tx +seed="${SEED}" +ops="${OPS}" "${INIT_ARGS[@]}" | tee run.log
grep -q "TEST PASSED" run.log || exit 1

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 21, 2026
# -----------------------------------------------------------------------------
