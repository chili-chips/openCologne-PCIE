#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause
#
# tb_rx_watch: mac_rx_watch on its own, a receiver gone deaf in L0 (Verilator).
#
# usage:  bash run-rx-watch.sh
set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/rx-watch"

VERILATOR=${VERILATOR:-verilator}

mkdir -p "${BUILD}"
cd "${BUILD}"

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps \
    --top-module tb_rx_watch -Mdir obj -o tb_rx_watch \
    "${RTL}/top_pkg.sv" \
    "${RTL}/2.pipe/pipe_pkg.sv" \
    "${RTL}/3.mac/mac_rx_watch.sv" \
    "${HERE}/tb_rx_watch.sv" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

./obj/tb_rx_watch
