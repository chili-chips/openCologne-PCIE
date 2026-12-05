#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_tlp_rx: the TL's receive side, tlp_rx, its queues and tlp_rx_dispatch, with random
#   TLPs against a model of the spec (Verilator).
#
#   usage:  bash run-tlp-rx.sh [+seed=N] [+tlps=N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/tlp-rx"

VERILATOR=${VERILATOR:-verilator}

mkdir -p "${BUILD}"
cd "${BUILD}"

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_tlp_rx -Mdir obj -o tb_tlp_rx \
    "${RTL}/top_pkg.sv" "${RTL}/2.pipe/pipe_pkg.sv" "${RTL}/4.dll/dll_pkg.sv" \
    "${RTL}/5.tlp/trn_pkg.sv" "${RTL}/5.tlp/tl_pkg.sv" \
    "${RTL}/5.tlp/tlp_queue.sv" "${RTL}/5.tlp/tlp_rx.sv" "${RTL}/5.tlp/tlp_rx_dispatch.sv" \
    "${HERE}/tb_tlp_rx.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_tlp_rx "$@" "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 4, 2026
# -----------------------------------------------------------------------------
