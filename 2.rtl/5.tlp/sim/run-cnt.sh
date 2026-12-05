#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_link_counters: the link counters (2.rtl/link_counters.sv) against a model
#   (Verilator).
#
#   usage:  bash run-cnt.sh [--seed N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/cnt"

VERILATOR=${VERILATOR:-verilator}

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

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_link_counters -Mdir obj -o tb_link_counters \
    "${RTL}/top_pkg.sv" \
    "${RTL}/2.pipe/pipe_pkg.sv" \
    "${RTL}/3.mac/mac_pkg.sv" \
    "${RTL}/4.dll/dll_pkg.sv" \
    "${RTL}/5.tlp/trn_pkg.sv" \
    "${RTL}/5.tlp/tl_pkg.sv" \
    "${RTL}/link_counters.sv" \
    "${HERE}/tb_link_counters.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_link_counters +verilator+seed+"${SEED}" "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 3, 2026
# -----------------------------------------------------------------------------
