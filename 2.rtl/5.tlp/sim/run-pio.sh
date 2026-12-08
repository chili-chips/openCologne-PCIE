#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_hw_pio: hw_pio (PIO in hardware) between a TL model and trn_bridge,
#   random MemWr/MemRd against a reference memory (Verilator), in three
#   kinds (window, RAM, soc_if):
#     ram   64 KB, 64 KB RAM aliased over it (BAR2, PLUS_BAR2_BURSTPIO)
#     mix   64 KB, 4 KB RAM, soc_if for the rest (BAR0 of the 3-BAR configuration)
#     soc   4 KB, no RAM, all of it on soc_if (BAR1 of the 3-BAR configuration)
#
#   usage:  bash run-pio.sh [--dump] [--seed N] [--ops N] [ram|mix|soc ...]
#           (default: all three)
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/pio"

VERILATOR=${VERILATOR:-verilator}

DUMP=""
SEED=1
OPS=3000
KINDS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --dump)      DUMP="-DDUMP --trace-fst" ;;
    --seed)      shift; SEED="$1" ;;
    --ops)       shift; OPS="$1" ;;
    ram|mix|soc) KINDS+=("$1") ;;
    -h|--help)   echo "usage: $0 [--dump] [--seed N] [--ops N] [ram|mix|soc ...]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done
[ ${#KINDS[@]} -gt 0 ] || KINDS=(ram mix soc)

. "${HERE}/../../init-seed.sh"

for k in "${KINDS[@]}"; do
  case $k in
    ram) G="-GBAR_BITS=16 -GRAM_KB=64 -GSOC_IF=0" ;;
    mix) G="-GBAR_BITS=16 -GRAM_KB=4 -GSOC_IF=1" ;;
    soc) G="-GBAR_BITS=12 -GRAM_KB=0 -GSOC_IF=1" ;;
  esac
  mkdir -p "${BUILD}/$k"
  cd "${BUILD}/$k"
  # the sources: tb_hw_pio.filelist, rendered (4.build/hw_build/filelist.sh)
  bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_hw_pio.filelist" > sources.f
  # shellcheck disable=SC2086  # G is several options
  ${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
      --top-module tb_hw_pio ${G} -Mdir obj -o tb_hw_pio \
      -f sources.f > verilator.log 2>&1 || { cat verilator.log; exit 1; }
  echo "--- $k"
  ./obj/tb_hw_pio +seed="${SEED}" +ops="${OPS}" "${INIT_ARGS[@]}" | tee run.log
  grep -q "TEST PASSED" run.log || exit 1
done

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 21, 2026
# -----------------------------------------------------------------------------
