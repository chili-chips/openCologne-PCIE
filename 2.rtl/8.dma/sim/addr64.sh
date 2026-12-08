# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   For the DMA benches' --addr64, sourced in the build directory after
#   sources.f is rendered: a copy of top_pkg.sv there with PLUS_DMA_ADDR64 =
#   1 (64-bit DMA addresses), in sources.f instead of the original.
#   Needs RTL (2.rtl) and BUILD (the build directory).
#==========================================================================

sed "s/\(localparam bit PLUS_DMA_ADDR64 = \)[^;]*;/\11'b1;/" "${RTL}/top_pkg.sv" > top_pkg.sv
grep -q "localparam bit PLUS_DMA_ADDR64 = 1'b1;" top_pkg.sv || { echo "addr64.sh: no PLUS_DMA_ADDR64 in top_pkg"; exit 1; }
sed -i "s|^${RTL}/top_pkg.sv\$|${BUILD}/top_pkg.sv|" sources.f
grep -q "^${BUILD}/top_pkg.sv\$" sources.f || { echo "addr64.sh: top_pkg.sv not in sources.f"; exit 1; }

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 8, 2026
# -----------------------------------------------------------------------------
