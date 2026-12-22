#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   The TL's transmit side, checked from reset (fv_tlp_tx.sv, SymbiYosys,
#   ABC bmc3; the depths are in fv_tlp_tx.sby):
#     order  the user's words leave once, in order; D2a holds
#     wait   a Completion goes within WAIT_N clocks once the posted TLPs
#            queued before its request was taken have gone
#     flow   Bus Master Enable comes and goes: the queue head never sticks
#     pass   no NP header credit: posted TLPs and Completions pass a
#            blocked read
#     gate   a user who writes a read only while fc_nph is above 0 (dma_tx)
#            never has one waiting for a credit; fc_nph is exact
#     old    the wait check on tlp_tx before the fix (git REV, default
#            2d63b41): it must find the starvation
#   Needs sby, yosys with the slang plugin, yosys-abc (OSS CAD Suite).
#
#   usage:  bash run-formal.sh [order|wait|flow|pass|gate|old [REV]] ...   (default: order wait flow pass gate)
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../.." && pwd)"
BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/formal-tlp-tx"

tasks=("$@")
[ ${#tasks[@]} -eq 0 ] && tasks=(order wait flow pass gate)

prepare() {  # the tlp_tx to prove: "" this checkout's, else a git revision's
    rm -rf "${B}"
    mkdir -p "${B}/src"
    cp "${RTL}/top_pkg.sv" "${RTL}/2.pipe/pipe_pkg.sv" "${RTL}/4.dll/dll_pkg.sv" \
       "${RTL}/5.tlp/trn_pkg.sv" "${RTL}/5.tlp/tl_pkg.sv" "${RTL}/6.trn_bridge/axis_if.sv" \
       "${RTL}/5.tlp/tlp_queue.sv" "${RTL}/5.tlp/tlp_tx.sv" "${HERE}/fv_tlp_tx.sv" "${B}/src/"
    cp "${HERE}/fv_tlp_tx.sby" "${B}/"
    if [ -n "$1" ]; then
        # the old tlp_tx had no app_p_in, app_np_in, np_in, np_take, np_cpl:
        # ports it ignores; nor fc_nph and rd_drop: 0. Its beat to the DLL
        # (tx, tx_half, tx_ready) goes onto axis_if, as today's
        git -C "${RTL}" show "$1:2.rtl/5.tlp/tlp_tx.sv" |
            sed -e 's|^\(    output logic           app_tx_ready,\)$|\1\n    input  logic           app_p_in, app_np_in, np_in, np_take, np_cpl,\n    output logic     [7:0] fc_nph,\n    output logic           rd_drop,|' \
                -e 's|^    output tl_beat_t       tx, .*$|    axis_if.master         m_axis_tlp,|' \
                -e '/^    output logic           tx_half,$/d' \
                -e '/^    input  logic           tx_ready, .*$/d' \
                -e '0,/^);$/s||);\n  struct packed {logic valid; logic first; logic last; logic [63:0] data;} tx;\n  logic tx_half, tx_ready;\n  assign tx_ready = m_axis_tlp.tready;\n  assign m_axis_tlp.tvalid = tx.valid;\n  assign m_axis_tlp.tlast = tx.last;\n  assign m_axis_tlp.tkeep = half_to_keep(tx_half);\n  assign m_axis_tlp.tdata = wire_byte_swap(tx.data);\n  assign m_axis_tlp.tuser = '"'0"';|' \
                -e "s|^endmodule|  assign fc_nph = '0;\n  assign rd_drop = 1'b0;\nendmodule|" > "${B}/src/tlp_tx.sv"
    fi
}

fails=0
i=0
while [ $i -lt ${#tasks[@]} ]; do
    t=${tasks[$i]}
    rev=""
    if [ "$t" = old ]; then
        rev=2d63b41
        if [ $((i + 1)) -lt ${#tasks[@]} ] && git -C "${RTL}" rev-parse -q --verify "${tasks[$((i + 1))]}^{commit}" > /dev/null; then
            i=$((i + 1))
            rev=${tasks[$i]}
        fi
    fi
    B="${BUILD}/$t"
    prepare "$rev"
    ( cd "${B}" && sby -f fv_tlp_tx.sby "$t" > /dev/null 2>&1 ) || true
    st=$(grep -a -o 'DONE ([A-Z]*' "${B}/fv_tlp_tx_$t/logfile.txt" | tail -1 | cut -d'(' -f2)
    if [ "$t" = old ]; then
        if [ "$st" = FAIL ]; then
            echo "formal old ($rev): FAIL, as it must: $(grep -a -m1 'Assert failed in\|assert.*failed' "${B}/fv_tlp_tx_$t/logfile.txt" | sed 's/.*summary: *//')"
        else
            echo "formal old ($rev): ${st:-no result}, but it must fail"; fails=$((fails + 1))
        fi
    elif [ "$st" = PASS ]; then
        echo "formal $t: PASS (bmc: no failure in $(awk -v t="$t:" '$1 == t && $2 == "depth" {print $3}' "${HERE}/fv_tlp_tx.sby") steps)"
    else
        echo "formal $t: ${st:-no result}: ${B}/fv_tlp_tx_$t/logfile.txt"; fails=$((fails + 1))
    fi
    i=$((i + 1))
done
[ $fails -eq 0 ] && echo "TEST PASSED" || { echo "TEST FAILED"; exit 1; }

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 17, 2026
# -----------------------------------------------------------------------------
