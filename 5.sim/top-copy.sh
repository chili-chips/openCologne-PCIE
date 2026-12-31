#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   A copy of this checkout with other top_pkg options, for the runs of a
#   design variant (e.g. the full build: PLUS_EDUBOS5, PLUS_BAR2_BURSTPIO and
#   PLUS_DMA 1): in ~/.cache, one per checkout, name and options, brought up
#   to date at each call. Prints its path.
#
#   Usage: bash top-copy.sh <name> OPTION=value ...   (a bit: 0 or 1, or 1'b0, 1'b1;
#                                                      an int: a number;
#                                                      a vector: a literal, 5'd11)
#            e.g. bash top-copy.sh perf PLUS_DMA=1
#==========================================================================

set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
NAME=$1
shift
COPY=$HOME/.cache/opencologne-pcie/$NAME-$(echo "$HERE $*" | sha1sum | cut -c1-8)
mkdir -p "$COPY"
rsync -a --delete --exclude .git --exclude obj --exclude /0.doc --exclude /1.pcb "$HERE/../" "$COPY/"
for o in "$@"; do
    t=bit
    grep -q "localparam int ${o%%=*} = " "$COPY/2.rtl/top_pkg.sv" && t=int
    grep -q "localparam logic \[[0-9:]*\] ${o%%=*}  *= " "$COPY/2.rtl/top_pkg.sv" && t='logic \[[0-9:]*\]'
    [ "$t" != bit ] || case $o in *=0|*=1) o="${o%=*}=1'b${o##*=}";; esac
    sed -i "s/\(localparam $t ${o%%=*}  *= \)[^;]*;/\1${o#*=};/" "$COPY/2.rtl/top_pkg.sv"
    grep -q "localparam $t ${o%%=*}  *= ${o#*=};" "$COPY/2.rtl/top_pkg.sv" || { echo "top_pkg: ${o%%=*} not found" >&2; exit 1; }
done
echo "$COPY"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 7, 2026
# -----------------------------------------------------------------------------
