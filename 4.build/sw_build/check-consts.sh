#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   check-consts.sh: the firmware's constants that the hardware and the host
#   model also know must be the same everywhere. The firmware's (3.sw/common
#   pcie.h) against top_pkg.sv (msi_doorbell, the endpoint without a CPU),
#   soc_top.sv (the PASS LED) and, when the submodule is there, the RC
#   model's ep_msi.h. C and SystemVerilog cannot share one file, so the
#   firmware build runs this instead: a difference stops it.
#
#   Usage: bash check-consts.sh     (from anywhere; the Makefile runs it)
#==========================================================================

set -u
R=$(cd "$(dirname "$0")/../.." && pwd)
H=$R/3.sw/common/pcie.h

c_val() {  # name, file: the value of #define name 0x...
    sed -n "s/^#define  *$1  *\(0x[0-9A-Fa-f]*\)u\{0,1\}\b.*/\1/p" "$2" | head -1
}
sv_val() {  # name, file: the value of localparam ... name = N'hX;
    local v
    v=$(sed -n "s/.* $1 *= *[0-9]*'h\([0-9A-Fa-f_]*\);.*/\1/p" "$2" | head -1 | tr -d _)
    [ -n "$v" ] && echo "0x$v"
}

bad=0
same() {  # what, value 1, where 1, value 2, where 2
    if [ -z "$2" ] || [ -z "$4" ] || [ $(($2)) != $(($4)) ]; then
        echo "check-consts: $1: ${2:-missing} in $3, ${4:-missing} in $5" >&2
        bad=1
    fi
}

db=$(sv_val BAR0_DOORBELL "$R/2.rtl/top_pkg.sv")   # BAR0 offset [15:7]
same "MSI doorbell" "$(c_val MSI_DOORBELL "$H")" pcie.h "${db:+$((db << 7))}" top_pkg.sv
same "MSI marker" "$(c_val MSI_MARKER "$H")" pcie.h "$(sv_val BAR0_MSI_MARKER "$R/2.rtl/top_pkg.sv")" top_pkg.sv
same "PASS marker" "$(c_val RESULT_PASS "$H")" pcie.h "$(sv_val FW_RESULT_PASS "$R/2.rtl/7.soc/soc_top.sv")" soc_top.sv
M=$R/5.sim/vip/openPCIE_BFM/3.sw/a7rc/ep_msi.h
if [ -f "$M" ]; then
    same "MSI doorbell" "$(c_val MSI_DOORBELL "$H")" pcie.h "$(c_val EP_MSI_DOORBELL "$M")" ep_msi.h
    same "MSI marker" "$(c_val MSI_MARKER "$H")" pcie.h "$(c_val EP_MSI_MARKER "$M")" ep_msi.h
fi
exit $bad

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        April 2025
# -----------------------------------------------------------------------------
