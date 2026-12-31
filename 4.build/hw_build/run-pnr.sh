#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Place and route of top for the GateMate (CCGM1A1), then the bitstream: the
#   steps after run-synth.sh in the flow of 4.build/README.md. nextpnr-himbaechel
#   takes the netlist, the pins and the clocks of the board, and gmpack (Project
#   Peppercorn) writes the bitstream. BOARD picks them:
#     m2   (default) top.M2.ccf, top.M2.sdc: the Intergalaktik ULX5M-M2 card (v002),
#          the board the RTL runs on (Goran Mahovlic's pinout, 25 MHz CLK0)
#     pcie top.PCIE.ccf, top.PCIE.sdc: the Intergalaktik ULX5-PCIe-1x card, with
#          the host REFCLK routed to the SerDes
#     gs   top.GS.ccf, top.GS.sdc: the Intergalaktik ULX5M-GS module (v005), in a
#          carrier with a card edge; its board setup is printed before and after
#     evb  top.EVB.ccf, top.EVB.sdc: a mock on the GateMate A1 EVB
#
#   usage:  bash run-synth.sh && bash run-pnr.sh
#           BOARD=evb bash run-pnr.sh
#
#   nextpnr: ~/opt/nextpnr-gatemate if it is there (the version and how to build
#   it: 4.build/README.md, "nextpnr"), else nextpnr-himbaechel and gmpack on PATH.
#   NEXTPNR and GMPACK override both, SEED the placer seed (default 1).
#   SPEED_MODE the core supply the timing assumes: speed (default, VDD 1.1 V),
#   economy (1.0 V) or lowpower (0.9 V). It must match the board's VDD: see
#   4.build/README.md, "Core voltage".
#   PNR_OPTS the placer and router; it replaces the default "--placer static
#   --router router2" (about 5 min a seed; Goran Mahovlic's flow).
#   The work directory is SYNTH_WORK, as for run-synth.sh (default
#   ~/.cache/opencologne-pcie/synth); it gets:
#     top.txt       the placed and routed design
#     top.bit       the bitstream
#     report.json   timing and utilization
#     nextpnr.log   the full log
#==========================================================================

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PNR_HOME=$HOME/opt/nextpnr-gatemate/bin
[ -x "$PNR_HOME/nextpnr-himbaechel" ] && NEXTPNR=${NEXTPNR:-$PNR_HOME/nextpnr-himbaechel}
[ -x "$PNR_HOME/gmpack" ] && GMPACK=${GMPACK:-$PNR_HOME/gmpack}
NEXTPNR=${NEXTPNR:-nextpnr-himbaechel}
GMPACK=${GMPACK:-gmpack}
SEED=${SEED:-1}
PNR_OPTS=${PNR_OPTS:---placer static --router router2}
W=${SYNTH_WORK:-$HOME/.cache/opencologne-pcie/synth}
BOARD=${BOARD:-m2}
SPEED_MODE=${SPEED_MODE:-speed}

case "$SPEED_MODE" in
  lowpower) MODE_N=1 ;;
  economy)  MODE_N=2 ;;
  speed)    MODE_N=3 ;;
  *)        echo "run-pnr: SPEED_MODE must be lowpower, economy or speed (got \"$SPEED_MODE\")" >&2; exit 2 ;;
esac

case "$BOARD" in
  evb) CCF=top.EVB.ccf; SDC=top.EVB.sdc ;;
  m2)  CCF=top.M2.ccf;  SDC=top.M2.sdc ;;
  pcie) CCF=top.PCIE.ccf; SDC=top.PCIE.sdc ;;
  gs)  CCF=top.GS.ccf;  SDC=top.GS.sdc ;;
  *)   echo "run-pnr: BOARD must be evb, m2, pcie or gs (got \"$BOARD\")" >&2; exit 2 ;;
esac

for t in "$NEXTPNR" "$GMPACK"; do
  command -v "$t" >/dev/null || { echo "run-pnr: $t not found" >&2; exit 2; }
done
[ -f "$W/top.json" ] || { echo "run-pnr: no $W/top.json, run run-synth.sh first" >&2; exit 2; }

# A board with caveats lists them in its .ccf, under "Board setup": print them
# before P&R and again next to the result, so they are not scrolled away.
board_setup() {
  local notes
  notes=$(sed -n '/^#   Board setup/,/^#====/p' "$HERE/$CCF" | sed -n 's/^#   - /  - /p')
  [ -n "$notes" ] && printf 'run-pnr: %s board setup:\n%s\n' "$BOARD" "$notes"
  return 0
}

cd "$W"
echo "run-pnr: BOARD=$BOARD, SPEED_MODE=$SPEED_MODE, $CCF, $SDC, $("$NEXTPNR" --version 2>&1 | grep -o 'Version [^)]*')"
board_setup
# shellcheck disable=SC2086  # PNR_OPTS is several options
"$NEXTPNR" --device CCGM1A1 --json top.json --vopt ccf="$HERE/$CCF" --sdc "$HERE/$SDC" \
  --vopt out=top.txt --vopt fpga_mode=$MODE_N $PNR_OPTS --seed "$SEED" --report report.json -l nextpnr.log >/dev/null 2>&1
rc=$?
if [ $rc -ne 0 ]; then
  echo "run-pnr: nextpnr failed, see $W/nextpnr.log" >&2
  grep -E 'ERROR' nextpnr.log | head -20 >&2
  exit $rc
fi
# A clock on a net name the netlist lacks is not timed at all: stop
if grep -q 'matched no objects' nextpnr.log; then
  echo "run-pnr: a constraint of $SDC names nothing in the netlist, so its clock was not timed:" >&2
  grep 'matched no objects' nextpnr.log >&2
  exit 1
fi
grep -E 'Max frequency for clock|Device utilisation' -A0 nextpnr.log | sed 's/^Info: //'
"$GMPACK" --reset top.txt top.bit || { echo "run-pnr: gmpack failed" >&2; exit 1; }
board_setup
echo "run-pnr: done, $W/top.bit"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 28, 2026
# -----------------------------------------------------------------------------
