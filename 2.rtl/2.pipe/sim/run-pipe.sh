#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_pipe: pipe_top on its own, with a SerDes that answers late, wrong or not at
#   all (Verilator).
#
#   usage:  bash run-pipe.sh
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/pipe"

VERILATOR=${VERILATOR:-verilator}

mkdir -p "${BUILD}"
cd "${BUILD}"

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_pipe -Mdir obj -o tb_pipe \
    "${RTL}/2.pipe/pipe_pkg.sv" \
    "${RTL}/2.pipe/pipe_if.sv" \
    "${RTL}/2.pipe/pipe_top.sv" \
    "${HERE}/tb_pipe.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_pipe "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 4, 2026
# -----------------------------------------------------------------------------
