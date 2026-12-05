#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_tlp_tx: the TL's transmit side, tlp_tx, with random TLPs and credits
#   against a model of the spec (Verilator).
#
#   usage:  bash run-tlp-tx.sh [+seed=N] [+tlps=N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/tlp-tx"

VERILATOR=${VERILATOR:-verilator}

mkdir -p "${BUILD}"
cd "${BUILD}"

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_tlp_tx -Mdir obj -o tb_tlp_tx \
    "${RTL}/top_pkg.sv" "${RTL}/2.pipe/pipe_pkg.sv" "${RTL}/4.dll/dll_pkg.sv" \
    "${RTL}/5.tlp/trn_pkg.sv" "${RTL}/5.tlp/tl_pkg.sv" "${RTL}/5.tlp/tlp_tx.sv" \
    "${HERE}/tb_tlp_tx.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_tlp_tx "$@" "${INIT_ARGS[@]}"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 5, 2026
# -----------------------------------------------------------------------------