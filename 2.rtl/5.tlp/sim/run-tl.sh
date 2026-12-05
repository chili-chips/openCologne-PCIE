#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_tl_top: tl_top with trn_bridge above it (Verilator).
#
#   usage:  bash run-tl.sh [--dump] [--seed N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"
TLP="${RTL}/5.tlp"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/tl"

VERILATOR=${VERILATOR:-verilator}

DUMP=""
SEED=1
while [ $# -gt 0 ]; do
  case "$1" in
    --dump)    DUMP="-DDUMP --trace-fst" ;;
    --seed)    shift; SEED="$1" ;;
    -h|--help) echo "usage: $0 [--dump] [--seed N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

mkdir -p "${BUILD}/sim"
cd "${BUILD}"

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
    --top-module tb_tl_top -Mdir obj -o tb_tl_top \
    "${RTL}/top_pkg.sv" \
    "${RTL}/2.pipe/pipe_pkg.sv" \
    "${RTL}/4.dll/dll_pkg.sv" \
    "${TLP}/trn_pkg.sv" \
    "${TLP}/tl_pkg.sv" \
    "${RTL}/6.trn_bridge/axis_pkg.sv" \
    "${RTL}/6.trn_bridge/axis_if.sv" \
    "${TLP}/trn_tx_if.sv" \
    "${TLP}/trn_rx_if.sv" \
    "${TLP}/cfg_if.sv" \
    "${RTL}/4.dll/dll_if.sv" \
    "${TLP}/tlp_queue.sv" \
    "${TLP}/tlp_order.sv" \
    "${TLP}/tlp_rx_handler.sv" \
    "${TLP}/tlp_rx_dispatch.sv" \
    "${TLP}/config_space.sv" \
    "${TLP}/cpl_gen.sv" \
    "${TLP}/fc_credit.sv" \
    "${TLP}/tlp_tx_arbiter.sv" \
    "${TLP}/tl_top.sv" \
    "${TLP}/trn_compat.sv" \
    "${RTL}/6.trn_bridge/trn_rx.sv" \
    "${RTL}/6.trn_bridge/trn_tx.sv" \
    "${RTL}/6.trn_bridge/trn_tx_throttle.sv" \
    "${RTL}/6.trn_bridge/trn_top.sv" \
    "${HERE}/tb_tl_top.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

./obj/tb_tl_top +seed="${SEED}"
if [ -n "${DUMP}" ]; then
  echo "waveform: ${BUILD}/sim/tb_tl_top.fst"
fi

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 21, 2026
# -----------------------------------------------------------------------------
