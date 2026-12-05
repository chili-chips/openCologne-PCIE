#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   dma_rx_split + dma_tags block bench (Verilator): random reads against a
#   host model that splits its CplDs at its RCB and interleaves tags, with the
#   host's own requests in between; every beat checked, on both ways out.
#
#   usage: bash run-tags.sh [--dump] [--seed N] [--reqs N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"
TLP="${RTL}/5.tlp"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/dma_tags"

VERILATOR=${VERILATOR:-verilator}

DUMP=""
SEED=1
REQS=2000
while [ $# -gt 0 ]; do
  case "$1" in
    --dump)    DUMP="-DDUMP --trace-fst" ;;
    --seed)    shift; SEED="$1" ;;
    --reqs)    shift; REQS="$1" ;;
    -h|--help) echo "usage: $0 [--dump] [--seed N] [--reqs N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

mkdir -p "${BUILD}"
cd "${BUILD}"

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
    --top-module tb_dma_tags -Mdir obj -o tb_dma_tags \
    "${RTL}/top_pkg.sv" \
    "${RTL}/2.pipe/pipe_pkg.sv" \
    "${RTL}/4.dll/dll_pkg.sv" \
    "${TLP}/trn_pkg.sv" \
    "${TLP}/tl_pkg.sv" \
    "${TLP}/trn_rx_if.sv" \
    "${RTL}/8.dma/dma_rx_split.sv" \
    "${RTL}/8.dma/dma_tags.sv" \
    "${HERE}/tb_dma_tags.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_dma_tags +verilator+seed+"${SEED}" +seed="${SEED}" +reqs="${REQS}" "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 2, 2026
# -----------------------------------------------------------------------------
