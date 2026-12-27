#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_clk_rst_gen: the EP's resets (2.rtl/clk_rst_gen.sv), PERST# and phy_rdy
#   each on its own (Verilator).
#
#   usage:  bash run-rst.sh
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/rst"

VERILATOR=${VERILATOR:-verilator}
YOSYS_CONFIG=${YOSYS_CONFIG:-yosys-config}
# Cologne Chip's models of the GateMate cells, in Yosys: CC_BUFG
CELLS_SIM="$("${YOSYS_CONFIG}" --datdir)/gatemate/cells_sim.v"

mkdir -p "${BUILD}"
cd "${BUILD}"

# the sources: tb_clk_rst_gen.filelist, rendered (4.build/hw_build/filelist.sh)
bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_clk_rst_gen.filelist" > sources.f
${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_clk_rst_gen -Mdir obj -o tb_clk_rst_gen \
    "${CELLS_SIM}" -f sources.f > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_clk_rst_gen "${INIT_ARGS[@]}" | tee run.log
grep -q "TEST PASSED" run.log || exit 1

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 23, 2026
# -----------------------------------------------------------------------------
