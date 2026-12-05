#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_dll_rx: the DLL's receive side with random packets, good and bad (Verilator).
#
#   usage:  bash run-dll-rx.sh [--seed N] [--packets N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"
DLL="${RTL}/4.dll"
BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/dll-rx"
VERILATOR=${VERILATOR:-verilator}

SEED=1
PACKETS=100000
while [ $# -gt 0 ]; do
  case "$1" in
    --seed)    shift; SEED="$1" ;;
    --packets) shift; PACKETS="$1" ;;
    -h|--help) echo "usage: $0 [--seed N] [--packets N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

mkdir -p "${BUILD}"
cd "${BUILD}"

${VERILATOR} --binary --timing --assert -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_dll_rx -Mdir obj -o tb_dll_rx \
    "${RTL}/top_pkg.sv" "${RTL}/2.pipe/pipe_pkg.sv" "${DLL}/dll_pkg.sv" \
    "${DLL}/rx_framer.sv" "${DLL}/dll_rx.sv" \
    "${HERE}/tb_dll_rx.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_dll_rx +verilator+seed+"${SEED}" +seed="${SEED}" +packets="${PACKETS}" "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 4, 2026
# -----------------------------------------------------------------------------
