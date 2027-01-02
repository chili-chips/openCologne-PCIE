#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   tb_cpl_gen: cpl_gen (2.rtl/5.tlp/cpl_gen.sv), the MSI behind the posted
#   TLPs queued before its requests, a joining source too (Verilator).
#
#   usage:  bash run-cg.sh [--seed N]
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/cg"

VERILATOR=${VERILATOR:-verilator}

SEED=1
while [ $# -gt 0 ]; do
  case "$1" in
    --seed)    shift; SEED="$1" ;;
    -h|--help) echo "usage: $0 [--seed N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

mkdir -p "${BUILD}"
cd "${BUILD}"

# the sources: tb_cpl_gen.filelist, rendered (4.build/hw_build/filelist.sh)
bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_cpl_gen.filelist" > sources.f
${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_cpl_gen -Mdir obj -o tb_cpl_gen \
    -f sources.f > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${HERE}/../../init-seed.sh"
./obj/tb_cpl_gen +seed="${SEED}" "${INIT_ARGS[@]}" | tee run.log
grep -q "TEST PASSED" run.log || exit 1

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Jan 1, 2027
# -----------------------------------------------------------------------------
