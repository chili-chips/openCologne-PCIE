#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Formal equivalence check of the whole design (top: PHY wrapper, MAC, DLL,
#   TL, SOC, CPU, CSR) between two versions of the RTL, with Yosys
#   (read_slang), chip view (SYNTHESIS defined). Use it to prove that a cleanup
#   does not change behaviour, or that an option changes nothing when it is off.
#   About a minute when nothing changed.
#
#   usage:  bash run-leq.sh --ref [revision] [OPTION=value ...]
#             the working tree against a git revision (default HEAD), the options
#             of top_pkg set to the same value in both, e.g. after work on the DMA:
#             bash run-leq.sh --ref HEAD PLUS_DMA=0
#           bash run-leq.sh <gold 2.rtl> <gate 2.rtl> [sed script]
#           LEQ_EXTRA=<file> bash run-leq.sh ... Yosys commands run after equiv_make,
#                                                e.g. equiv_add for registers that
#                                                were regrouped into a struct
#                                                (gold: name_gold, gate: name_gate):
#             cd eq
#             equiv_add -try \u_x.ng_cur_state_gold \u_x.ng_q_gate[12]
#             cd ..
#     <gold 2.rtl>, <gate 2.rtl>  copies of 2.rtl, e.g.
#                                 cp -r 2.rtl /tmp/gold   (before the change)
#     [sed script]                renames gold objects to their gate names, for a
#                                 change that moves logic between modules, e.g.
#                                 's|^u_pcie_top\.u_core\.u_x\.|u_pcie_top.u_core.|'
#           LEQ_MAP=<sed script> bash run-leq.sh --ref ...  the same with --ref
#
#   Each tree is listed by its own file lists (2.rtl/top.filelist); with --ref,
#   by the gold revision's own sources.sh. GOLD_SOURCES=<sources.sh> lists a
#   gold tree from before the file lists (no top.filelist) with the sources.sh
#   of its time (default: this one, for both), e.g.
#     git show <rev>:4.build/hw_build/sources.sh > /tmp/gold-sources.sh
#   Both versions use the same generated CSR (4.build/csr_build/generated-files,
#   linked beside each tree, where top.filelist names it) and the same
#   firmware.hex (4.build/sw_build) for the RAM contents.
#
#   The GateMate primitives (CC_SERDES, CC_USR_RSTN, CC_BUFG, CC_FIFO_40K) are
#   black boxes: equiv_make pairs each with its namesake in the other version,
#   their inputs are compared, their outputs are shared free inputs, which
#   equiv_induct -ignore-unknown-cells leaves out of its model (yosys#6620).
#   hierarchy -check makes any other module with no definition an error: a
#   file missing from a list would otherwise pass as an unknown cell, ignored
#   on both sides. The RAMs are turned into ports (expose -evert): their inputs
#   are compared, their outputs are shared free inputs (as memory cells, the
#   gold's and the gate's of one name stop equiv_make on a Yosys assertion,
#   memids_pool). The RAMs' sizes, port modes and initial contents, and the
#   FIFOs' parameters, are compared as text. With --ref, the SerDes wrapper (a submodule) is
#   the working tree's in both. equiv_induct starts from any state, so logic
#   that is only constant after reset shows up as unproven and needs a look by
#   hand.
#
#   Needs Yosys with read_slang: built in (openXC7 v1.0.0), else the plugin, loaded
#   with "-m slang"; point YOSYS_ARGS at another one, e.g.
#   YOSYS_ARGS="-m ~/opt/src/sv-elab-main/build/slang.so".
#   YOSYS and YOSYS_CONFIG override the commands.
#==========================================================================

set -e
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/sources.sh"
# the work directory (and the --ref copies) go when the run passes; when it
# fails or is stopped, they stay and their paths are printed
LEQ_PASSED=0; W=""; V=""
leq_leave() {
  if [ $LEQ_PASSED = 1 ]; then rm -rf ${W:+"$W"} ${V:+"$V"}
  elif [ -n "$W$V" ]; then echo "run-leq: work directory kept: $W${V:+ (--ref copies: $V)}"; fi
}
trap leq_leave EXIT
trap 'echo; echo "run-leq: stopped"; exit 130' INT TERM
if [ "${1:-}" = --ref ]; then
  shift
  REF=HEAD
  case "${1:-}" in ""|*=*) ;; *) REF=$1; shift ;; esac
  REPO=$(cd "$HERE/../.." && pwd)
  V=$(mktemp -d)
  mkdir "$V/gold" "$V/gate"
  # sources.sh, and the renderer it reads the lists with when REF has one
  SRC_SH=4.build/hw_build/sources.sh
  git -C "$REPO" cat-file -e "$REF:4.build/hw_build/filelist.sh" 2>/dev/null && SRC_SH="$SRC_SH 4.build/hw_build/filelist.sh"
  git -C "$REPO" archive "$REF" 2.rtl $SRC_SH | tar -x -C "$V/gold"
  cp -r "$REPO/2.rtl" "$V/gate/2.rtl"
  rm -rf "$V/gold/2.rtl/1.phy/2.openSERDES_BFM"
  cp -r "$REPO/2.rtl/1.phy/2.openSERDES_BFM" "$V/gold/2.rtl/1.phy/"
  for o in "$@"; do
    for f in "$V/gold/2.rtl/top_pkg.sv" "$V/gate/2.rtl/top_pkg.sv"; do
      grep -q "localparam .* ${o%%=*} = " "$f" || { echo "run-leq: no option ${o%%=*} in $f" >&2; exit 2; }
      sed -i "s/\(localparam .* ${o%%=*} = \)[^;]*;/\1${o#*=};/" "$f"
    done
  done
  GOLD_SOURCES=${GOLD_SOURCES:-$V/gold/4.build/hw_build/sources.sh}
  echo "working tree against $(git -C "$REPO" rev-parse --short "$REF") $*"
  set -- "$V/gold/2.rtl" "$V/gate/2.rtl"
fi
GOLD=$(cd "$1" && pwd); GATE=$(cd "$2" && pwd); MAP=${3:-${LEQ_MAP:-}}
CSR=$(cd "$HERE/../csr_build/generated-files" && pwd)
TOP=top
YOSYS=${YOSYS:-yosys}
YOSYS_CONFIG=${YOSYS_CONFIG:-yosys-config}
if [ -z "${YOSYS_ARGS+set}" ]; then  # as run-lint.sh
  if "$YOSYS" -p 'help read_slang' 2>/dev/null | grep -q 'read_slang \['; then
    YOSYS_ARGS=""
  else
    YOSYS_ARGS="-m slang"
  fi
fi
W=$(mktemp -d); cd "$W"
cp "$HERE/../sw_build/firmware.hex" .

# GateMate primitives as blackboxes (gatemate_bb, sources.sh)
gatemate_bb "$("$YOSYS_CONFIG" --datdir)" > bb.v

# Each tree as gold/2.rtl and gate/2.rtl (links), with the same generated CSR
# beside it, where top.filelist names it (4.build/csr_build/generated-files)
for t in gold gate; do
  mkdir -p "$t/4.build/csr_build"
  ln -s "$CSR" "$t/4.build/csr_build/generated-files"
done
ln -s "$GOLD" gold/2.rtl
ln -s "$GATE" gate/2.rtl

files() {  # $1 = 2.rtl dir, $2 = the sources.sh that lists it
  local f
  if [ -f "$1/top.filelist" ]; then
    f=$(. "$2"; design_rtl "$1" | tr '\n' ' ')
  else  # a tree from before the file lists: its sources.sh names the files
    f=$(. "$2"; design_rtl "$1" "$CSR" | tr '\n' ' ')
  fi
  [ -n "$f" ] || { echo "run-leq: no files for $1" >&2; exit 2; }
  echo bb.v $f
}
GOLD_SRC=${GOLD_SOURCES:-$HERE/sources.sh}
PREP="hierarchy -check -top $TOP; proc; flatten; opt_clean; memory_dff; memory_collect; async2sync"
# the RAMs' parameters, then the RAMs to ports; memory_map: Yosys's own small
# ROMs, which expose leaves in
RAMS='dump -o %s.rams t:$mem_v2 t:CC_FIFO_40K; expose -evert t:$mem_v2; memory_map; opt_clean; rename '"$TOP %s; design -stash %s"

REN=""
if [ -n "$MAP" ]; then   # rename gold objects to their gate names (skip names the gold already has)
  cat > names.ys <<EOF
read_slang -D SYNTHESIS --top $TOP $(files $W/gold/2.rtl $GOLD_SRC)
$PREP
tee -q -o names.txt select -list $TOP/w:* $TOP/c:*
EOF
  "$YOSYS" $YOSYS_ARGS -q names.ys >/dev/null
  sed "s|^$TOP/||" names.txt | sed -n "h; $MAP; G; s/\n/ /; p" |
    awk 'NR==FNR {have[$1]=1; next} $1!=$2 && substr($2,1,1)!="$" && !($1 in have) {print "rename \\" $2 " \\" $1}' \
        <(sed "s|^$TOP/||" names.txt) - > ren.ys
  echo "renamed: $(wc -l < ren.ys)"
  REN="cd $TOP; script ren.ys; cd .."
fi

EXTRA=""
[ -n "${LEQ_EXTRA:-}" ] && EXTRA="script $(cd "$(dirname "$LEQ_EXTRA")" && pwd)/$(basename "$LEQ_EXTRA")"

eq_run() {  # $1: equiv_struct, or nothing
  cat > eq.ys <<EOF
read_slang -D SYNTHESIS --top $TOP $(files $W/gold/2.rtl $GOLD_SRC)
$PREP
$REN
${RAMS//%s/gold}
read_slang -D SYNTHESIS --top $TOP $(files $W/gate/2.rtl $HERE/sources.sh)
$PREP
${RAMS//%s/gate}
design -copy-from gold -as gold gold
design -copy-from gate -as gate gate
equiv_make gold gate eq
hierarchy -top eq
$EXTRA
$1
equiv_simple -seq 3
equiv_induct -ignore-unknown-cells -seq 3
equiv_status
EOF
  rc=0
  "$YOSYS" $YOSYS_ARGS -q -l eq.log eq.ys >/dev/null || rc=$?
  grep -E "Found [0-9]+ .equiv|Of those cells|successfully proven|^ERROR" eq.log | tail -3
  grep "Unproven" eq.log | sed -E 's/.*: .([^ ]*)_gold.*/\1/; s/\[[0-9]+\]//g' | sort | uniq -c
  unproven=$(sed -nE 's/.*Of those cells [0-9]+ are proven and ([0-9]+) are unproven.*/\1/p' eq.log | tail -1)
}
# equiv_struct merges look-alike cells first, which is fast; but a rewrite (?:
# into if/else) can make it merge the wrong pair, and leave those unproven:
# then once more without it
eq_run "equiv_struct -icells"
if [ $rc -eq 0 ] && [ -n "$unproven" ] && [ "$unproven" -ne 0 ]; then
  echo "unproven with equiv_struct: again without it"
  eq_run ""
fi

# The RAMs by name (MEMID): size, port modes, initial contents; the hard FIFOs
# by cell name: their parameters. Yosys's own ROMs have no name; they are
# compared as logic
rams() {
  awk '$1 == "cell" {n = 0; id = ($2 == "\\CC_FIFO_40K") ? $3 : ""; next}
       $1 == "parameter" && $2 ~ /MEMID$/ {id = $3; next}
       $1 == "parameter" {p[n++] = $0}
       $1 == "end" {if (id != "" && id !~ /[$]/) for (k = 0; k < n; k++) print id, p[k]; n = 0}' "$1" | sort
}
ram_rc=0
if [ ! -s gold.rams ] || [ ! -s gate.rams ]; then  # Yosys did not get that far
  ram_rc=1
else
  # by plain name, the gold's renamed as its logic (MAP)
  plain='s/^"\\\\\([^"]*\)"/\1/'
  diff <(rams gold.rams | sed "$plain" | sed "${MAP:-}" | sort) <(rams gate.rams | sed "$plain" | sort) > rams.diff || ram_rc=1
fi
[ ! -s rams.diff ] || { echo "RAMs differ:"; cut -c1-150 rams.diff | head -8; }

# Pass only if Yosys got through equiv_status and proved every $equiv cell
unproven=$(sed -nE 's/.*Of those cells [0-9]+ are proven and ([0-9]+) are unproven.*/\1/p' eq.log | tail -1)
if [ $rc -ne 0 ] || [ $ram_rc -ne 0 ] || [ -z "$unproven" ] || [ "$unproven" -ne 0 ]; then
  echo "log: $W/eq.log"
  echo "LEQ: FAILED (yosys exit $rc, unproven: ${unproven:-no equiv_status result})"
  exit 1
fi
LEQ_PASSED=1
echo "LEQ: PASS"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 18, 2026
# -----------------------------------------------------------------------------
