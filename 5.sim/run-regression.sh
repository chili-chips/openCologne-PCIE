#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Regression, before a push (README.md, Sanity and regression): about 8
#   minutes, the Icarus run's own time (12 with JOBS=1). 100 random seeds (with
#   PHY_REGRESS=1 also 20 with the EP model behind our PHY: on occasion, e.g. a
#   PHY change), Verilator against Icarus on the serial
#   line, our EP against the tester and with the real PHY, also on a
#   spread-spectrum REFCLK (rtl-ssc; rtl-ssc-ci1, the model's PLL_CI
#   sensitivity), our EP behind the
#   real Artix-7 PCIE_2_1 hard macro (openPCIE beside this checkout, XSIM),
#   and the block benches
#   of the PHY, DLL, TL, BAR2 PIO and SOC, and cocotbext-pcie's Root Complex
#   on our TL (the BFM's cocotb bench). The EP DMA
#   stage runs on the EP model at the PIPE (DMA=1 in the seeds); our EP's DMA
#   in run-perf.sh, at Max_Payload_Size 128 and 256, with and without the CPU,
#   and with 64-bit DMA addresses, its buffers above 4 GB (perf-a64); its
#   Completion Timeout, the Reader's reads never answered (rtl-cto); config
#   reads while it runs both ways (rtl-cfg-dma), an MSI per buffer meanwhile
#   (rtl-msi-every1; its planted bug: rtl-msipass-bug), and while it streams C2H
#   writes alone, without pause (rtl-cfg-c2h, also behind a slow host, and
#   the host's pace swept: rtl-rate-sweep); its buffers' order seen from the
#   host (rtl-order-pc, rtl-order-pc-lb); its
#   DMA test, frames each way, every pixel checked (rtl-dma-frame); the
#   host writing into the firmware's BAR0 while it reads (rtl-bar-dma). The DMA
#   benches also run with 64-bit addresses (dma-*64).
#   Our EP's runs go twice: as top_pkg has it (the default build: no CPU, no
#   BAR2, no DMA), and with the CPU and BAR2 (cpu-*, a copy: top-copy.sh);
#   the tester also on three hw_pio with soc_if (3bar-tester, a copy), and
#   the EP's error injection in a copy with PLUS_ERR_INJ (inj-*, dll-phy-inj).
#   Our EP on Icarus runs in run-sanity.sh, at the PIPE; on the serial line it
#   takes about 13 minutes (make EP=rtl IFACE=serial SIM=icarus run): not here.
#   A run that fails on open issues is reported as "known" with them; update
#   KNOWN as they close. Prints one line per run, logs in obj/regression/;
#   exits 1 if a run fails that should pass, or a known one passes.
#   The runs go side by side, JOBS at a time (default: half the cores, at most
#   one per RUN_MB of free memory), each in its own directory, with its share of
#   the cores; runs that share a build run one after the other. The lines come in
#   the order below. One regression at a time per checkout.
#
#   Usage: bash run-regression.sh [JOBS=N] [make variables, e.g. SIM=icarus]
#==========================================================================

set -u
cd "$(dirname "$0")"
HERE=$PWD
LOG=$HERE/obj/regression
mkdir -p $LOG
exec 9> $LOG/.lock  # one regression at a time in this checkout
flock -n 9 || { echo "regression: already running here"; exit 2; }
fails=0

# the runs that fail today, and why
#   rtl-tester, rtl-serial-tester pass since #13 (2026-11-29); fixed before:
#   #4 (back to back), #3 (REPLAY_TIMER, Receiver Error), #29 (EDB), #9
#   mutants passes since 2026-12-03 (openPCIE_BFM issue 87, dl-ack-lat, not hit)
declare -A KNOWN=(
    [fault-nocpl]="by design"                  # SIM_FAULT=nocpl: the request is never completed
    [rtl-txrace-bug]="by design"             # TX_RACE=1: pci_eerie's race planted, the cfg race must catch it
    [rtl-dmarace-bug]="by design"            # ... and the config reads during DMA must catch it too
    [rtl-msipass-bug]="by design"            # MSI_PASS=1: an MSI ahead of its data, the LitePCIe stage must catch it
    [perf]="#67"                             # the CPU build: BAR0 writes held over 10 us at MPS 128
    [rtl-bar-dma-128]="#67"                  # ... and with the DMA running
)
# ... and what the log of each must show: another failure is not the known one
declare -A KNOWN_SIG=(
    [fault-nocpl]="never completed"
    [rtl-txrace-bug]="cfg race: the endpoint went silent"
    [rtl-dmarace-bug]="the endpoint answers no more"
    [rtl-msipass-bug]="RX buffer(s) in memory, "
    [perf]="perf: 1 failed (MPS 128: FC.RETURN-10US)"
    [rtl-bar-dma-128]="CHECK FC.RETURN-10US"
)
# ... and design assertions a known issue explains, tagged with another
# issue's SVA (an ERE on the message); none now
declare -A KNOWN_SVA=()
# ... and the SVAs of open issues, which may fire in a passing run (an ERE);
# none now: SVA #6 in Recovery went with #7 (2026-11-30)
OPEN_SVA='SVA #none:'

# ... and the checks a known run must no longer show: a fixed bug coming back;
# the run then fails even though it is known. Entries separated by ";;", each
# an ERE on the log, or "A ==> B": B within 2 lines after A (a check that
# counts only right after its fault)
declare -A FIXED=(
)

fixed_back() {  # name: the first line of a fixed bug in its log, if any
    local e a b
    while read -r e; do
        [ -z "$e" ] && continue
        if [[ $e == *" ==> "* ]]; then
            a=${e%% ==> *}; b=${e##* ==> }
            awk -v a="$a" -v b="$b" '$0 ~ a {n = 3} n > 0 && $0 ~ b {print; exit} n > 0 {n--}' $LOG/$1.log
        else
            grep -a -m1 -E "$e" $LOG/$1.log
        fi
    done < <(echo "${FIXED[$1]}" | sed 's/;;/\n/g') | head -1
}

other_assert() {  # name: the first design assertion that is not an SVA of its
    local re      # known issues (the bench's own ends are KNOWN_SIG's business)
    re=$(echo "${KNOWN[$1]}" | sed 's/#\([0-9]*\)/SVA #\1:/g; s/ /|/g')
    [ -n "${KNOWN_SVA[$1]:-}" ] && re="$re|${KNOWN_SVA[$1]}"
    grep -a 'Assertion failed in tb\.g_ep' $LOG/$1.log | grep -a -v -E "\*\*\*\* ($re)" | head -1 | sed -E 's/^\[[0-9]+\] //' | cut -c1-100
}

report() {  # name, seconds, pass (0/1), what, result
    local n=$1 t=$2 ok=$3 what=$4 r=$5 st
    if [ -n "${KNOWN[$n]:-}" ]; then
        if [ $ok = 1 ]; then st="PASS, known ${KNOWN[$n]}: update KNOWN"; fails=$((fails + 1))
        elif ! grep -a -q -F "${KNOWN_SIG[$n]}" $LOG/$n.log; then
            st="FAIL, not as known ${KNOWN[$n]}: no \"${KNOWN_SIG[$n]}\""; fails=$((fails + 1))
        elif other=$(other_assert $n) && [ -n "$other" ]; then
            st="FAIL, not as known ${KNOWN[$n]}: $other"; fails=$((fails + 1))
        elif [ -n "${FIXED[$n]:-}" ] && back=$(fixed_back $n) && [ -n "$back" ]; then
            st="FAIL, a fixed bug is back: ${back:0:90}"; fails=$((fails + 1))
        else st="known: ${KNOWN[$n]}"; fi
    elif [ $ok = 1 ] && [ -f $LOG/$n.log ] &&
         sva=$(grep -a 'Assertion failed in tb\.g_ep_rtl' $LOG/$n.log | grep -a -v -E "\*\*\*\* ($OPEN_SVA)" | head -1) &&
         [ -n "$sva" ]; then
        st="FAIL: ${sva:0:90}"; fails=$((fails + 1))
    elif [ $ok = 1 ]; then st="PASS"
    else st="FAIL"; fails=$((fails + 1)); fi
    printf '%-14s %4d s  %-44s %s  (%s)\n' "$n" "$t" "$what" "$st" "$r"
}

# ---- the jobs: each prints its report() call, run later in list order -----
result() {  # report()'s arguments
    printf 'report'; printf ' %q' "$@"; echo
}

do_run() {  # name, make variables: make run in obj/regression/<name>/
    local n=$1 t0=$SECONDS r ok=0
    shift
    rm -rf $LOG/$n
    make run DMA=0 RUN_DIR=$LOG/$n "$@" > $LOG/$n.log 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' $LOG/$n.log)
    case "$r" in *"RESULT: PASS"*) ok=1;; esac
    result $n $((SECONDS - t0)) $ok "make $*" "${r:-no result}"
}

do_slip() {  # name, make variables: make run as do_run; passes when the SSC check sees the SerDes PLL slip
    local n=$1 t0=$SECONDS r ok=0
    shift
    rm -rf $LOG/$n
    make run DMA=0 RUN_DIR=$LOG/$n "$@" > $LOG/$n.log 2>&1
    r=$(grep -a -m1 -o 'SSC CHECK: FAIL.*' $LOG/$n.log)
    [ -n "$r" ] && ok=1
    result $n $((SECONDS - t0)) $ok "make $* (must slip)" "${r:-no PLL slip}"
}

do_cpu() {  # name, make variables: make run as do_run, in the copy with the CPU and BAR2 (CPU_DIR)
    local n=$1 t0=$SECONDS r ok=0
    shift
    rm -rf $LOG/$n
    make -C "$CPU_DIR/5.sim" run DMA=0 RUN_DIR=$LOG/$n "$@" > $LOG/$n.log 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' $LOG/$n.log)
    case "$r" in *"RESULT: PASS"*) ok=1;; esac
    result $n $((SECONDS - t0)) $ok "make $* (CPU, BAR2)" "${r:-no result}"
}

do_cto() {  # name, make variables: make run as do_run, in the copy with the DMA, no CPU (CTO_DIR)
    local n=$1 t0=$SECONDS r ok=0
    shift
    rm -rf $LOG/$n
    make -C "$CTO_DIR/5.sim" run DMA=0 RUN_DIR=$LOG/$n "$@" > $LOG/$n.log 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' $LOG/$n.log)
    case "$r" in *"RESULT: PASS"*) ok=1;; esac
    result $n $((SECONDS - t0)) $ok "make $* (DMA)" "${r:-no result}"
}

do_c2h() {  # name, make variables: make run as do_run, in the copy with the DMA test's generator (C2H_DIR)
    local n=$1 t0=$SECONDS r ok=0
    shift
    rm -rf $LOG/$n
    make -C "$C2H_DIR/5.sim" run DMA=0 RUN_DIR=$LOG/$n "$@" > $LOG/$n.log 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' $LOG/$n.log)
    case "$r" in *"RESULT: PASS"*) ok=1;; esac
    result $n $((SECONDS - t0)) $ok "make $* (DMA, PLUS_DMA_TEST)" "${r:-no result}"
}

do_bardma() {  # name, make variables: make run as do_run, in the copy with the CPU and the DMA (BARDMA_DIR); the H2C MB/s
    local n=$1 t0=$SECONDS r ok=0 h
    shift
    rm -rf $LOG/$n
    make -C "$BARDMA_DIR/5.sim" run DMA=0 RUN_DIR=$LOG/$n "$@" > $LOG/$n.log 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' $LOG/$n.log)
    case "$r" in *"RESULT: PASS"*) ok=1;; esac
    h=$(grep -a -o 'bar dma: [^:]*: H2C [0-9.]*' $LOG/$n.log | sed 's/.* H2C //' | paste -sd/ -)
    result $n $((SECONDS - t0)) $ok "make $* (CPU, DMA)" "${r:-no result}; H2C ${h:-?} MB/s: alone/passing/D2a"
}

do_sweep() {  # name, make variables: openPCIE_BFM's rate sweep of rtl-cfg-c2h in C2H_DIR, the bound checked
    local n=$1 t0=$SECONDS ok=0
    shift
    rm -rf $LOG/$n
    bash vip/openPCIE_BFM/4.build/rate-sweep.sh --bound --out $LOG/$n -- \
        make -C "$C2H_DIR/5.sim" run DMA=0 RUN_DIR=$LOG/$n/run-%R "$@" > $LOG/$n.log 2>&1 && ok=1
    result $n $((SECONDS - t0)) $ok "rate-sweep.sh --bound $* (DMA, PLUS_DMA_TEST)" "$(tail -1 $LOG/$n.log)"
}

do_3bar() {  # name, make variables: make run as do_run, in the 3-BAR copy (BAR3_DIR)
    local n=$1 t0=$SECONDS r ok=0
    shift
    rm -rf $LOG/$n
    make -C "$BAR3_DIR/5.sim" run DMA=0 RUN_DIR=$LOG/$n "$@" > $LOG/$n.log 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' $LOG/$n.log)
    case "$r" in *"RESULT: PASS"*) ok=1;; esac
    result $n $((SECONDS - t0)) $ok "make $* (3 BARs, soc_if)" "${r:-no result}"
}

do_inj() {  # name, make variables: make run as do_run, in the copy with error injection (INJ_DIR)
    local n=$1 t0=$SECONDS r ok=0
    shift
    rm -rf $LOG/$n
    make -C "$INJ_DIR/5.sim" run DMA=0 RUN_DIR=$LOG/$n "$@" > $LOG/$n.log 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' $LOG/$n.log)
    case "$r" in *"RESULT: PASS"*) ok=1;; esac
    result $n $((SECONDS - t0)) $ok "make $* (PLUS_ERR_INJ)" "${r:-no result}"
}

do_regress() {  # name, 1: also the rules no seed checked, make variables: seeds in obj/<name>/
    local n=$1 rules=$2 t0=$SECONDS r ok=0
    shift 2
    make regress REGRESS_DIR=$HERE/obj/$n "$@" > $LOG/$n.log 2>&1
    r=$(grep -a 'seeds failed' $LOG/$n.log | tail -1)
    case "$r" in "0 of "*) ok=1;; esac
    [ $rules = 1 ] && r="$r; $(grep -a 'rules checked in no seed' $LOG/$n.log | tail -1)"
    result $n $((SECONDS - t0)) $ok "make regress $*" "$r"
}

# the benches' builds, of this checkout's own (they empty them), in ~/.cache:
# not on a network share, where a Verilator that links with mold fails
BENCH=$HOME/.cache/opencologne-pcie/bench-$(echo "$HERE" | sha1sum | cut -c1-8)
do_bench() {  # name, directory, command, pass pattern
    local n=$1 d=$2 c=$3 p=$4 t0=$SECONDS ok=0
    (cd "$d" && SERDES_BUILD_DIR=${SERDES_BUILD_DIR:-$BENCH} SOC_BUILD=${SOC_BUILD:-$BENCH/soc} bash $c) \
        > $LOG/$n.log 2>&1 && grep -a -q -E "$p" $LOG/$n.log && ok=1
    result $n $((SECONDS - t0)) $ok "$c" "log: $LOG/$n.log"
}

# cocotbext-pcie's Root Complex on this checkout's TL (tl_top + trn_compat): the
# BFM's cocotb bench, a second host model beside pcieVHost
do_cocotb() {  # name
    local n=$1 t0=$SECONDS ok=0
    make -C vip/openPCIE_BFM/5.sim-regression --no-print-directory cocotb OC_RTL="${HERE%/*}" \
        > $LOG/$n.log 2>&1 && ok=1
    result $n $((SECONDS - t0)) $ok "cocotb" "$(grep -aoE 'TESTS=[0-9]+ PASS=[0-9]+ FAIL=[0-9]+' $LOG/$n.log | tail -1)"
}

# Our EP behind the real Artix-7 PCIE_2_1 hard macro: openPCIE's bench (XSIM,
# make run EP=ocp) on this checkout's RTL and firmware, from the openPCIE
# checkout beside this one (OPENPCIE_DIR), with its own environment and VIP
OPENPCIE_DIR=${OPENPCIE_DIR:-$(dirname "$(dirname "$HERE")")/openpcie}
do_hm() {  # name, the checkout to take the RTL and firmware from
    local n=$1 ocp=$2 t0=$SECONDS r ok=0  # not d: set-env.sh sets its own
    rm -rf $LOG/$n && mkdir -p $LOG/$n
    (cd "$OPENPCIE_DIR" && unset VIP_DIR VLT_J && source 4.build/set-env.sh > /dev/null 2>&1 &&
        make -C 5.sim run EP=ocp OCP_DIR="$ocp" RUN_DIR=$LOG/$n) > $LOG/$n.log 2>&1
    r=$(grep -a -m1 'FIRMWARE RESULT\|time limit\|^Fatal:' $LOG/$n.log | sed 's/^.*===> *//')
    case "$r" in *"(PASS)"*) ok=1;; esac
    result $n $((SECONDS - t0)) $ok "openPCIE: make run EP=ocp" "${r:-no result}"
}

do_mutants() {  # MUTANT_JOBS builds side by side: the job's cores shared among them
    local t0=$SECONDS ok=0 m=$((CORES < 6 ? CORES : 6))
    VLT_J=$((CORES / m)) make mutants MUTANT_JOBS=$m > $LOG/mutants.log 2>&1 && ok=1
    result mutants $((SECONDS - t0)) $ok "make mutants" "$(grep -a 'mutants missed' $LOG/mutants.log)"
}

# ---- the list: jobs, and checks of their logs ------------------------------
N=0
declare -a BG KEY NAME CMD
job() {    # key (its build: jobs with one key run one after the other), name, command...
    BG[N]=1; KEY[N]=$1; NAME[N]=$2; shift 2; CMD[N]=$(printf '%q ' "$@"); N=$((N + 1))
}
check() {  # command...: in list order, once the jobs above it have ended
    BG[N]=0; KEY[N]=; NAME[N]=; CMD[N]=$(printf '%q ' "$@"); N=$((N + 1))
}
objdir() { make -s --no-print-directory objdir "$@"; }
run()     { job "$(objdir DMA=0 "${@:2}")" $1 do_run "$@"; }
slip()    { job "$(objdir DMA=0 "${@:2}")" $1 do_slip "$@"; }
cpu()     { job "cpu$(objdir DMA=0 "${@:2}")" $1 do_cpu "$@"; }
bar3()    { job "3bar$(objdir DMA=0 "${@:2}")" $1 do_3bar "$@"; }
inj()     { job "inj$(objdir DMA=0 "${@:2}")" $1 do_inj "$@"; }
regress() { job "$(objdir "${@:3}")" $1 do_regress "$@"; }
bench()   { job "$2/${3%% *}" $1 do_bench "$@"; }  # a script in a directory: one build

# JOBS=N, an argument or in the environment; the other arguments are make variables
args=()
for a in "$@"; do
    case $a in JOBS=*) JOBS=${a#JOBS=};; PHY_REGRESS=*) PHY_REGRESS=${a#PHY_REGRESS=};; *) args+=("$a");; esac
done
set -- "${args[@]}"
# RUN_MB: the largest job's peak memory on 2 cores, measured 2026-11-29, all
# builds cold (make clean, no ccache): 0.9 GB
RUN_MB=1500
if [ -z "${JOBS:-}" ]; then
    JOBS=$(($(nproc) / 2))
    mem=$(awk '/^MemAvailable:/ {print int($2 / 1024)}' /proc/meminfo)
    [ $((mem / RUN_MB)) -lt $JOBS ] && JOBS=$((mem / RUN_MB)) MEM_BOUND=1
fi
case $JOBS in ''|*[!0-9]*) echo "JOBS must be a number (got \"$JOBS\")"; exit 2;; esac
[ $JOBS -ge 1 ] || JOBS=1
# each job's share of the cores: its Verilator builds (VLT_J; the default, 0,
# is every core) and the mutants' builds side by side. 2 when memory set JOBS:
# the cores RUN_MB is for
CORES=$(($(nproc) / JOBS))
[ -n "${MEM_BOUND:-}" ] && [ $CORES -gt 2 ] && CORES=2
[ $CORES -ge 1 ] || CORES=1
export VLT_J=$CORES

# the VIP, built once here, not by jobs side by side
VIP_DIR=$(make -s --no-print-directory vip "$@")
[ -d "$VIP_DIR/lib" ] || { echo "regression: no VIP (make vip)"; exit 1; }
export VIP_DIR

regress regress 1  SEEDS=100 REGRESS_JOBS=8 DMA=1 "$@"
# the EP model behind our PHY, the host on the serial line: only with
# PHY_REGRESS=1 (a system run that tests the PHY alone; on occasion)
if [ "${PHY_REGRESS:-0}" = 1 ]; then
    regress phy-regress 0  SEEDS=20 REGRESS_JOBS=8 IFACE=phy "$@"
fi

run serial         IFACE=serial "$@"
run serial-icarus  SIM=icarus IFACE=serial "$@"
sim_match() {
    if diff -q <(grep -a '===>' $LOG/serial.log) <(grep -a '===>' $LOG/serial-icarus.log) > /dev/null; then
        report sim-match 0 1 "Verilator = Icarus, serial" "the same ===> lines"
    else
        report sim-match 0 0 "Verilator = Icarus, serial" "diff the ===> lines of serial.log and serial-icarus.log"
    fi
}
check sim_match
# the EP model behind our PHY on Icarus: 4-state, it sees X out of a reset
# that Verilator's 2 states hide (the same rules pass; the times drift apart
# after about 0.7 ms, so no line-by-line match)
run phy-icarus     SIM=icarus IFACE=phy "$@"
# Our EP's runs: as top_pkg has it (the default build), then again with the
# CPU and BAR2 (cpu-*, in a copy). how: run or cpu; p: the names' prefix; d:
# the checkout
rtl_runs() {
    local how=$1 p=$2 d=$3
    shift 3
    # Our EP against the tester: its faults, the Recovery stage, Device Status
    # (#13), the host's Hot Reset (HOT_RESET=1: 2 ms and more), line noise each
    # way (NOISE=20: Recovery on lost symbol lock, #58) and PERST# in the run
    # (PERST=1). 30 ms: the tester's later stages need it (a build of its own)
    $how ${p}rtl-tester     EP=rtl HOT_RESET=1 NOISE=20 PERST=1 SIM_ARGS=+verilator+error+limit+100000 USRSIMFLAGS=-GRUN_SIM_US=30000 OBJ_TAG=tester "$@"
    $how ${p}rtl-serial     EP=rtl IFACE=serial A7RC=1 "$@"
    # The RC sets Disable Scrambling at the PIPE: our EP must stop scrambling, and
    # hold it (SVA #10)
    $how ${p}rtl-noscr      EP=rtl A7RC=1 SCRAMBLE=0 "$@"
    # The tester's faults on the serial line, through our PHY: a symbol from the
    # wrong disparity column and a code error (Receiver Errors, #3); the Recovery
    # stage (#9)
    $how ${p}rtl-serial-tester EP=rtl IFACE=serial NOISE=20 PERST=1 SIM_ARGS=+verilator+error+limit+100000 USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=tester "$@"
    # Recovery.Idle without Idle data from the RC: our EP must time out to
    # Recovery.RcvrLock, not Detect (PL.IDLE-TO, #34)
    $how ${p}rtl-idle-to    EP=rtl IDLE_TO=1 SIM_ARGS=+verilator+error+limit+100000 USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=idle "$@"
    # A disturbed link: never 8 good TS1 in a row for 24 ms. Our EP must go from
    # Recovery.RcvrLock to Configuration, LinkUp held, not to Detect (#46)
    $how ${p}rtl-lock-to    EP=rtl LOCK_TO=1 SIM_ARGS=+verilator+error+limit+100000 USRSIMFLAGS=-GRUN_SIM_US=40000 OBJ_TAG=lock "$@"
    # A host whose SKP Ordered Sets stop: our EP must go to Recovery by itself (#48)
    $how ${p}rtl-no-skp     EP=rtl NO_SKP=1 SIM_ARGS=+verilator+error+limit+100000 USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=noskp "$@"
    # The endpoint's REFCLK 300 ppm off the host's: the SerDes' RX buffer slips, is
    # reset each time, and the host's software notices nothing (#52). A slip can
    # land in a TLP (no clock tolerance compensation, #26): the DLL Naks it, the
    # replay recovers, and the host's checker expects it (A7RC_CLOCKING, Makefile)
    $how ${p}rtl-buf        EP=rtl IFACE=serial A7RC=1 PPM=300 OBJ_TAG=buf "$@"
    # Our EP behind the real hard macro of an Artix-7 Root Port (openPCIE, XSIM):
    # training, enumeration and the lab firmware's tests against AMD's own logic
    # (one openPCIE checkout: the hm-ocp jobs one after the other)
    if [ -f "$OPENPCIE_DIR/5.sim/Makefile" ]; then
        job hm-ocp ${p}hm-ocp do_hm ${p}hm-ocp "$d"
    else
        echo "${p}hm-ocp: not run, no openPCIE checkout in $OPENPCIE_DIR (OPENPCIE_DIR)"
    fi
}
# the copy with the CPU and BAR2, made here, before any job runs
CPU_DIR=$(bash top-copy.sh regress-cpu PLUS_EDUBOS5=1 PLUS_BAR2_BURSTPIO=1 PLUS_DMA=0) || exit 1
rtl_runs run "" "$(dirname "$HERE")" "$@"
# A spread-spectrum REFCLK, common clock (SSC=1: 5000 ppm down, 31.5 kHz): the
# SerDes BFM's PLL loop at our PLL_CI 4 must follow it, no cycle slip (#82).
# Then the loop at PLL_CI 1 must slip: only a check that the model reacts to
# PLL_CI (its gain scale is assumed, fitted to one board run), not a proof of
# the board's fault
run  rtl-ssc       EP=rtl IFACE=serial A7RC=1 SSC=1 "$@"
slip rtl-ssc-ci1   EP=rtl IFACE=serial A7RC=1 SSC=1 SIM_ARGS=+serdes_pll_ci=1 "$@"
rtl_runs cpu cpu- "$CPU_DIR" "$@"
# BAR2 there is 64-bit and prefetchable (top_pkg BAR2_PF): the host places it
# above 4 GB, so the tester's requests to it have 4-DW headers
cpu cpu-rtl-bar-hi EP=rtl BAR_HI=1 SIM_ARGS=+verilator+error+limit+100000 USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=tester "$@"
# The tester's testcases for the review's fixes (openPCIE_BFM CASE=, one build
# each): UR Detected, reserved DLLP types, the doorbell's Byte Enables, MSI and
# Bus Master Enable cleared with an MSI waiting, Malformed TLPs, credits; MPS
# written above Supported (full); with the CPU's firmware: an Unexpected
# Completion, the doorbell, MSI off
run rtl-case-def   EP=rtl A7RC_CASE=ur,dllp-rsvd,msi-be,msi-off,malformed,credits "$@"
run rtl-case-mps   EP=rtl PROFILE=full A7RC_CASE=mps-over "$@"
# Extended Synch (full: Linux never sets it): 1024 TS1 in Recovery.RcvrLock
run rtl-case-ext-synch EP=rtl PROFILE=full A7RC_CASE=ext-synch "$@"
# Random header fields (openPCIE_BFM Headers()): Requester IDs off bus 0,
# Tags 0-255, any Byte Enables; a header reader that takes DW1 for DW0 fails
run rtl-headers    EP=rtl A7RC_CASE=headers "$@"
# The silent-endpoint trigger (openPCIE_BFM CfgRace()): BAR reads, all 32 tags
# busy, config reads of 00h-FFh among them; pci_eerie went silent so on the
# board. Then with its TX arbiter race planted in our tlp_tx (TX_RACE=1,
# SIM_RACE): the stage must catch it, the endpoint silent
run rtl-cfg-race   EP=rtl A7RC_CASE=cfg-race CFG_RACE=20000 SIM_ARGS=+verilator+error+limit+100000 USRSIMFLAGS=-GRUN_SIM_US=30000 OBJ_TAG=tester "$@"
run rtl-txrace-bug EP=rtl TX_RACE=1 A7RC_CASE=cfg-race CFG_RACE=4000 "$@"
cpu cpu-case-fw    EP=rtl A7RC_CASE=cpl-unexp,msi-be,msi-off "$@"
# Three hw_pio, in a copy: BAR0 4 KB RAM + soc_if, BAR1 all soc_if, BAR2 4 KB
# RAM, a memory model on soc_if (5.sim/models/soc_user_model.sv). The tester
# reads and writes each BAR
BAR3_DIR=$(bash top-copy.sh regress-3bar PLUS_EDUBOS5=0 PLUS_BAR1_PIO=1 PLUS_BAR2_BURSTPIO=1 PLUS_DMA=0 \
           BAR0_SOC_IF=1 BAR1_RAM_KB=0 BAR1_SOC_IF=1) || exit 1
bar3 3bar-tester   EP=rtl "$@"
# ... the silent-endpoint trigger on BAR0 and BAR2 there
bar3 3bar-cfg-race EP=rtl A7RC_CASE=cfg-race CFG_RACE=4000 "$@"
# The EP's error injection (PLUS_ERR_INJ), in a copy: the tester's err-inj,
# each corrupted TLP Naked, replayed and counted, at the PIPE (an LCRC bit) and
# on the serial line (also an invalid 8b/10b code); tb_dll_phy's step 11 below
INJ_DIR=$(bash top-copy.sh regress-inj PLUS_ERR_INJ=1) || exit 1
inj inj-case        EP=rtl A7RC_CASE=err-inj "$@"
inj inj-case-serial EP=rtl IFACE=serial A7RC_CASE=err-inj "$@"
# Our EP with its DMA, Max_Payload_Size 128 and 256, in copies: the full build
# (PLUS_EDUBOS5, PLUS_BAR2_BURSTPIO, PLUS_DMA 1), then the same without the
# CPU. The tester, LitePCIe's dma_test with every buffer checked word by word,
# the MB/s
bench perf    .                    "run-perf.sh"       'perf: 0 failed'
bench perf-hw .                    "run-perf.sh PLUS_EDUBOS5=0" 'perf: 0 failed'
# ... the same with 64-bit DMA addresses, its buffers above 4 GB: 4-DW headers
bench perf-a64 .                   "run-perf.sh PLUS_EDUBOS5=0 PLUS_DMA_ADDR64=1" 'perf: 0 failed'
# ... the host never answers the DMA Reader's reads: our EP's Completion Timeout,
# 50 us to 50 ms, Non-Fatal, then one buffer through the DMA (TL.CPL-TO; about
# 21 ms of link time). In a copy with the DMA, no CPU
CTO_DIR=$(bash top-copy.sh regress-cto PLUS_EDUBOS5=0 PLUS_BAR2_BURSTPIO=1 PLUS_DMA=1) || exit 1
job cto rtl-cto do_cto rtl-cto EP=rtl LITEPCIE=1 CPL_TO=1 STREAM=0 MPS=256 SEED=1 INIT_SEED=off \
    USRSIMFLAGS=-GRUN_SIM_US=80000 OBJ_TAG=cto "$@"
# ... the tester's LitePCIe testcases there: register reads, short descriptors,
# the Writer stopped mid-transfer; requests in D3hot (full)
job cto rtl-case-lp do_cto rtl-case-lp EP=rtl LITEPCIE=1 STREAM=0 MPS=256 SEED=1 INIT_SEED=off \
    USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=cto A7RC_CASE=csr-rd,lp-short,lp-stop "$@"
job cto rtl-case-d3 do_cto rtl-case-d3 EP=rtl LITEPCIE=1 STREAM=0 MPS=256 SEED=1 INIT_SEED=off \
    USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=cto PROFILE=full A7RC_CASE=d3-dma "$@"
# ... config reads while the DMA runs both ways (openPCIE_BFM CfgDma()): the
# host's lspci during C2H and H2C. Then with TX_RACE=1: the race must show
job cto rtl-cfg-dma do_cto rtl-cfg-dma EP=rtl LITEPCIE=1 STREAM=0 MPS=256 SEED=1 INIT_SEED=off \
    USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=cto A7RC_CASE=cfg-dma CFG_DMA=2000 "$@"
job cto rtl-dmarace-bug do_cto rtl-dmarace-bug EP=rtl LITEPCIE=1 STREAM=0 MPS=256 SEED=1 INIT_SEED=off \
    USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=cto TX_RACE=1 A7RC_CASE=cfg-dma CFG_DMA=2000 "$@"
# ... an MSI per buffer (MSI_EVERY=1) while the DMA runs on: LitePCIe's
# stage (at its n-th MSI the buffers of n IRQs in memory, 2.4.1), then the
# config reads meeting the MSIs (TL.CPL-WAIT). Then with MSI_PASS=1, an MSI
# planted to pass the data before it: the stage must catch it. Both with the
# lab RC's credits (A7RC_INITFC=0): max_perf's are infinite, and the stage
# holds UpdateFCs to make the MSI race its data
job cto rtl-msi-every1 do_cto rtl-msi-every1 EP=rtl LITEPCIE=1 STREAM=0 MPS=256 SEED=1 INIT_SEED=off \
    RC_HOST=max_perf A7RC_INITFC=0 MSI_EVERY=1 USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=cto A7RC_CASE=litepcie,cfg-dma CFG_DMA=1000 "$@"
job cto rtl-msipass-bug do_cto rtl-msipass-bug EP=rtl LITEPCIE=1 STREAM=0 MPS=256 SEED=1 INIT_SEED=off \
    RC_HOST=max_perf A7RC_INITFC=0 MSI_EVERY=1 USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=cto MSI_PASS=1 A7RC_CASE=litepcie "$@"
# ... config reads while the EP streams C2H writes alone, without pause: the
# LitePCIe Writer fed by the DMA test's generator (PLUS_DMA_TEST, BAR0
# 0xC800), in a copy. Each within 50 us (TL.CPL-WAIT). A Completion waits
# for the writes queued before its request (tlp_tx, D2a): at most one TX
# queue, 4 KB (measured: 27.2 us). Then a slow host, credits back at about
# 167 MB/s (FC_RATE=24): the write queue never empties (measured: 29.9 us)
C2H_DIR=$(bash top-copy.sh regress-c2h PLUS_EDUBOS5=0 PLUS_BAR2_BURSTPIO=1 PLUS_DMA=1 PLUS_DMA_TEST=1) || exit 1
C2H_RUN=(EP=rtl LITEPCIE=1 STREAM=0 MPS=256 SEED=1 INIT_SEED=off USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=c2h
         A7RC_CASE=cfg-dma CFG_DMA=1000 CFG_DMA_C2H=1 C2H_SRC=0xc808=0x01e00280,0xc804=1 C2H_SRC_OFF=0xc804=0)
job c2h rtl-cfg-c2h do_c2h rtl-cfg-c2h "${C2H_RUN[@]}" "$@"
job c2h rtl-cfg-c2h-slow do_c2h rtl-cfg-c2h-slow "${C2H_RUN[@]}" FC_RATE=24 "$@"
# ... the host ever slower, FC_RATE 4 to 70 (211 to 58 MB/s): each wait
# within 3.4 us + 4 KB / R + 30%, and 50 us while R > 88 MB/s; below that
# over 50 us is D2a's limit with a 4 KB queue, an unbounded one fails
job c2h rtl-rate-sweep do_sweep rtl-rate-sweep "${C2H_RUN[@]}" CFG_DMA=300 USRSIMFLAGS=-GRUN_SIM_US=40000 "$@"
# ... producer and consumer (openPCIE_BFM OrderPc()): the Writer's buffers,
# its loop status read all along; each buffer it counts in memory at the
# Completion (TL.ORDER-PC). Fed by the generator, then by the Reader
C2H_OPC=(EP=rtl LITEPCIE=1 STREAM=0 MPS=256 SEED=1 INIT_SEED=off USRSIMFLAGS=-GRUN_SIM_US=20000 OBJ_TAG=c2h
         A7RC_CASE=order-pc ORDER_PC=400)
job c2h rtl-order-pc do_c2h rtl-order-pc "${C2H_OPC[@]}" C2H_SRC=0xc808=0x01e00280,0xc804=1 C2H_SRC_OFF=0xc804=0 "$@"
job c2h rtl-order-pc-lb do_c2h rtl-order-pc-lb "${C2H_OPC[@]}" "$@"
# ... the DMA test itself there (5.sim/usercode/a7rc_dma_test.h): frames each
# way, every pixel checked, then with faults planted
job c2h rtl-dma-frame do_c2h rtl-dma-frame EP=rtl LITEPCIE=1 STREAM=0 MPS=256 SEED=1 INIT_SEED=off \
    USRSIMFLAGS=-GRUN_SIM_US=20000 A7RC_CASE=dma-frame "$@"
# ... host writes into BAR0 while the DMA reads host memory (openPCIE_BFM
# BarDma()), in a copy with the CPU: BAR0 is firmware, about 30 us a write.
# The DMA's CplDs wait behind each write, in our P queue and, by D2a, in the
# host. H2C MB/s alone, with the writes, with D2a kept. MPS 256 with
# 256-byte writes; at MPS 128 the writes run out of header credits (#67)
BARDMA_DIR=$(bash top-copy.sh regress-bardma PLUS_EDUBOS5=1 PLUS_BAR2_BURSTPIO=1 PLUS_DMA=1) || exit 1
BARDMA_RUN=(EP=rtl LITEPCIE=1 STREAM=0 SEED=1 INIT_SEED=off USRSIMFLAGS=-GRUN_SIM_US=20000 A7RC_CASE=bar-dma)
job bardma rtl-bar-dma do_bardma rtl-bar-dma "${BARDMA_RUN[@]}" MPS=256 BAR_DMA_TLP=256 "$@"
job bardma rtl-bar-dma-128 do_bardma rtl-bar-dma-128 "${BARDMA_RUN[@]}" MPS=128 "$@"
# Sustained load, as the hardware BAR0 test: 1000 mix requests to the EP model
run load           MIX=1000 "$@"
# The EP model through line noise and PERST# (the BFM's own endpoint: the
# stages themselves, on this bench)
run noise-perst    NOISE=20 PERST=1 "$@"
# Our TL beside the EP model, fed what the EP model's DLL hands its TL: its
# completions against the EP model's
run tl-shadow      TL=1 "$@"
tl_check() {
    if grep -a -q 'TL SHADOW: PASS' $LOG/tl-shadow.log; then
        report tl-check 0 1 "TL=1" "$(grep -a 'completions compared' $LOG/tl-shadow.log)"
    else
        report tl-check 0 0 "TL=1" "$(grep -a -m1 'TL SHADOW\|TL shadow: .*differ\|%Error' $LOG/tl-shadow.log)"
    fi
}
check tl_check
# The EP model misbehaves (SIM_FAULT): the host's error paths
run fault-crs      SIM_FAULT=crs "$@"
run fault-late     SIM_FAULT=late "$@"
run fault-nocpl    SIM_FAULT=nocpl "$@"

# The checker against broken EP models (openPCIE_BFM 4.build/mutants.py)
if [ -f vip/openPCIE_BFM/4.build/mutants.py ]; then
    job mutants mutants do_mutants
else
    check echo "mutants: skipped, the openPCIE_BFM submodule has no 4.build/mutants.py yet"
fi

bench pipe    ../2.rtl/2.pipe/sim  "run-pipe.sh"    'TEST PASSED'  # the PIPE, a SerDes that answers late or not (#52, #53)
bench dll-phy ../2.rtl/4.dll/sim   "run-dll-phy.sh"    'TEST PASSED'
bench dll-stp ../2.rtl/4.dll/sim   "run-dll-phy.sh --inject=stp" 'TEST PASSED'
bench dll-end ../2.rtl/4.dll/sim   "run-dll-phy.sh --inject=end" 'TEST PASSED'
job ../2.rtl/4.dll/sim/run-dll-phy.sh dll-phy-inj do_bench dll-phy-inj "$INJ_DIR/2.rtl/4.dll/sim" "run-dll-phy.sh" 'TEST PASSED'  # step 11: error injection
bench ltssm   ../2.rtl/3.mac/sim   "run-ltssm.sh"      'TEST PASSED'  # Recovery.RcvrLock's timeout (#46)
bench mac     ../2.rtl/3.mac/sim   "run-mac.sh"     'TEST PASSED'  # the symbols in and out, at random
bench dll-rx  ../2.rtl/4.dll/sim   "run-dll-rx.sh"     'TEST PASSED'  # random packets, good and bad (#4, #29, #44)
bench retry   ../2.rtl/4.dll/sim   "run-retry.sh"      'TEST PASSED'  # several TLPs in flight (#42)
bench tl      ../2.rtl/5.tlp/sim   "run-tl.sh"         'TEST PASSED'
bench tlp-rx  ../2.rtl/5.tlp/sim   "run-tlp-rx.sh"     'TEST PASSED'  # the TL's receive side, random TLPs
bench tlp-tx  ../2.rtl/5.tlp/sim   "run-tlp-tx.sh"     'TEST PASSED'  # the TL's transmit side, random TLPs and credits
bench tlp-tx-formal ../2.rtl/5.tlp/formal "run-formal.sh order wait old" 'TEST PASSED'  # bmc from reset: order, D2a, a Completion's wait; the old tlp_tx must fail
bench pio     ../2.rtl/5.tlp/sim   "run-pio.sh"        'TEST PASSED'  # hw_pio: RAM, RAM + soc_if, soc_if
bench cnt     ../2.rtl/5.tlp/sim   "run-cnt.sh"        'TEST PASSED'  # link counters (#27)
bench rst     ../2.rtl/5.tlp/sim   "run-rst.sh"        'TEST PASSED'  # clk_rst_gen: PERST# and phy_rdy each reset the MAC
bench db      ../2.rtl/5.tlp/sim   "run-db.sh"         'TEST PASSED'  # msi_doorbell: which writes ring it
bench dma-tags  ../2.rtl/8.dma/sim "run-tags.sh"       'TEST PASSED'  # DMA: tags, Completions, timeout (#45)
bench dma-split ../2.rtl/8.dma/sim "run-split.sh"      'TEST PASSED'  # ... requests down, dn_req on reads only
bench dma-loop  ../2.rtl/8.dma/sim "run-loop.sh"       'TEST PASSED'  # ... Reader and Writer, failed reads
bench dma-table ../2.rtl/8.dma/sim "run-table.sh"      'TEST PASSED'  # ... descriptor tables
bench dma-tx    ../2.rtl/8.dma/sim "run-tx.sh"         'TEST PASSED'  # ... its turn on TX
bench dma-csr   ../2.rtl/8.dma/sim "run-csr.sh"        'TEST PASSED'  # ... LitePCIe's registers
bench dma-loop64  ../2.rtl/8.dma/sim "run-loop.sh --addr64"  'TEST PASSED'  # ... 64-bit addresses, across 4 GB
bench dma-table64 ../2.rtl/8.dma/sim "run-table.sh --addr64" 'TEST PASSED'
bench dma-tx64    ../2.rtl/8.dma/sim "run-tx.sh --addr64"    'TEST PASSED'  # ... 3-DW and 4-DW headers
bench dma-csr64   ../2.rtl/8.dma/sim "run-csr.sh --addr64"   'TEST PASSED'
# ... with the FIFOs in the fabric (PLUS_CC_FIFO_HM 0), in a copy; the key of
# the bench above: they share its build directory, so one after the other
FAB_DIR=$(bash top-copy.sh regress-fab PLUS_CC_FIFO_HM=0 PLUS_DMA=1) || exit 1
job ../2.rtl/8.dma/sim/run-loop.sh  dma-loop-fab  do_bench dma-loop-fab  "$FAB_DIR/2.rtl/8.dma/sim" "run-loop.sh"  'TEST PASSED'
job ../2.rtl/8.dma/sim/run-table.sh dma-table-fab do_bench dma-table-fab "$FAB_DIR/2.rtl/8.dma/sim" "run-table.sh" 'TEST PASSED'
bench soc-tx  ../2.rtl/7.soc/sim   "run-soc.sh tx"     'TEST PASSED'  # TX batch
bench soc-rx  ../2.rtl/7.soc/sim   "run-soc.sh rx"     'TEST PASSED'  # RX ring, burst loopback
bench soc-cpl ../2.rtl/7.soc/sim   "run-soc.sh cpl"    'TEST PASSED'  # EP: split CplDs, UR
job cocotb cocotb do_cocotb cocotb  # cocotbext-pcie's RC on our TL

# ---- run the list: JOBS at a time, each when its build is free -------------
RES=$LOG/.jobs  # job i's report() call
rm -rf $RES
mkdir -p $RES
declare -a STATE  # job i: "" waiting, r running, d ended (a check: d)
declare -A ENTRY  # pid: its job
running=0
for ((i = 0; i < N; i++)); do STATE[i]=$([ ${BG[i]} = 1 ] || echo d); done

free_build() {  # job: no job above it with its key still to end
    local j
    for ((j = 0; j < $1; j++)); do
        [ ${BG[j]} = 1 ] && [ "${KEY[j]}" = "${KEY[$1]}" ] && [ "${STATE[j]}" != d ] && return 1
    done
    return 0
}

# Ctrl-C: every process of the jobs, found by a variable in its environment
# (some leave the process tree: mutants.py's makes, in sessions of their own)
TAG=OCP_REGRESSION=$$.$(date +%s%N)
tagged() { grep -l -s -z -x -F "$TAG" /proc/[0-9]*/environ | cut -d/ -f3; }
stop() {
    trap - INT TERM
    kill -TERM $(tagged) 2> /dev/null
    sleep 2
    kill -KILL $(tagged) 2> /dev/null
    wait
    echo "regression: interrupted"
    exit 130
}
trap stop INT TERM

out=0
while :; do
    while [ $out -lt $N ] && [ "${STATE[out]}" = d ]; do  # the ended ones, in list order
        if [ ${BG[out]} = 0 ]; then eval "${CMD[out]}"
        elif [ -s $RES/$out ]; then . $RES/$out
        else report ${NAME[out]} 0 0 "" "the job ended without a result"; fi
        out=$((out + 1))
    done
    [ $out -lt $N ] || break
    for ((i = out; i < N && running < JOBS; i++)); do
        [ -z "${STATE[i]}" ] && free_build $i || continue
        ( export "$TAG"; eval "${CMD[i]}" ) > $RES/$i 2> $RES/$i.err &  # stderr: the shell's own notes
        ENTRY[$!]=$i; STATE[i]=r; running=$((running + 1))
    done
    pid=
    wait -n -p pid
    [ -n "$pid" ] && [ -n "${ENTRY[$pid]:-}" ] || continue
    STATE[${ENTRY[$pid]}]=d; unset "ENTRY[$pid]"; running=$((running - 1))
done

echo "regression: $fails unexpected"
[ $fails = 0 ]

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Nov 2, 2026
# -----------------------------------------------------------------------------
