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
#   usage: bash run-loop.sh [--dump] [--seed N] [--phases N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"
TLP="${RTL}/5.tlp"
DMA="${RTL}/8.dma"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/dma_loop"

VERILATOR=${VERILATOR:-verilator}
YOSYS_CONFIG=${YOSYS_CONFIG:-yosys-config}
# Cologne Chip's models of the GateMate cells, in Yosys: CC_FIFO_40K (dma_fifo)
CELLS_SIM="$("${YOSYS_CONFIG}" --datdir)/gatemate/cells_sim.v"

DUMP=""
SEED=1
PHASES=12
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
    --top-module tb_dma_loop -Mdir obj -o tb_dma_loop \
    "${RTL}/top_pkg.sv" \
    "${RTL}/2.pipe/pipe_pkg.sv" \
    "${RTL}/4.dll/dll_pkg.sv" \
    "${TLP}/trn_pkg.sv" \
    "${TLP}/tl_pkg.sv" \
    "${TLP}/trn_rx_if.sv" \
    "${TLP}/trn_tx_if.sv" \
    "${CELLS_SIM}" \
    "${DMA}/dma_fifo.sv" \
    "${DMA}/dma_table.sv" \
    "${DMA}/dma_splitter.sv" \
    "${DMA}/dma_reader.sv" \
    "${DMA}/dma_writer.sv" \
    "${DMA}/dma_tags.sv" \
    "${DMA}/dma_tx.sv" \
    "${HERE}/tb_dma_loop.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_dma_loop +verilator+seed+"${SEED}" +seed="${SEED}" +phases="${PHASES}" "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 2, 2026
# -----------------------------------------------------------------------------
