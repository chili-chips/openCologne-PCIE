#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   LiteX SoC with GateMatePCIEPHY on the ULX5M-M2 card (CCGM1A1): LitePCIe
#   endpoint, one DMA and MSI; BAR0 maps the LiteX CSRs, BAR2 is the core's
#   Burst PIO. No CPU: the host drives it over PCIe. Pins from
#   4.build/hw_build/top.M2.ccf.
#
#   usage:  cd 7.litex && python3 ulx5m_m2_pcie.py --build [--driver] [--load]
#==========================================================================

import os
import sys

from migen import *

from litex.gen import *

from litex.build.generic_platform import *
from litex.build.colognechip.platform import CologneChipPlatform
from litex.build.openfpgaloader import OpenFPGALoader

from litex.soc.cores.clock.colognechip import GateMatePLL
from litex.soc.integration.soc_core import *
from litex.soc.integration.builder import *

from litepcie.software import generate_litepcie_software

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gatemate_pciephy import GateMatePCIEPHY

# Platform (pins taken from 4.build/hw_build/top.M2.ccf)

_io = [
    ("clk_brd", 0, Pins("IO_SB_A8"), Misc("SCHMITT_TRIGGER=true")),  # CLK0, 25 MHz.
    ("pcie_x1", 0,
        Subsignal("rst_n",    Pins("IO_SA_A1"), Misc("PULLUP=true")), # M.2 pin 50, PERST#.
        Subsignal("clkreq_n", Pins("IO_SA_B3")),                      # M.2 pin 52, CLKREQ#.
    ),
    ("user_led", 0, Pins("IO_EB_A7"), Misc("DRIVE=12")), # LED0: data link up.
    ("user_led", 1, Pins("IO_EB_B6"), Misc("DRIVE=12")), # LED1: heartbeat (sys clock alive).
]

class Platform(CologneChipPlatform):
    default_clk_name   = "clk_brd"
    default_clk_period = 1e9/25e6

    def __init__(self, toolchain="peppercorn"):
        CologneChipPlatform.__init__(self, "CCGM1A1", _io, [], toolchain=toolchain)

    def create_programmer(self):
        return OpenFPGALoader(cable="dirtyJtag")

    def do_finalize(self, fragment):
        CologneChipPlatform.do_finalize(self, fragment)
        self.add_period_constraint(self.lookup_request("clk_brd", loose=True), 1e9/25e6)

# Clock and Reset

class _CRG(LiteXModule):
    def __init__(self, platform, sys_clk_freq):
        self.rst    = Signal()
        self.cd_sys = ClockDomain()

        self.clk_brd = platform.request("clk_brd")

        # No CC_USR_RSTN here: the chip has only one, and the core's clk_rst_gen already uses it.
        # sys is held in reset until the PLL locks.
        self.pll = pll = GateMatePLL(perf_mode="economy")
        self.comb += pll.reset.eq(self.rst)
        pll.register_clkin(self.clk_brd, 25e6)
        pll.create_clkout(self.cd_sys, sys_clk_freq)
        platform.add_period_constraint(self.cd_sys.clk, 1e9/sys_clk_freq)

# BaseSoC

class BaseSoC(SoCMini):
    def __init__(self, rtl_dir, sys_clk_freq=30e6, toolchain="peppercorn",
        pcie_ndmas           = 1,
        dma_buffering_depth  = 256,
        max_pending_requests = 4,
        **kwargs):
        platform = Platform(toolchain)

        # Clock and Reset
        self.crg = _CRG(platform, sys_clk_freq)

        # SoCMini
        kwargs["with_uart"] = False # No UART
        kwargs["cpu_type"]  = None  # No CPU
        kwargs["integrated_sram_size"] = 0 # No CPU, no SRAM
        SoCMini.__init__(self, platform, sys_clk_freq, ident="openCologne-PCIE LiteX SoC on ULX5M-M2", **kwargs)

        # PCIe
        self.pcie_phy = GateMatePCIEPHY(platform, platform.request("pcie_x1"),
            rtl_dir   = rtl_dir,
            clk_aon   = self.crg.clk_brd,
            bar0_size = 0x10000,
        )
        self.add_pcie(
            phy                  = self.pcie_phy,
            ndmas                = pcie_ndmas,
            address_width        = 32,
            dma_buffering_depth  = dma_buffering_depth,
            # GateMate has no LUT RAM, meaning every FIFO must have a registered read to go to block RAM
            # this ensures that dma table is not placed with LUTs
            dma_table_buffered   = True,
            # Each pending read has a 64 x 191-bit completion buffer
            max_pending_requests = max_pending_requests,
        )

        # LEDs
        self.comb += platform.request("user_led", 0).eq(self.pcie_phy.dll_up)
        heartbeat = Signal(25)
        self.sync += heartbeat.eq(heartbeat + 1)
        self.comb += platform.request("user_led", 1).eq(heartbeat[-1])

# Build

def main():
    from litex.build.parser import LiteXArgumentParser
    parser = LiteXArgumentParser(platform=Platform, description="openCologne-PCIE LiteX SoC on ULX5M-M2.")
    parser.add_target_argument("--rtl-dir",
        default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "2.rtl"),
        help="openCologne-PCIE 2.rtl directory (default: ../2.rtl).")
    parser.add_target_argument("--sys-clk-freq",         default=30e6, type=float, help="System clock frequency.")
    parser.add_target_argument("--pcie-ndmas",           default=1,    type=int,   help="Number of PCIe DMA channels.")
    parser.add_target_argument("--dma-buffering-depth",  default=256,  type=int,   help="DMA buffering depth (bytes).")
    parser.add_target_argument("--max-pending-requests", default=4,    type=int,   help="PCIe read requests in flight (completion buffers).")
    parser.add_target_argument("--seed",                 default=1,    type=int,   help="nextpnr seed.")
    parser.add_target_argument("--driver",               action="store_true",      help="Generate the LitePCIe driver.")
    parser.set_defaults(toolchain="peppercorn")
    args = parser.parse_args()

    soc = BaseSoC(
        rtl_dir              = os.path.expanduser(args.rtl_dir),
        sys_clk_freq         = args.sys_clk_freq,
        toolchain            = args.toolchain,
        pcie_ndmas           = args.pcie_ndmas,
        dma_buffering_depth  = args.dma_buffering_depth,
        max_pending_requests = args.max_pending_requests,
        **parser.soc_argdict
    )
    # nextpnr's default placer (HeAP)

    builder = Builder(soc, **parser.builder_argdict)
    if args.build or args.driver:
        if not args.build:
            builder.compile_software = False
            builder.compile_gateware = False
        builder.build(**parser.toolchain_argdict, seed=args.seed)

    if args.driver:
        generate_litepcie_software(soc, os.path.join(builder.output_dir, "driver"))

    if args.load:
        prog = soc.platform.create_programmer()
        prog.load_bitstream(builder.get_bitstream_filename(mode="sram"))

if __name__ == "__main__":
    main()

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 13, 2026
# -----------------------------------------------------------------------------
