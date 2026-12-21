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
#   With the DMA, one more run at 256: 512-byte buffers, 128 a table, every
#   word checked (lp512.log); no rate, a check of many small buffers.
#   The DMA rate only with PLUS_DMA 1, BAR2 only with PLUS_BAR2_BURSTPIO 1.
#   PLUS_DMA_ADDR64=1 (default 0): the DMA with 64-bit addresses, its buffers
#   above 4 GB (A7RC_LP_BASE, default 0x1001000000: RAM from 0x10_0000_0000,
#   as on a Raspberry Pi CM5), so every DMA request has a 4-DW header.
#   RC_HOST=<profile>: the host behind the RC (openPCIE_BFM
#   3.sw/a7rc/README.md, Host profiles). max_perf (default): no host limit,
#   our own rates, the headline numbers. cm5_rpi: a Raspberry Pi CM5, its
#   CPU and memory as on our board; linux_pc: an x86 desktop (estimated).
#   HOST_CPL_NS=, HOST_CPL_BYTES= (make variables) change its memory.
#   MSI_EVERY=N: the driver's interrupt rate, an IRQ every N buffers each
#   way, with any profile (openPCIE_BFM 3.sw/a7rc/README.md). Default 32, as
#   LitePCIe's driver; 64 under max_perf. The table holds 2 N buffers at
#   least.
#   Not measured here: eduBOS5 as the host (openPCIE's own figures).
#   Logs in obj/perf-<E><B><D>[-a64][-<profile>][-msi<N>]/, the options (e.g.
#   obj/perf-111/; obj/perf-111-a64/ with PLUS_DMA_ADDR64=1; no suffix for
#   max_perf, nor without MSI_EVERY); exits 1 if a run fails.
#
#   Usage: bash run-perf.sh [PLUS_EDUBOS5=0|1] [PLUS_BAR2_BURSTPIO=0|1] [PLUS_DMA=0|1]
#                           [PLUS_DMA_ADDR64=0|1] [RC_HOST=<profile>] [MSI_EVERY=N]
#                           [make variables, e.g. SIM=icarus]
#==========================================================================

set -u
cd "$(dirname "$0")"
HERE=$(pwd)
declare -A OPT=([PLUS_EDUBOS5]=1 [PLUS_BAR2_BURSTPIO]=1 [PLUS_DMA]=1 [PLUS_DMA_ADDR64]=0)
RC_HOST=max_perf
MSI_EVERY=
args=()
for a in "$@"; do
    case $a in
        RC_HOST=*) RC_HOST=${a#*=};;
        MSI_EVERY=*) MSI_EVERY=${a#*=}; args+=("$a");;
        PLUS_EDUBOS5=[01]|PLUS_BAR2_BURSTPIO=[01]|PLUS_DMA=[01]|PLUS_DMA_ADDR64=[01]) OPT[${a%%=*}]=${a#*=};;
        PLUS_*) echo "run-perf: $a: an option is PLUS_EDUBOS5, PLUS_BAR2_BURSTPIO, PLUS_DMA or PLUS_DMA_ADDR64, 0 or 1" >&2; exit 2;;
        *) args+=("$a");;
    esac
done
set -- "${args[@]}"
E=${OPT[PLUS_EDUBOS5]} B=${OPT[PLUS_BAR2_BURSTPIO]} D=${OPT[PLUS_DMA]} A=${OPT[PLUS_DMA_ADDR64]}
TOP=("PLUS_EDUBOS5=1'b$E" "PLUS_BAR2_BURSTPIO=1'b$B" "PLUS_DMA=1'b$D")
LOG=$HERE/obj/perf-$E$B$D
# the DMA: LitePCIe's dma_test, with it; 64-bit addresses: its buffers above 4 GB
LP=()
[ $D = 1 ] && LP=(LITEPCIE=1)
LP_BASE=0x01000000
if [ $A = 1 ]; then
    TOP+=("PLUS_DMA_ADDR64=1'b1")
    LOG=$LOG-a64
    LP_BASE=${A7RC_LP_BASE:-0x1001000000}
fi
[ "$RC_HOST" = max_perf ] || LOG=$LOG-$RC_HOST
[ -z "$MSI_EVERY" ] || LOG=$LOG-msi$MSI_EVERY
export A7RC_HOST=$RC_HOST
mkdir -p "$LOG"
COPY=$(bash top-copy.sh perf "${TOP[@]}") || exit 1
# The tester runs whole after the measurements (they come first, so the limit
# does not change them): about 30 ms of link time with the CPU, LitePCIe's
# Writer stopped mid-transfer alone 6 to 12 ms; LitePCIe's tables of 2 IRQs
# (MSI_EVERY 64: 128 buffers of 8 KB) up to 40 ms more; the BFM's txn-pend stage
# ends near 71 ms at MPS 256
RUN_US=120000

fails=0
failed=()  # each failed run and its failed checks, for the summary
checks() {  # log: the checks that failed, unique
    grep -a -o '^\*\*\*\* CHECK [^ ]*' "$1" | sed 's/^.* //' | sort -u | paste -sd, -
}
for mps in 128 256; do
    t0=$SECONDS
    A7RC_LP_BYTES=8192 A7RC_LP_BASE=$LP_BASE make -C "$COPY/5.sim" run EP=rtl "${LP[@]}" MPS=$mps SEED=1 \
        INIT_SEED=off USRSIMFLAGS=-GRUN_SIM_US=$RUN_US "$@" > "$LOG/mps$mps.log" 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' "$LOG/mps$mps.log")
    case "$r" in
        *"RESULT: PASS"*) ;;
        *) fails=$((fails + 1)); failed+=("MPS $mps: $(checks "$LOG/mps$mps.log")") ;;
    esac
    printf 'MPS %d, %4d s: %s\n' $mps $((SECONDS - t0)) "${r:-no result, see $LOG/mps$mps.log}"
    grep -a 'posted burst from the RC\|RC model: host \|===> CPU: BAR\|===> Stream: BAR\|LitePCIe: Loop mode, .* MB/s\|LitePCIe: buffers at' "$LOG/mps$mps.log" |
        sed 's/^.*===> /  /'
done
# the DMA with 512-byte buffers (the RC model's default): a check, no rate
if [ $D = 1 ]; then
    t0=$SECONDS
    A7RC_LP_BYTES=512 A7RC_LP_BASE=$LP_BASE make -C "$COPY/5.sim" run EP=rtl "${LP[@]}" MPS=256 SEED=1 INIT_SEED=off \
        USRSIMFLAGS=-GRUN_SIM_US=$RUN_US "$@" > "$LOG/lp512.log" 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' "$LOG/lp512.log")
    case "$r" in
        *"RESULT: PASS"*) ;;
        *) fails=$((fails + 1)); failed+=("lp512: $(checks "$LOG/lp512.log")") ;;
    esac
    printf 'MPS 256, 512-byte DMA buffers, %4d s: %s\n' $((SECONDS - t0)) "${r:-no result, see $LOG/lp512.log}"
fi
echo "perf: $fails failed${failed:+ ($(IFS=";"; echo "${failed[*]}"))}"
[ $fails = 0 ]
