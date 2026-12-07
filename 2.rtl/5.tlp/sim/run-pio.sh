#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_pio_bar2: pio_bar2 (BAR2 Burst PIO) between a TL model and trn_bridge,
#   random BAR2 MemWr/MemRd against a reference memory (Verilator).
#
#   usage:  bash run-pio.sh [--dump] [--seed N] [--ops N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/pio"

VERILATOR=${VERILATOR:-verilator}

DUMP=""
SEED=1
OPS=3000
while [ $# -gt 0 ]; do
  case "$1" in
    --dump)    DUMP="-DDUMP --trace-fst" ;;
    --seed)    shift; SEED="$1" ;;
    --ops)     shift; OPS="$1" ;;
    -h|--help) echo "usage: $0 [--dump] [--seed N] [--ops N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

mkdir -p "${BUILD}"
cd "${BUILD}"

# the sources: tb_pio_bar2.filelist, rendered (4.build/hw_build/filelist.sh)
bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_pio_bar2.filelist" > sources.f
${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
    --top-module tb_pio_bar2 -Mdir obj -o tb_pio_bar2 \
    -f sources.f > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_pio_bar2 +seed="${SEED}" +ops="${OPS}" "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 21, 2026
# -----------------------------------------------------------------------------
