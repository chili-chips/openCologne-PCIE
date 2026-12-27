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

# the sources: tb_retry.filelist, rendered (4.build/hw_build/filelist.sh)
bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_retry.filelist" > sources.f
${VERILATOR} --binary --timing --assert -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
    --top-module tb_retry -Mdir obj -o tb_retry \
    -f sources.f > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_retry +seed="${SEED}" +tlps="${TLPS}" "${INIT_ARGS[@]}" | tee run.log
grep -q "TEST PASSED" run.log || exit 1

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 3, 2026
# -----------------------------------------------------------------------------
