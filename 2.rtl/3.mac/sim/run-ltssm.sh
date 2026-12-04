#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause
#
# tb_ltssm: the LTSSM on its own: where Recovery.RcvrLock goes, and the waits for
# PhyStatus (Verilator).
#
# usage:  bash run-ltssm.sh
set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/ltssm"

VERILATOR=${VERILATOR:-verilator}

mkdir -p "${BUILD}"
cd "${BUILD}"

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_ltssm -Mdir obj -o tb_ltssm \
    "${RTL}/top_pkg.sv" \
    "${RTL}/2.pipe/pipe_pkg.sv" \
    "${RTL}/3.mac/mac_pkg.sv" \
    "${RTL}/3.mac/ccfpga_LTSSM_fsm.sv" \
    "${HERE}/tb_ltssm.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

./obj/tb_ltssm
