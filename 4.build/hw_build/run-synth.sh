#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Synthesis of top for the GateMate (CCGM1A1): Yosys read_slang, then
#   synth_gatemate, the first step of the flow in 4.build/README.md. It writes
#   the netlist and the cell statistics; run-pnr.sh then places and routes
#   (nextpnr-himbaechel, the board's .ccf pins and .sdc timing) and runs gmpack.
#
#   usage:  bash run-synth.sh
#           SYNTH_LIST=1 bash run-synth.sh   print the files it reads (design_rtl,
#                                            sources.sh: 2.rtl/top.filelist and
#                                            the SerDes' synth.filelist) and stop
#
#   Needs Yosys with read_slang, built in or as a plugin. When YOSYS_ARGS is not
#   set, it is "" if the Yosys has read_slang, else "-m slang" (as run-lint.sh);
#   point it at another plugin, e.g. YOSYS_ARGS="-m ~/opt/src/sv-elab-main/build/slang.so".
#   YOSYS and YOSYS_CONFIG override the commands. The work directory is
#   SYNTH_WORK (default ~/.cache/opencologne-pcie/synth); it gets:
#     top.json   the netlist, for nextpnr-himbaechel
#     stat.txt   the cells used
#     yosys.log  the full log
#==========================================================================

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
. "$HERE/sources.sh"
YOSYS=${YOSYS:-yosys}
YOSYS_CONFIG=${YOSYS_CONFIG:-yosys-config}
if [ -z "${YOSYS_ARGS+set}" ]; then
  if "$YOSYS" -p 'help read_slang' 2>/dev/null | grep -q 'read_slang \['; then
    YOSYS_ARGS=""
  else
    YOSYS_ARGS="-m slang"
  fi
fi
W=${SYNTH_WORK:-$HOME/.cache/opencologne-pcie/synth}
mkdir -p "$W"

for t in "$YOSYS" "$YOSYS_CONFIG"; do
  command -v "$t" >/dev/null || { echo "run-synth: $t not found" >&2; exit 2; }
done

# GateMate primitives as blackboxes (gatemate_bb, sources.sh)
gatemate_bb "$("$YOSYS_CONFIG" --datdir)" > "$W/bb.v"

# the firmware is the RAM's initial content ($readmemh in soc_top)
cp "$REPO/4.build/sw_build/firmware.hex" "$W/"
SV=$(design_rtl "$REPO/2.rtl" | tr '\n' ' ')
[ -n "$SV" ] || { echo "run-synth: the file lists do not render (see above)" >&2; exit 2; }
# SYNTH_LIST=1: print the files Yosys reads, in order, and stop
if [ "${SYNTH_LIST:-0}" = 1 ]; then printf '%s\n' bb.v $SV; exit 0; fi

cd "$W"
"$YOSYS" $YOSYS_ARGS -l yosys.log -p "read_slang -D SYNTHESIS --top top bb.v $SV; \
    synth_gatemate -top top -luttree -nomx8; \
    tee -q -o stat.txt stat; write_json top.json" >/dev/null
rc=$?
if [ $rc -ne 0 ]; then
  echo "run-synth: failed, see $W/yosys.log" >&2
  grep -E 'error|ERROR' yosys.log | head -20 >&2
  exit $rc
fi
grep -E '^ +[0-9]+ +CC_' stat.txt
echo "run-synth: done, $W/top.json"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 18, 2026
# -----------------------------------------------------------------------------
