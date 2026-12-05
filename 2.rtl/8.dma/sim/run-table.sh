#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   dma_table + dma_splitter block bench (Verilator): driver-like phases of
#   Prog and Loop mode against a model of LitePCIe's descriptor table.
#
#   usage: bash run-table.sh [--dump] [--seed N] [--phases N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/dma_table"

VERILATOR=${VERILATOR:-verilator}

DUMP=""
SEED=1
PHASES=60
while [ $# -gt 0 ]; do
  case "$1" in
    --dump)    DUMP="-DDUMP --trace-fst" ;;
    --seed)    shift; SEED="$1" ;;
    --phases)  shift; PHASES="$1" ;;
    -h|--help) echo "usage: $0 [--dump] [--seed N] [--phases N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

mkdir -p "${BUILD}"
cd "${BUILD}"

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
    --top-module tb_dma_table -Mdir obj -o tb_dma_table \
    "${RTL}/8.dma/dma_table.sv" \
    "${RTL}/8.dma/dma_splitter.sv" \
    "${HERE}/tb_dma_table.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

./obj/tb_dma_table +verilator+seed+"${SEED}" +seed="${SEED}" +phases="${PHASES}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 2, 2026
# -----------------------------------------------------------------------------
