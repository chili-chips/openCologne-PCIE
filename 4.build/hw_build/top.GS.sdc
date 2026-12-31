# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Clocks of top on the ULX5M-GS module (run-pnr.sh, BOARD=gs): as top.M2.sdc,
#   a 25 MHz board clock (Y1, CLK_25MHz). It is clk_aon in clk_rst_gen.sv,
#   which only times reset synchronizers, so its rate changes no behaviour.
#==========================================================================

create_clock -period 40 [get_ports clk_brd]
# PCLK, 31.25 MHz: top's pclk, kept by name in top.sv
create_clock -period 32 [get_nets pclk]

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 27, 2026
# -----------------------------------------------------------------------------
