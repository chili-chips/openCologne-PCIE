#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Throughput, the numbers behind the chart (2.rtl/8.dma/README.md,
#   Performance): our RTL against the RC model, Gen1 x1, one run per
#   Max_Payload_Size, about a minute (the first build: 5). The DMA needs
#   top_pkg PLUS_DMA = 1: the runs are in a copy of this checkout, in
#   ~/.cache, with it set.
#   Each run prints three kinds of rates, in MB/s of data:
#     - Linux CPU, per BAR (BAR0 Firmware PIO, BAR2 Burst PIO): the RC's
#       posted burst of 4-byte writes; 4-, 8- and 64-byte (write-combined)
#       writes, and reads one at a time (===> CPU)
#     - Hardware: the RC's Stream(), writes of Max_Payload_Size back to back,
#       512-byte reads, 8 outstanding, per BAR
#     - DMA: LitePCIe's dma_test in its Loop mode, 8 KB buffers, Reader and
#       Writer at once (A7RC_LP_BYTES), every word checked
#   Not measured here: eduBOS5 (openPCIE's own figures).
#   Logs in obj/perf/ (obj/perf-hw/ with PLUS_EDUBOS5=0); exits 1 if a run fails.
#
#   Usage: bash run-perf.sh [PLUS_EDUBOS5=0] [make variables, e.g. SIM=icarus]
#            PLUS_EDUBOS5=0: the endpoint without the CPU, in the copy too
#==========================================================================

set -u
cd "$(dirname "$0")"
HERE=$(pwd)
TOP=("PLUS_DMA=1'b1")
LOG=$HERE/obj/perf
args=()
for a in "$@"; do
    case $a in PLUS_EDUBOS5=0) TOP+=("PLUS_EDUBOS5=1'b0"); LOG=$HERE/obj/perf-hw;; *) args+=("$a");; esac
done
set -- "${args[@]}"
mkdir -p "$LOG"
COPY=$(bash top-copy.sh perf "${TOP[@]}") || exit 1

fails=0
for mps in 128 256; do
    t0=$SECONDS
    A7RC_LP_BYTES=8192 make -C "$COPY/5.sim" run EP=rtl LITEPCIE=1 MPS=$mps SEED=1 INIT_SEED=off \
        USRSIMFLAGS=-GRUN_SIM_US=20000 "$@" > "$LOG/mps$mps.log" 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' "$LOG/mps$mps.log")
    case "$r" in
        *"RESULT: PASS"*) ;;
        *) fails=$((fails + 1)) ;;
    esac
    printf 'MPS %d, %4d s: %s\n' $mps $((SECONDS - t0)) "${r:-no result, see $LOG/mps$mps.log}"
    grep -a 'posted burst from the RC\|===> CPU: BAR\|===> Stream: BAR\|LitePCIe: Loop mode, .* MB/s' "$LOG/mps$mps.log" |
        sed 's/^.*===> /  /'
done
echo "perf: $fails failed"
[ $fails = 0 ]
