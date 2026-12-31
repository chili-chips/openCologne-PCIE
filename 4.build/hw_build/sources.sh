# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   The RTL file lists, one place for run-lint.sh, run-format.sh, run-leq.sh,
#   run-synth.sh and LintCrux. They read 2.rtl/top.filelist and its sub-lists,
#   rendered by filelist.sh beside this file. Source it, then call a function
#   with the 2.rtl directory; a relative one gives paths relative to the
#   current folder, an absolute one absolute paths. One path a line:
#
#     design_rtl <2.rtl> [sim]
#                             every file of top, in compile order (top.filelist:
#                             layer by layer, packages and interfaces first in
#                             each; the generated CSRs from
#                             4.build/csr_build/generated-files beside 2.rtl),
#                             then the SerDes, ccfpga_serdes, from the
#                             openSERDES_BFM submodule: synth.filelist
#                             (ccfpga_serdes.SYNTH.sv, CC_SERDES) for the chip;
#                             with "sim", bfm.filelist (the opensource BFM)
#     compat_rtl <2.rtl>      trn_compat, which is not under top
#                             (5.tlp/trn_compat.filelist)
#     own_rtl <2.rtl>         our own RTL, what run-format.sh formats: the files
#                             of top but eduBOS5 (a copy) and the
#                             generated CSRs, then trn_compat
#==========================================================================

FILELIST_SH=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/filelist.sh
SERDES_MODEL=1.phy/2.openSERDES_BFM/1.gatemate/1.model

# render the lists $2... of the 2.rtl directory $1, relative to the current
# folder when $1 is relative. A list that does not render: filelist.sh's
# error on stderr, exit status 1
render_rtl() {
  local r=$1 out
  shift
  out=$(bash "$FILELIST_SH" "$@") || return 1
  case $r in
    /*) echo "$out" ;;
    *) echo "$out" | sed "s#^$PWD/##" ;;
  esac
}

design_rtl() {
  local r=$1
  if [ "${2:-}" = sim ]; then
    render_rtl "$r" "$r/top.filelist" "$r/$SERDES_MODEL/bfm.filelist"
  else
    render_rtl "$r" "$r/top.filelist" "$r/$SERDES_MODEL/synth.filelist"
  fi
}

# litepcie_gatemate, the EP for LiteX
litex_rtl() {
  render_rtl "$1" "$1/litepcie_gatemate.filelist" "$1/$SERDES_MODEL/synth.filelist"
}

compat_rtl() {
  render_rtl "$1" "$1/5.tlp/trn_compat.filelist"
}

own_rtl() {
  local r=$1 top litex
  top=$(render_rtl "$r" "$r/top.filelist") || return 1
  litex=$(render_rtl "$r" "$r/litepcie_gatemate.filelist") || return 1
  # top's sources, then the LiteX wrapper's: each file once
  printf '%s\n%s\n' "$top" "$litex" | grep -v -E '/CPU\.eduBOS5/|/csr_build/generated-files/' |
    awk '!seen[$0]++'
  compat_rtl "$r"
}

# GateMate primitives for read_slang, as blackboxes: Yosys's (Cologne Chip's)
# cells_bb.v, plus those Yosys has only as simulation models in cells_sim.v,
# CC_BUFG, CC_FIFO_40K, CC_IBUF and CC_TOBUF (ports and parameters);
# synth_gatemate maps them to the real cells.   usage: gatemate_bb <yosys datdir>
gatemate_bb() {
  cat "$1/gatemate/cells_bb.v"
  printf '(* blackbox *)\nmodule CC_BUFG (input I, output O);\nendmodule\n'
  printf '(* blackbox *)\n'
  sed -n '/^module CC_FIFO_40K/,/^\tinteger i, k;/p' "$1/gatemate/cells_sim.v" | sed '$d'
  printf 'endmodule\n'
  for c in CC_IBUF CC_TOBUF; do
    printf '(* blackbox *)\n'
    sed -n "/^module $c /,/^);/p" "$1/gatemate/cells_sim.v"
    printf 'endmodule\n'
  done
}

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 18, 2026
# -----------------------------------------------------------------------------
