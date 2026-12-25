#!/usr/bin/env python3

"""ulx5m_m2_dma_sdram.py: LiteX SoC on the ULX5M-M2: the host's DMA through the
card's SDRAM. No CPU: BAR0 reaches LiteX's CSRs (with_bar0_bus), so the host can
set the SDRAM up; the DMA Reader's data goes into the SDRAM (LiteDRAMFIFO) and
comes back out to the DMA Writer, so `litepcie_util -e dma_test` runs through it.

Based on litex-boards' intergalaktik_ulx5m_gs.py (CRG, SDRAM; Copyright (c) 2025
Miodrag Milanovic, BSD-2-Clause) and the pins of 4.build/hw_build/top.M2.ccf.

Run from the repo root:
  python3 ulx5m_m2_dma_sdram.py build/m2                       # Verilog only
  python3 ulx5m_m2_dma_sdram.py build/m2 --build               # + Yosys, nextpnr, bitstream
  python3 ulx5m_m2_dma_sdram.py build/m2 --load                # load the bitstream (SRAM)
  python3 ulx5m_m2_dma_sdram.py build/m2 PLUS_DMA_TEST=1 ...   # more top_pkg settings
"""

import os
import sys
import argparse

sys.path.insert(0, os.path.join(os.getcwd(), "7.litex"))

from migen import *

from litex.gen import *

from litex.build.generic_platform import *
from litex.build.colognechip.platform import CologneChipPlatform
from litex.build.openfpgaloader import OpenFPGALoader
from litex.build.io import DDROutput

from litex.soc.integration.soc_core import SoCMini
from litex.soc.integration.builder import Builder
from litex.soc.cores.clock.colognechip import GateMatePLL

from litedram.modules import IS42S16160
from litedram.phy import GENSDRPHY
from litedram.frontend.fifo import LiteDRAMFIFO

from litepcie_gatemate import LitePCIeGateMate

# IOs: ULX5M-M2

_io = [
    # Clk: CLK0, 25 MHz
    ("clk25", 0, Pins("IO_SB_A8"), Misc("SCHMITT_TRIGGER=true")),

    # PCIe: M.2 pins 50 and 52 (top.M2.ccf). The SerDes pins and REFCLK are dedicated.
    ("pcie_x1", 0,
        Subsignal("rst_n",    Pins("IO_SA_A1"), Misc("PULLUP=true")),
        Subsignal("clkreq_n", Pins("IO_SA_B3")),
    ),

    # LEDs: LED0, LED1
    ("user_led", 0, Pins("IO_EB_A7"), Misc("DRIVE=12")),
    ("user_led", 1, Pins("IO_EB_B6"), Misc("DRIVE=12")),

    # SDRAM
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

# CRG

class _CRG(LiteXModule):
    def __init__(self, platform, sys_clk_freq):
        self.cd_sys    = ClockDomain()
        self.cd_sys_ps = ClockDomain()

        # The board clock
        self.clk_brd = platform.request("clk25")

        self.pll = pll = GateMatePLL(perf_mode="economy")
        pll.register_clkin(self.clk_brd, 25e6)
        pll.create_clkout(self.cd_sys,    sys_clk_freq)
        pll.create_clkout(self.cd_sys_ps, sys_clk_freq, phase=90)
        platform.add_period_constraint(self.cd_sys.clk, 1e9/sys_clk_freq)

        # SDR SDRAM clock, 90 degrees behind sys to meet the SDRAM's timing requirements
        self.specials += DDROutput(1, 0, platform.request("sdram_clock"), ClockSignal("sys_ps"))

# SoC

class BaseSoC(SoCMini):
    def __init__(self, settings, build_dir, sys_clk_freq=31.25e6, fifo_words=2**20):
        platform = CologneChipPlatform("CCGM1A1", _io, [], toolchain="peppercorn")
        platform.add_period_constraint(platform.lookup_request("clk25", loose=True), 1e9/25e6)

        # CRG
        self.crg = _CRG(platform, sys_clk_freq)

        # SoC without a CPU
        SoCMini.__init__(self, platform, sys_clk_freq,
            ident       = "PCIe DMA to SDRAM on ULX5M-M2",
            bus_timeout = 1000)

        # PCIe
        self.pcie = LitePCIeGateMate(platform, platform.request("pcie_x1"), self.crg.clk_brd,
            settings      = {"PLUS_DMA": 1, **settings},
            build_dir     = build_dir,
            with_bar0_bus = True,
            bar0_base     = self.mem_map["csr"])
        self.bus.add_master(name="pcie_bar0", master=self.pcie.bar0_bus)

        # SDRAM
        self.sdrphy = GENSDRPHY(platform.request("sdram"), sys_clk_freq)
        self.add_sdram("sdram",
            phy           = self.sdrphy,
            module        = IS42S16160(sys_clk_freq, "1:1"),
            l2_cache_size = 0)

        # The DMA's data through the SDRAM
        self.dram_fifo = LiteDRAMFIFO(
            data_width      = 64,
            base            = 0,
            depth           = fifo_words,
            write_port      = self.sdram.crossbar.get_port(mode="write", data_width=64),
            read_port       = self.sdram.crossbar.get_port(mode="read",  data_width=64),
            with_bypass     = False,
            pre_fifo_depth  = 2,
            post_fifo_depth = 2)
        self.comb += [
            self.pcie.source.connect(self.dram_fifo.sink),
            self.dram_fifo.source.connect(self.pcie.sink),
        ]

        # LEDs: the data link is up; PASS
        self.comb += [
            platform.request("user_led", 0).eq(self.pcie.dll_up),
            platform.request("user_led", 1).eq(self.pcie.fw_pass),
        ]

# Build --------------------------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(description="LiteX SoC on the ULX5M-M2: PCIe DMA to SDRAM")
    parser.add_argument("build_dir")
    parser.add_argument("settings", nargs="*", help="top_pkg settings, NAME=value")
    parser.add_argument("--build", action="store_true", help="Run Yosys, nextpnr, the bitstream")
    parser.add_argument("--load",  action="store_true", help="Load the bitstream (SRAM)")
    parser.add_argument("--cable", default="dirtyJtag", help="openFPGALoader cable")
    args = parser.parse_args()

    settings = {k: int(v, 0) for k, v in (a.split("=", 1) for a in args.settings)}
    soc = BaseSoC(settings, args.build_dir)

    builder = Builder(soc, output_dir=args.build_dir, compile_software=False,
        compile_gateware=args.build)
    builder.build(run=args.build)
    print("SW:", soc.pcie.generate_software(os.path.join(args.build_dir, "software", "litepcie")))

    if args.load:
        OpenFPGALoader(cable=args.cable).load_bitstream(builder.get_bitstream_filename(mode="sram"))

if __name__ == "__main__":
    main()