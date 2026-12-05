#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_mac: mac_rx and mac_tx against a model of the spec, random symbols and
#   orders (Verilator).
#
#   usage:  bash run-mac.sh [+seed=N] [+words=N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/mac"

VERILATOR=${VERILATOR:-verilator}

mkdir -p "${BUILD}"
cd "${BUILD}"

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_mac -Mdir obj -o tb_mac \
    "${RTL}/top_pkg.sv" \
    "${RTL}/2.pipe/pipe_pkg.sv" \
    "${RTL}/3.mac/mac_pkg.sv" \
    "${RTL}/3.mac/mac_rx.sv" \
    "${RTL}/3.mac/mac_tx.sv" \
    "${HERE}/tb_mac.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_mac "$@" "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 4, 2026
# -----------------------------------------------------------------------------
