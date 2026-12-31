#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   The endpoint bitstream for the Artix-7 RC tests
#   usage: [SPI=1] [CI=n] bash build-ep.sh [seed] [bitstream]
#==========================================================================

set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SEED=${1:-3}
BIT=$(realpath -m "${2:-ep.bit}")

COPY=$(bash "$HERE/../../5.sim/top-copy.sh" rc-interop PLUS_BAR2_BURSTPIO=1 PLUS_DMA=1 PLUS_DMA_TEST=1 \
    PHY_PLL_CI="5'd${CI:-4}" PLUS_DMA_SPI=${SPI:-0})
export SYNTH_WORK=$COPY/synth SEED
export PNR_OPTS="${PNR_OPTS:---placer static --router router2} --freq 31.25"
bash "$COPY/4.build/hw_build/run-synth.sh"
if [ "${SPI:-0}" = 1 ] && ! grep -q CC_TOBUF "$SYNTH_WORK/stat.txt"; then
  echo "build-ep: synthesis dropped the tap (no CC_TOBUF in $SYNTH_WORK/stat.txt)"
  exit 1
fi
bash "$COPY/4.build/hw_build/run-pnr.sh"

[ -x "$HOME/opt/nextpnr-gatemate/bin/gmpack" ] && GMPACK=${GMPACK:-$HOME/opt/nextpnr-gatemate/bin/gmpack}
"${GMPACK:-gmpack}" --reset "$SYNTH_WORK/top.txt" "$BIT"
echo "build-ep: $BIT"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 23, 2026
# -----------------------------------------------------------------------------
