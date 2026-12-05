#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   The DLL's transmit side with several TLPs in flight (Verilator): the retry
#   buffer's ring, Acks, Naks, REPLAY_TIMER, retraining and link drops, against a
#   link partner that loses and corrupts TLPs, Acks and Naks at random.
#
#   usage: bash run-retry.sh [--dump] [--seed N] [--tlps N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"
DLL="${RTL}/4.dll"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/dll_retry"

VERILATOR=${VERILATOR:-verilator}

DUMP=""
SEED=1
TLPS=4000
while [ $# -gt 0 ]; do
  case "$1" in
    --dump)    DUMP="-DDUMP --trace-fst" ;;
    --seed)    shift; SEED="$1" ;;
    --tlps)    shift; TLPS="$1" ;;
    -h|--help) echo "usage: $0 [--dump] [--seed N] [--tlps N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

mkdir -p "${BUILD}"
cd "${BUILD}"

# shellcheck disable=SC2046  # a list of files
${VERILATOR} --binary --timing --assert -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
    --top-module tb_retry -Mdir obj -o tb_retry \
    "${RTL}/top_pkg.sv" "${RTL}/2.pipe/pipe_pkg.sv" "${RTL}/3.mac/mac_pkg.sv" "${DLL}/dll_pkg.sv" "${RTL}/2.pipe/pipe_if.sv" "${RTL}/3.mac/mac_if.sv" "${DLL}/dll_if.sv" \
    $(ls "${DLL}"/*.sv | grep -vE '_pkg|_if') \
    "${HERE}/tb_retry.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_retry +verilator+seed+"${SEED}" +seed="${SEED}" +tlps="${TLPS}" "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 3, 2026
# -----------------------------------------------------------------------------
