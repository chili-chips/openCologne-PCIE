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
#
#   GOLD_SOURCES=<sources.sh> lists the gold tree with an older sources.sh, for a
#   change that moves or renames files (default: this one, for both), e.g.
#     git show HEAD:4.build/hw_build/sources.sh > /tmp/gold-sources.sh
#   Both versions use the same generated CSR (4.build/csr_build/generated-files)
#   and the same firmware.hex (4.build/sw_build) for the RAM contents.
#
#   The GateMate primitives (CC_SERDES, CC_USR_RSTN, CC_BUFG) and the RAMs are
#   black boxes turned into ports (expose -evert): their inputs are compared,
#   their outputs are shared free inputs. The RAMs' sizes, port modes and initial
#   contents are compared as text. With --ref, the SerDes wrapper (a submodule) is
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
if [ "${1:-}" = --ref ]; then
  shift
  REF=HEAD
  case "${1:-}" in ""|*=*) ;; *) REF=$1; shift ;; esac
  REPO=$(cd "$HERE/../.." && pwd)
  V=$(mktemp -d)
  trap 'rm -rf "$V"' EXIT
  mkdir "$V/gold"
  git -C "$REPO" archive "$REF" 2.rtl 4.build/hw_build/sources.sh | tar -x -C "$V/gold"
  cp -r "$REPO/2.rtl" "$V/gate"
  rm -rf "$V/gold/2.rtl/1.phy/2.openSERDES_BFM"
  cp -r "$REPO/2.rtl/1.phy/2.openSERDES_BFM" "$V/gold/2.rtl/1.phy/"
  for o in "$@"; do
    for f in "$V/gold/2.rtl/top_pkg.sv" "$V/gate/top_pkg.sv"; do
      grep -q "localparam .* ${o%%=*} = " "$f" || { echo "run-leq: no option ${o%%=*} in $f" >&2; exit 2; }
      sed -i "s/\(localparam .* ${o%%=*} = \)[^;]*;/\1${o#*=};/" "$f"
    done
  done
  GOLD_SOURCES=${GOLD_SOURCES:-$V/gold/4.build/hw_build/sources.sh}
  echo "working tree against $(git -C "$REPO" rev-parse --short "$REF") $*"
  set -- "$V/gold/2.rtl" "$V/gate"
fi
GOLD=$(cd "$1" && pwd); GATE=$(cd "$2" && pwd); MAP=${3:-}
CSR=$HERE/../csr_build/generated-files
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

# GateMate primitives: the Yosys blackboxes, plus CC_BUFG, which Yosys has
# only as a simulation model
{ cat "$("$YOSYS_CONFIG" --datdir)/gatemate/cells_bb.v"
  printf '(* blackbox *)\nmodule CC_BUFG (input I, output O);\nendmodule\n'
} > bb.v

files() {  # $1 = 2.rtl dir, $2 = the sources.sh that lists it
  echo bb.v $(. "$2"; design_rtl "$1" "$CSR" | tr '\n' ' ')
}
GOLD_SRC=${GOLD_SOURCES:-$HERE/sources.sh}
BB='t:CC_SERDES t:CC_USR_RSTN t:CC_BUFG t:$mem_v2'
PREP="hierarchy -top $TOP; proc; flatten; opt_clean; memory_dff; memory_collect; async2sync"
# the RAMs' parameters, then the RAMs to ports; memory_map: Yosys's own small
# ROMs, which expose leaves in
RAMS='dump -o %s.rams t:$mem_v2; expose -evert '"$BB; memory_map; opt_clean; rename $TOP %s; design -stash %s"

REN=""
if [ -n "$MAP" ]; then   # rename gold objects to their gate names (skip names the gold already has)
  cat > names.ys <<EOF
read_slang -D SYNTHESIS --top $TOP $(files $GOLD $GOLD_SRC)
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

cat > eq.ys <<EOF
read_slang -D SYNTHESIS --top $TOP $(files $GOLD $GOLD_SRC)
$PREP
$REN
${RAMS//%s/gold}
read_slang -D SYNTHESIS --top $TOP $(files $GATE $HERE/sources.sh)
$PREP
${RAMS//%s/gate}
design -copy-from gold -as gold gold
design -copy-from gate -as gate gate
equiv_make gold gate eq
hierarchy -top eq
$EXTRA
equiv_struct -icells
equiv_simple -seq 3
equiv_induct -seq 3
equiv_status
EOF
rc=0
"$YOSYS" $YOSYS_ARGS -q -l eq.log eq.ys >/dev/null || rc=$?
grep -E "Found [0-9]+ .equiv|Of those cells|successfully proven|^ERROR" eq.log | tail -3
grep "Unproven" eq.log | sed -E 's/.*: .([^ ]*)_gold.*/\1/; s/\[[0-9]+\]//g' | sort | uniq -c
echo "log: $W/eq.log"

# The RAMs by name (MEMID): size, port modes, initial contents. Yosys's own
# ROMs have no name; they are compared as logic
rams() {
  awk '$1 == "cell" {n = 0; id = ""; next}
       $1 == "parameter" && $2 ~ /MEMID$/ {id = $3; next}
       $1 == "parameter" {p[n++] = $0}
       $1 == "end" {if (id != "" && id !~ /[$]/) for (k = 0; k < n; k++) print id, p[k]; n = 0}' "$1" | sort
}
ram_rc=0
if [ ! -s gold.rams ] || [ ! -s gate.rams ]; then  # Yosys did not get that far
  ram_rc=1
else
  diff <(rams gold.rams) <(rams gate.rams) > rams.diff || ram_rc=1
fi
[ ! -s rams.diff ] || { echo "RAMs differ:"; cut -c1-150 rams.diff | head -8; }

# Pass only if Yosys got through equiv_status and proved every $equiv cell
unproven=$(sed -nE 's/.*Of those cells [0-9]+ are proven and ([0-9]+) are unproven.*/\1/p' eq.log | tail -1)
if [ $rc -ne 0 ] || [ $ram_rc -ne 0 ] || [ -z "$unproven" ] || [ "$unproven" -ne 0 ]; then
  echo "LEQ: FAILED (yosys exit $rc, unproven: ${unproven:-no equiv_status result})"
  exit 1
fi
echo "LEQ: PASS"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 18, 2026
# -----------------------------------------------------------------------------
