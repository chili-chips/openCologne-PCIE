# SPDX-FileCopyrightText: 2025 Miodrag Milanovic <mmicko@gmail.com>
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-2-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Intergalaktik ULX5-PCIe-1x, v0.1: a PCIe slot card (https://github.com/intergalaktik/ulx5-PCIe-1x).
#   In the form of litex-boards' intergalaktik_ulx5m_gs.py. PCIe, clock and LEDs as
#   4.build/hw_build/top.PCIE.ccf; the SDRAM's pins from the KiCad PCB, the same as the ULX5M-M2's.
#==========================================================================

from litex.build.generic_platform import *
from litex.build.colognechip.platform import CologneChipPlatform
from litex.build.openfpgaloader import OpenFPGALoader

# IOs

_io = [
    # Clk: CLK0, 25 MHz
    ("clk25", 0, Pins("IO_SB_A8"), Misc("SCHMITT_TRIGGER=true")),

    # PCIe: slot pins A11 and B12. The SerDes pins and REFCLK are dedicated
    ("pcie_x1", 0,
        Subsignal("rst_n",    Pins("IO_SB_A1"), Misc("PULLUP=true")),
        Subsignal("clkreq_n", Pins("IO_SB_B3")),
    ),

    # LEDs: LED0, LED1, active high
    ("user_led", 0, Pins("IO_EB_A7"), Misc("DRIVE=12")),
    ("user_led", 1, Pins("IO_EB_B6"), Misc("DRIVE=12")),

    # SDRAM: 32M x 16 (64 MB), IS42VM16320E
    ("sdram_clock", 0, Pins("IO_NA_B6"), Misc("SLEW=fast")),
    ("sdram", 0,
        Subsignal("a",     Pins(
            "IO_NB_A1 IO_NB_A3 IO_NB_B1 IO_NB_B0 IO_NA_A3 IO_NA_B3 IO_NA_A4 IO_NA_B5",
            "IO_NA_B2 IO_NA_A5 IO_NB_A0 IO_NA_B4 IO_NA_A2")),
        Subsignal("ba",    Pins("IO_NA_B7 IO_NA_A8")),
        Subsignal("cs_n",  Pins("IO_NB_B3")),
        Subsignal("cke",   Pins("IO_NA_A6")),
        Subsignal("ras_n", Pins("IO_NA_A7")),
        Subsignal("cas_n", Pins("IO_NA_B8")),
        Subsignal("we_n",  Pins("IO_NB_A5")),
        Subsignal("dq",    Pins(
            "IO_NB_B8 IO_NB_B6 IO_NB_A8 IO_NB_A4 IO_NB_A6 IO_NB_A2 IO_NB_B4 IO_NB_B5",
            "IO_NA_B1 IO_NA_A0 IO_NA_B0 IO_WC_A7 IO_WC_B7 IO_WC_B8 IO_WC_A8 IO_WC_B6")),
        Subsignal("dm",    Pins("IO_NB_B2 IO_NA_A1")),
    ),
]

# Platform

class Platform(CologneChipPlatform):
    name               = "ULX5-PCIe-1x"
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
