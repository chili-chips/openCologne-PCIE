# SPDX-FileCopyrightText: 2025 Miodrag Milanovic <mmicko@gmail.com>
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-2-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Intergalaktik ULX5M-GS, v005: a CM4-format module (https://github.com/intergalaktik/ulx5m-gs).
#   Based on litex-boards' intergalaktik_ulx5m_gs.py; pins checked against the KiCad PCB. The LEDs
#   are active high on the PCB. PCIe as 4.build/hw_build/top.GS.ccf, whose "Board setup" applies:
#   a carrier with a PCIe card edge, X2 removed for the host's REFCLK, VDD_CORE set to 1.1 V.
#==========================================================================

from litex.build.generic_platform import *
from litex.build.colognechip.platform import CologneChipPlatform
from litex.build.openfpgaloader import OpenFPGALoader

# IOs

_io = [
    # Clk: CLK0, 25 MHz
    ("clk25", 0, Pins("IO_SB_A8"), Misc("SCHMITT_TRIGGER=true")),

    # PCIe: PERST# and CLKREQ# are not routed to the GateMate. BTN1 stands in for PERST#,
    # LED7 for CLKREQ# (held low)
    ("pcie_x1", 0,
        Subsignal("rst_n",    Pins("IO_EA_B4"), Misc("PULLUP=true")),
        Subsignal("clkreq_n", Pins("IO_SB_A3"), Misc("DRIVE=12")),
    ),

    # LEDs: LED0, LED1, active high
    ("user_led", 0, Pins("IO_SB_A0"), Misc("DRIVE=12")),
    ("user_led", 1, Pins("IO_SB_B0"), Misc("DRIVE=12")),

    # SDRAM: 32M x 16 (64 MB), IS42VM16320E
    ("sdram_clock", 0, Pins("IO_WC_A1"), Misc("SLEW=fast")),
    ("sdram", 0,
        Subsignal("a",     Pins(
            "IO_WB_B8 IO_NA_A0 IO_NA_B0 IO_WB_A1 IO_WC_B8 IO_WC_B7 IO_WB_B7 IO_WC_B6",
            "IO_WC_A7 IO_WC_B0 IO_NA_B1 IO_WC_A0 IO_WC_A8")),
        Subsignal("ba",    Pins("IO_WB_A7 IO_WB_A8")),
        Subsignal("cs_n",  Pins("IO_WB_A0")),
        Subsignal("cke",   Pins("IO_WC_B1")),
        Subsignal("ras_n", Pins("IO_WB_A6")),
        Subsignal("cas_n", Pins("IO_WB_B6")),
        Subsignal("we_n",  Pins("IO_WB_B0")),
        Subsignal("dq",    Pins(
            "IO_WB_B4 IO_WB_B2 IO_WB_A4 IO_WB_A2 IO_WB_A5 IO_WB_B5 IO_WB_B1 IO_WB_B3",
            "IO_WC_A6 IO_WC_B4 IO_WC_A5 IO_WC_A4 IO_WC_B3 IO_WC_B2 IO_WC_A2 IO_WC_A3")),
        Subsignal("dm",    Pins("IO_WB_A3 IO_WC_B5")),
    ),
]

# Platform

class Platform(CologneChipPlatform):
    name               = "ULX5M-GS"
    default_clk_name   = "clk25"
    default_clk_period = 1e9/25e6
    sdram_module       = "IS42S16320" # LiteDRAM's module: 4 banks, 8192 rows, 1024 columns

    def __init__(self, toolchain="peppercorn"):
        CologneChipPlatform.__init__(self, "CCGM1A1", _io, toolchain=toolchain)

    def create_programmer(self, cable="dirtyJtag"):
        return OpenFPGALoader(cable=cable)

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 24, 2026
# -----------------------------------------------------------------------------
