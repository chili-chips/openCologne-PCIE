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
        # ports it ignores; nor fc_nph, rd_drop and wr_drop: 0. Its beat to the DLL
        # (tx, tx_half, tx_ready) and its two sources (int_src, app_head)
        # go onto axis_if, as today's: the glue below, after its ports
        cat > "${B}/old_glue.sv" <<'EOF'
  struct packed {logic valid; logic first; logic last; logic [63:0] data;} tx;
  logic tx_half, tx_ready;
  assign tx_ready = m_axis_tlp.tready;
  assign m_axis_tlp.tvalid = tx.valid;
  assign m_axis_tlp.tlast = tx.last;
  assign m_axis_tlp.tkeep = half_to_keep(tx_half);
  assign m_axis_tlp.tdata = wire_byte_swap(tx.data);
  assign m_axis_tlp.tuser = '0;
  struct packed {
    logic valid; logic first; logic last; logic half;
    fc_class_e fc_class; fc_data_t data_credits; logic [63:0] data;
  } int_src;
  tl_src_user_t int_user;
  logic int_ready;
  assign int_user = tl_src_user_t'(s_axis_int.tuser);
  assign int_src = '{valid: s_axis_int.tvalid, first: int_user.first, last: s_axis_int.tlast,
                     half: int_user.half, fc_class: int_user.fc_class,
                     data_credits: int_user.data_credits, data: s_axis_int.tdata};
  assign s_axis_int.tready = int_ready;
  struct packed {
    logic dma; fc_class_e fc_class; logic req; logic half; logic [8:0] credits;
    logic first; logic last; logic [63:0] data;
  } app_head;  // today's tl_txq_t, flat
  logic app_valid, app_tx_ready;
  assign app_valid = s_axis_app.tvalid;
  assign app_head = {s_axis_app.tuser, s_axis_app.tlast, s_axis_app.tdata};
  assign s_axis_app.tready = app_tx_ready;
EOF
        git -C "${RTL}" show "$1:2.rtl/5.tlp/tlp_tx.sv" |
            sed -e 's|^    input  tl_src_t        int_src, .*$|    axis_if.slave          s_axis_int,|' \
                -e '/^    output logic           int_ready,$/d' \
                -e '/^    input  logic           app_valid, .*$/d' \
                -e '/^    input  tl_txq_t        app_head, .*$/d' \
                -e 's|^    output logic           app_tx_ready,$|    axis_if.slave          s_axis_app,\n    input  logic           app_p_in, app_np_in, np_in, np_take, np_cpl,\n    output logic     [7:0] fc_nph,\n    output logic           rd_drop,\n    output tx_src_t        wr_drop,|' \
                -e 's|^    output tl_beat_t       tx, .*$|    axis_if.master         m_axis_tlp,|' \
                -e '/^    output logic           tx_half,$/d' \
                -e '/^    input  logic           tx_ready, .*$/d' \
                -e '0,/^);$/{/^);$/r '"${B}/old_glue.sv" -e '}' \
                -e "s|^endmodule|  assign fc_nph = '0;\n  assign rd_drop = 1'b0;\n  assign wr_drop = '0;\nendmodule|" > "${B}/src/tlp_tx.sv"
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
