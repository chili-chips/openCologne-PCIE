#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Sanity, after every change (README.md, Sanity and regression): nine runs,
#   about 5 minutes. Each must end RC MODEL RESULT: PASS; Verilator and Icarus must
#   print the same ===> lines (EP model and our EP). The EP DMA stage is off (DMA=0, #14).
#   rtl-serial is the one run through top (its SerDes nets, by hierarchy);
#   model-phy runs the EP model behind the same PHY; rtl-hw our EP without the
#   CPU (PLUS_EDUBOS5 0, in a copy). Our EP's runs stop at any
#   SVA (#6, the dropped SKP, is fixed).
#   Prints one line per run, logs in obj/sanity/; exits 1 if any run fails.
#
#   Usage: bash run-sanity.sh [make variables, e.g. OPTFLAG=-O0]
#==========================================================================

set -u
cd "$(dirname "$0")"
LOG=obj/sanity
mkdir -p $LOG
fails=0

run() {  # name, make variables; in DIR, a copy (top-copy.sh), if set
    local n=$1 t0=$SECONDS r
    shift
    make -C "${DIR:-..}/5.sim" run DMA=0 "$@" > $LOG/$n.log 2>&1
    r=$(grep -a -m1 'RC MODEL RESULT\|time limit' $LOG/$n.log)
    case "$r" in
        *"RESULT: PASS"*) ;;
        *) fails=$((fails + 1)) ;;
    esac
    printf '%-16s %4d s  %-36s %s\n' "$n" $((SECONDS - t0)) "$*" "${r:-no result, see $LOG/$n.log}"
}

run model         "$@"
run model-icarus  SIM=icarus "$@"
run model-serial  IFACE=serial "$@"
run model-phy     IFACE=phy "$@"
run rtl           EP=rtl A7RC=1 "$@"
run rtl-vproc     EP=rtl CPU=vproc A7RC=1 "$@"
run rtl-serial    EP=rtl IFACE=serial A7RC=1 "$@"
run rtl-icarus    EP=rtl A7RC=1 SIM=icarus "$@"
# the endpoint without the CPU (top_pkg PLUS_EDUBOS5 0: fw_bar0), in a copy
DIR=$(bash top-copy.sh sanity-hw "PLUS_EDUBOS5=1'b0") || exit 1
DIR=$DIR run rtl-hw EP=rtl A7RC=1 "$@"

same() {  # Verilator's log, Icarus' log
    if diff -q <(grep -a '===>' $LOG/$1.log) <(grep -a '===>' $LOG/$2.log) > /dev/null; then
        echo "Verilator = Icarus ($1, $2): the same ===> lines"
    else
        echo "Verilator and Icarus differ: diff <(grep -a '===>' $LOG/$1.log) <(grep -a '===>' $LOG/$2.log)"
        fails=$((fails + 1))
    fi
}
same model model-icarus
same rtl rtl-icarus
echo "sanity: $fails failed"
[ $fails = 0 ]

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Nov 2, 2026
# -----------------------------------------------------------------------------
