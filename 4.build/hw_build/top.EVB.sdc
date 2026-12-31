# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Clocks of top for nextpnr-himbaechel (run-pnr.sh). The 10 MHz board clock is
#   clk_aon in clk_rst_gen.sv (reset sequencing); everything from the MAC up to
#   the SOC runs on PCLK, the SerDes PLL clock, 31.25 MHz at Gen1.
#==========================================================================

create_clock -period 100 [get_ports clk_brd]
# PCLK, 31.25 MHz: top's pclk, kept by name in top.sv
create_clock -period 32 [get_nets pclk]

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 28, 2026
# -----------------------------------------------------------------------------
