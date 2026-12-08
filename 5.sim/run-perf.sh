#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Throughput, the numbers behind the chart and the tables (README.md, Access
#   Performance; 2.rtl/8.dma/README.md, Performance): our RTL against the RC
#   model, Gen1 x1, one run per Max_Payload_Size, about a minute (the first
#   build: 5). The runs are in a copy of this checkout, in ~/.cache, with the
#   top_pkg options given, each 1 if not given: the full build.
#   Each run prints three kinds of rates, in MB/s of data:
#     - Linux CPU, per BAR (BAR0 Firmware PIO, BAR2 Burst PIO): the RC's
#       posted burst of 4-byte writes; 4-, 8- and 64-byte (write-combined)
#       writes, and reads one at a time (===> CPU)
#     - Hardware: the RC's Stream(), writes of Max_Payload_Size back to back,
#       512-byte reads, 8 outstanding, per BAR
#     - DMA: LitePCIe's dma_test in its Loop mode, 8 KB buffers, Reader and
#       Writer at once (A7RC_LP_BYTES), every word checked
#   The DMA rate only with PLUS_DMA 1, BAR2 only with PLUS_BAR2_BURSTPIO 1.
#   Not measured here: eduBOS5 as the host (openPCIE's own figures).
#   Logs in obj/perf-<E><B><D>/, the three options (e.g. obj/perf-111/);
#   exits 1 if a run fails.
#
#   Usage: bash run-perf.sh [PLUS_EDUBOS5=0|1] [PLUS_BAR2_BURSTPIO=0|1] [PLUS_DMA=0|1]
#                           [make variables, e.g. SIM=icarus]
#==========================================================================

set -u
cd "$(dirname "$0")"
HERE=$(pwd)
declare -A OPT=([PLUS_EDUBOS5]=1 [PLUS_BAR2_BURSTPIO]=1 [PLUS_DMA]=1)
args=()
for a in "$@"; do
    case $a in
        PLUS_EDUBOS5=[01]|PLUS_BAR2_BURSTPIO=[01]|PLUS_DMA=[01]) OPT[${a%%=*}]=${a#*=};;
        PLUS_*) echo "run-perf: $a: an option is PLUS_EDUBOS5, PLUS_BAR2_BURSTPIO or PLUS_DMA, 0 or 1" >&2; exit 2;;
        *) args+=("$a");;
    esac
done
set -- "${args[@]}"
E=${OPT[PLUS_EDUBOS5]} B=${OPT[PLUS_BAR2_BURSTPIO]} D=${OPT[PLUS_DMA]}
TOP=("PLUS_EDUBOS5=1'b$E" "PLUS_BAR2_BURSTPIO=1'b$B" "PLUS_DMA=1'b$D")
LOG=$HERE/obj/perf-$E$B$D
# the DMA: LitePCIe's dma_test, with it
LP=()
[ $D = 1 ] && LP=(LITEPCIE=1)
mkdir -p "$LOG"
COPY=$(bash top-copy.sh perf "${TOP[@]}") || exit 1

fails=0
for mps in 128 256; do
    t0=$SECONDS
    A7RC_LP_BYTES=8192 make -C "$COPY/5.sim" run EP=rtl "${LP[@]}" MPS=$mps SEED=1 INIT_SEED=off \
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
