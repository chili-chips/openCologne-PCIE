#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   A copy of this checkout with other top_pkg options, for the runs of a
#   design variant (PLUS_DMA 1, PLUS_EDUBOS5 0): in ~/.cache, one per checkout,
#   name and options, brought up to date at each call. Prints its path.
#
#   Usage: bash top-copy.sh <name> OPTION=value ...
#            e.g. bash top-copy.sh perf PLUS_DMA=1'b1
#==========================================================================

set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
NAME=$1
shift
COPY=$HOME/.cache/opencologne-pcie/$NAME-$(echo "$HERE $*" | sha1sum | cut -c1-8)
mkdir -p "$COPY"
rsync -a --delete --exclude .git --exclude obj --exclude /0.doc --exclude /1.pcb "$HERE/../" "$COPY/"
for o in "$@"; do
    sed -i "s/\(localparam bit ${o%%=*} = \)[^;]*;/\1${o#*=};/" "$COPY/2.rtl/top_pkg.sv"
    grep -q "localparam bit ${o%%=*} = ${o#*=};" "$COPY/2.rtl/top_pkg.sv" || { echo "top_pkg: ${o%%=*} not found" >&2; exit 1; }
done
echo "$COPY"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 7, 2026
# -----------------------------------------------------------------------------
