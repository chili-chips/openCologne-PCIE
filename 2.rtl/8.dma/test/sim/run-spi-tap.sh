#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   dma_spi_tap block bench (Verilator)
#   usage: bash run-spi-tap.sh [--seed N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/dma_spi_tap"

VERILATOR=${VERILATOR:-verilator}
YOSYS_CONFIG=${YOSYS_CONFIG:-yosys-config}
CELLS_SIM="$("${YOSYS_CONFIG}" --datdir)/gatemate/cells_sim.v"

SEED=1
while [ $# -gt 0 ]; do
  case "$1" in
    --seed)    shift; SEED="$1" ;;
    -h|--help) echo "usage: $0 [--seed N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

mkdir -p "${BUILD}"
cd "${BUILD}"

bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_dma_spi_tap.filelist" > sources.f
${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_dma_spi_tap -Mdir obj -o tb_dma_spi_tap \
    -f sources.f "${CELLS_SIM}" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${RTL}/init-seed.sh"
./obj/tb_dma_spi_tap "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 25, 2026
# -----------------------------------------------------------------------------
