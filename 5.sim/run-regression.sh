#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause
#
# Regression, before a push (README.md, Sanity and regression): about 8
# minutes. 100 random seeds, 20 with the EP model behind our PHY, Verilator
# against Icarus on the serial line, our EP against the tester and with the
# real PHY, and the block benches of the PHY, the DLL and the TL. The EP DMA
# stage runs on the EP model at the PIPE only (DMA=1 in the seeds); our EP has
# no DMA (#14).
# A run that fails on open issues is reported as "known" with them; update
# KNOWN as they close. Prints one line per run, logs in obj/regression/;
# exits 1 if a run fails that should pass, or a known one passes.
#
# Usage: bash run-regression.sh [make variables, e.g. SIM=icarus]

set -u
cd "$(dirname "$0")"
HERE=$PWD
LOG=$HERE/obj/regression
mkdir -p $LOG
fails=0

# the runs that fail today, and why
declare -A KNOWN=(
    [rtl-tester]="#13"  # fixed: #4 (back to back) 2026-11-27, #3 (REPLAY_TIMER) and #29 (EDB) 2026-11-28, #9 2026-11-29
    [fault-nocpl]="by design"                  # SIM_FAULT=nocpl: the request is never completed
    [rtl-serial-tester]="#13"                  # fixed: #3 (Receiver Error), #9 2026-11-29
)
# ... and what the log of each must show: another failure is not the known one
declare -A KNOWN_SIG=(
    [rtl-tester]="CHECK CFG.ERR-STATUS"   # #13: Device Status after the tester's errors
    [fault-nocpl]="never completed"
    [rtl-serial-tester]="CHECK CFG.ERR-STATUS"
)
# ... and design assertions a known issue explains, tagged with another
# issue's SVA (an ERE on the message); none now
declare -A KNOWN_SVA=()

# ... and the checks a known run must no longer show: a fixed bug coming back;
# the run then fails even though it is known. Entries separated by ";;", each
# an ERE on the log, or "A ==> B": B within 2 lines after A (a check that
# counts only right after its fault)
declare -A FIXED=(
    # #3 (REPLAY_TIMER); #29 (EDB lost in the MAC): a Nak right after the nullified TLP;
    # #3 (a Nak of the TLP sent acknowledges it): a replay right after that Nak
    # (DL.REPLAY, or DL.REPLAY-ORDER if late: "DL[.]REPLAY" takes both)
    # #9 (the EP stays in L0 through the host's Recovery: it replays into it, a
    # TLP Acked meanwhile too; no retrain at REPLAY_NUM's rollover; packets
    # sent in its Recovery, an UpdateFC lost)
    # (DL.REPLAY* also takes DL.REPLAY-ORDER and DL.REPLAY-NUM)
    [rtl-tester]="sends a nullified TLP ==> CHECK DL[.]NAK ;;CHECK DL[.]REPLAY;;CHECK PL[.]L0-ONLY;;CHECK FC[.]UPDATE-PERIOD"
    # #3 (a Receiver Error, the disparity error of the tester's TLP): its Nak;
    # #9 as above. #7's SKP drop in that Recovery (SVA #6) fails as an
    # assertion of an issue not known here
    [rtl-serial-tester]="CHECK DL\.BAD-TLP;;CHECK DL[.]REPLAY;;CHECK PL[.]L0-ONLY;;CHECK FC[.]UPDATE-PERIOD"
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
    elif [ $ok = 1 ]; then st="PASS"
    else st="FAIL"; fails=$((fails + 1)); fi
    printf '%-14s %4d s  %-44s %s  (%s)\n' "$n" "$t" "$what" "$st" "$r"
}

run() {  # name, make variables
    local n=$1 t0=$SECONDS r ok=0
    shift
    make run DMA=0 "$@" > $LOG/$n.log 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' $LOG/$n.log)
    case "$r" in *"RESULT: PASS"*) ok=1;; esac
    report $n $((SECONDS - t0)) $ok "make $*" "${r:-no result}"
}

bench() {  # name, directory, command, pass pattern
    local n=$1 d=$2 c=$3 p=$4 t0=$SECONDS ok=0
    (cd "$d" && bash $c) > $LOG/$n.log 2>&1 && grep -a -q -E "$p" $LOG/$n.log && ok=1
    report $n $((SECONDS - t0)) $ok "$c" "log: $LOG/$n.log"
}

t0=$SECONDS
make regress SEEDS=100 REGRESS_JOBS=8 DMA=1 "$@" > $LOG/regress.log 2>&1
r=$(grep -a 'seeds failed' $LOG/regress.log | tail -1)
case "$r" in "0 of "*) ok=1;; *) ok=0;; esac
report regress $((SECONDS - t0)) $ok "make regress SEEDS=100 REGRESS_JOBS=8 DMA=1" "$r; $(grep -a 'rules checked in no seed' $LOG/regress.log | tail -1)"

# the EP model behind our PHY, the host on the serial line (obj/regress/ again)
t0=$SECONDS
make regress SEEDS=20 REGRESS_JOBS=8 IFACE=phy "$@" > $LOG/phy-regress.log 2>&1
r=$(grep -a 'seeds failed' $LOG/phy-regress.log | tail -1)
case "$r" in "0 of "*) ok=1;; *) ok=0;; esac
report phy-regress $((SECONDS - t0)) $ok "make regress SEEDS=20 REGRESS_JOBS=8 IFACE=phy" "$r"

run serial         IFACE=serial "$@"
run serial-icarus  SIM=icarus IFACE=serial "$@"
if diff -q <(grep -a '===>' $LOG/serial.log) <(grep -a '===>' $LOG/serial-icarus.log) > /dev/null; then
    report sim-match 0 1 "Verilator = Icarus, serial" "the same ===> lines"
else
    report sim-match 0 0 "Verilator = Icarus, serial" "diff the ===> lines of serial.log and serial-icarus.log"
fi
# Our EP against the tester: its faults, the Recovery stage, Device Status
# (#13). 20 ms: the tester's later stages need it
run rtl-tester     EP=rtl SIM_ARGS=+verilator+error+limit+100000 USRSIMFLAGS=-GRUN_SIM_US=20000 "$@"
run rtl-serial     EP=rtl IFACE=serial A7RC=1 "$@"
# The tester's faults on the serial line, through our PHY: a symbol from the
# wrong disparity column and a code error (Receiver Errors, #3); the Recovery
# stage (#9)
run rtl-serial-tester EP=rtl IFACE=serial SIM_ARGS=+verilator+error+limit+100000 USRSIMFLAGS=-GRUN_SIM_US=20000 "$@"
# Sustained load, as the hardware BAR0 test: 1000 mix requests to the EP model
run load           MIX=1000 "$@"
# Our TL beside the EP model, fed what the EP model's DLL hands its TL: its
# completions against the EP model's
run tl-shadow      TL=1 "$@"
if grep -a -q 'TL SHADOW: PASS' $LOG/tl-shadow.log; then
    report tl-check 0 1 "TL=1" "$(grep -a 'completions compared' $LOG/tl-shadow.log)"
else
    report tl-check 0 0 "TL=1" "$(grep -a -m1 'TL SHADOW\|TL shadow: .*differ\|%Error' $LOG/tl-shadow.log)"
fi
# The EP model misbehaves (SIM_FAULT): the host's error paths
run fault-crs      SIM_FAULT=crs "$@"
run fault-late     SIM_FAULT=late "$@"
run fault-nocpl    SIM_FAULT=nocpl "$@"

# The checker against broken EP models (openPCIE_BFM 4.build/mutants.py)
if [ -f vip/openPCIE_BFM/4.build/mutants.py ]; then
    t0=$SECONDS
    make mutants MUTANT_JOBS=6 > $LOG/mutants.log 2>&1 && ok=1 || ok=0
    report mutants $((SECONDS - t0)) $ok "make mutants" "$(grep -a 'mutants missed' $LOG/mutants.log)"
else
    echo "mutants: skipped, the openPCIE_BFM submodule has no 4.build/mutants.py yet"
fi

bench pipe64  ../2.rtl/1.phy/3.sim "run-phy.sh pipe64" '^ ####    ###    ####  ####  #####  ####'  # the PASSED banner
bench equiv   ../2.rtl/1.phy/3.sim "run-phy.sh equiv"  'RESULT: PASSED'
bench dll-phy ../2.rtl/4.dll/sim   "run-dll-phy.sh"    'TEST PASSED'
bench dll-stp ../2.rtl/4.dll/sim   "run-dll-phy.sh --inject=stp" 'TEST PASSED'
bench dll-end ../2.rtl/4.dll/sim   "run-dll-phy.sh --inject=end" 'TEST PASSED'
bench rx-ring ../2.rtl/4.dll/sim   "run-rx-ring.sh"    'TEST PASSED'  # TLPs back to back (#4)
bench tl      ../2.rtl/5.tlp/sim   "run-tl.sh"         'TEST PASSED'
bench soc-tx  ../2.rtl/7.soc/sim   "run-soc.sh tx"     'TEST PASSED'  # TX batch
bench soc-rx  ../2.rtl/7.soc/sim   "run-soc.sh rx"     'TEST PASSED'  # RX ring, burst loopback
bench soc-cpl ../2.rtl/7.soc/sim   "run-soc.sh cpl"    'TEST PASSED'  # EP: split CplDs, UR

echo "regression: $fails unexpected"
[ $fails = 0 ]
