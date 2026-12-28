#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   DMA engines end to end (Verilator): descriptor tables, Reader, loopback,
#   Writer, dma_tags and dma_tx against a host model at TLP level, as
#   LitePCIe's dma_test runs them; RX buffers checked against TX buffers.
#
#   usage: bash run-loop.sh [--dump] [--addr64] [--seed N] [--phases N]
#     --addr64  64-bit DMA addresses: top_pkg with PLUS_DMA_ADDR64 = 1
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/dma_loop"

VERILATOR=${VERILATOR:-verilator}
YOSYS_CONFIG=${YOSYS_CONFIG:-yosys-config}
# Cologne Chip's models of the GateMate cells, in Yosys: CC_FIFO_40K (dma_fifo)
CELLS_SIM="$("${YOSYS_CONFIG}" --datdir)/gatemate/cells_sim.v"

DUMP=""
ADDR64=0
SEED=1
PHASES=12
while [ $# -gt 0 ]; do
  case "$1" in
    --dump)    DUMP="-DDUMP --trace-fst" ;;
    --addr64)  ADDR64=1 ;;
    --seed)    shift; SEED="$1" ;;
    --phases)  shift; PHASES="$1" ;;
    -h|--help) echo "usage: $0 [--dump] [--addr64] [--seed N] [--phases N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

[ $ADDR64 = 1 ] && BUILD="${BUILD}64"
mkdir -p "${BUILD}"
cd "${BUILD}"

# the sources: tb_dma_loop.filelist, rendered (4.build/hw_build/filelist.sh);
# --addr64: a copy of top_pkg with PLUS_DMA_ADDR64 = 1 in its place
bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_dma_loop.filelist" > sources.f
[ $ADDR64 = 1 ] && . "${HERE}/addr64.sh"
${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
    --top-module tb_dma_loop -Mdir obj -o tb_dma_loop \
    -f sources.f "${CELLS_SIM}" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_dma_loop +seed="${SEED}" +phases="${PHASES}" "${INIT_ARGS[@]}" | tee run.log
grep -q "TEST PASSED" run.log || exit 1

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 2, 2026
# -----------------------------------------------------------------------------
