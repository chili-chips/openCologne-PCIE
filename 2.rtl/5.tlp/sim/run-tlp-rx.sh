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

# the sources: tb_tlp_rx.filelist, rendered (4.build/hw_build/filelist.sh)
bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_tlp_rx.filelist" > sources.f
${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_tlp_rx -Mdir obj -o tb_tlp_rx \
    -f sources.f > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_tlp_rx "$@" "${INIT_ARGS[@]}" | tee run.log
grep -q "TEST PASSED" run.log || exit 1

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 4, 2026
# -----------------------------------------------------------------------------
