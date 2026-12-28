#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2025 Miodrag Milanovic <mmicko@gmail.com>
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-2-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   LiteX SoC on the ULX5M-GS, ULX5M-M2 or ULX5-PCIe-1x (--board):
#   the host's DMA through the card's SDRAM. No CPU: BAR0 reaches LiteX's CSRs
#   (with_bar0_bus), so the host can set the SDRAM up; the DMA Reader's data goes into the
#   SDRAM (LiteDRAMFIFO) and comes back out to the DMA Writer. Once the host has set the
#   SDRAM up, `litepcie_util -e dma_test` checks the data through it.
#
#   Based on litex-boards' intergalaktik_ulx5m_gs.py (CRG; Copyright (c) 2025 Miodrag
#   Milanovic, BSD-2-Clause). The boards' pins: platforms/.
#
#   Run from the repo root:
#     python3 7.litex/pcie_dma_sdram.py build/m2                        # Verilog only
#     python3 7.litex/pcie_dma_sdram.py build/m2 --build                # + Yosys, nextpnr, bitstream
#     python3 7.litex/pcie_dma_sdram.py build/m2 --load                 # load the bitstream (SRAM)
#     python3 7.litex/pcie_dma_sdram.py build/pcie --board pcie --build # another board: gs, m2, pcie
#     python3 7.litex/pcie_dma_sdram.py build/m2 PLUS_DMA_ADDR64=1 ...  # more top_pkg settings
#==========================================================================

import os
import sys
import argparse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from migen import *

from litex.gen import *

from litex.build.io import DDROutput

from litex.soc.integration.soc_core import SoCMini
from litex.soc.integration.builder import Builder
from litex.soc.cores.clock.colognechip import GateMatePLL

from litedram import modules as litedram_modules
from litedram.core.controller import ControllerSettings
from litedram.phy import GENSDRPHY
from litedram.frontend.fifo import LiteDRAMFIFO

from litepcie_gatemate import LitePCIeGateMate

from platforms import intergalaktik_ulx5m_gs
from platforms import intergalaktik_ulx5m_m2
from platforms import intergalaktik_ulx5_pcie_1x

# Boards

BOARDS = {
    "gs":   intergalaktik_ulx5m_gs.Platform,
    "m2":   intergalaktik_ulx5m_m2.Platform,
    "pcie": intergalaktik_ulx5_pcie_1x.Platform,
}

# Core supply: nextpnr's fpga_mode, and the PLL's mode

SPEED_MODES = {"lowpower": 1, "economy": 2, "speed": 3}

# CRG

class _CRG(LiteXModule):
    def __init__(self, platform, sys_clk_freq, speed_mode):
        self.cd_sys    = ClockDomain()
        self.cd_sys_ps = ClockDomain()

        # The board clock
        self.clk_brd = platform.request(platform.default_clk_name)
        platform.add_period_constraint(self.clk_brd, platform.default_clk_period)

        self.pll = pll = GateMatePLL(perf_mode=speed_mode)
        pll.register_clkin(self.clk_brd, 1e9/platform.default_clk_period)
        pll.create_clkout(self.cd_sys,    sys_clk_freq)
        pll.create_clkout(self.cd_sys_ps, sys_clk_freq, phase=90)
        platform.add_period_constraint(self.cd_sys.clk, 1e9/sys_clk_freq)

        # SDR SDRAM clock, 90 degrees behind sys to meet the SDRAM's timing requirements
        self.specials += DDROutput(1, 0, platform.request("sdram_clock"), ClockSignal("sys_ps"))

# SoC

class BaseSoC(SoCMini):
    def __init__(self, settings, build_dir, board="m2", sys_clk_freq=31.25e6, speed_mode="speed",
        bank_machines = 2,
        fifo_words    = 2**20,
        ):
        platform = BOARDS[board]()

        # the core supply's delays and the static placer. _pnr_opts is LiteX-internal:
        # the peppercorn toolchain has no public option for nextpnr's flags
        platform.toolchain._pnr_opts += f"--vopt fpga_mode={SPEED_MODES[speed_mode]} --placer static "

        # CRG
        self.crg = _CRG(platform, sys_clk_freq, speed_mode)

        # SoC without a CPU
        SoCMini.__init__(self, platform, sys_clk_freq,
            ident       = f"PCIe DMA to SDRAM on {platform.name}",
            bus_timeout = 1000)

        # PCIe
        self.pcie = LitePCIeGateMate(platform, platform.request("pcie_x1"), self.crg.clk_brd,
            settings      = {"PLUS_DMA": 1, **settings},
            build_dir     = build_dir,
            with_bar0_bus = True,
            bar0_base     = self.mem_map["csr"])
        self.bus.add_master(name="pcie_bar0", master=self.pcie.bar0_bus)

        # SDRAM. Fewer bank machines
        sdram_args = {}
        if bank_machines is not None:
            sdram_args["controller_settings"] = ControllerSettings(nbankmachines=bank_machines)
        self.sdrphy = GENSDRPHY(platform.request("sdram"), sys_clk_freq)
        self.add_sdram("sdram",
            phy           = self.sdrphy,
            module        = getattr(litedram_modules, platform.sdram_module)(sys_clk_freq, "1:1"),
            l2_cache_size = 0,
            **sdram_args)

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

# Build

def main():
    parser = argparse.ArgumentParser(description="LiteX SoC: PCIe DMA to SDRAM")
    parser.add_argument("build_dir")
    parser.add_argument("settings", nargs="*", help="top_pkg settings, NAME=value")
    parser.add_argument("--board", default="m2", choices=sorted(BOARDS),
        help="gs: ULX5M-GS; m2: ULX5M-M2 (default); pcie: ULX5-PCIe-1x")
    parser.add_argument("--sys-clk-freq", default=31.25e6, type=float, help="sys clock (default 31.25e6)")
    parser.add_argument("--speed-mode", default="speed", choices=sorted(SPEED_MODES),
        help="The board's core supply: speed (1.1 V, default), economy (1.0 V), lowpower (0.9 V)")
    parser.add_argument("--bank-machines", default=2, type=int, choices=[1, 2, 4],
        help="LiteDRAM's bank machines (default 2; 4 is one a bank)")
    parser.add_argument("--seed", default=1, type=int, help="nextpnr's seed")
    parser.add_argument("--timing-allow-fail", action="store_true",
        help="Write the bitstream even when timing fails")
    parser.add_argument("--build", action="store_true", help="Run Yosys, nextpnr, the bitstream")
    parser.add_argument("--load",  action="store_true", help="Load the bitstream (SRAM)")
    parser.add_argument("--cable", default="dirtyJtag", help="openFPGALoader cable")
    args = parser.parse_args()

    settings = {k: int(v, 0) for k, v in (a.split("=", 1) for a in args.settings)}
    soc = BaseSoC(settings, args.build_dir,
        board         = args.board,
        sys_clk_freq  = args.sys_clk_freq,
        speed_mode    = args.speed_mode,
        bank_machines = args.bank_machines)

    builder = Builder(soc, output_dir=args.build_dir, compile_software=False,
        compile_gateware=args.build)
    builder.build(run=args.build, seed=args.seed, timingstrict=not args.timing_allow_fail)
    print("SW:", soc.pcie.generate_software(os.path.join(args.build_dir, "software", "litepcie")))

    if args.load:
        soc.platform.create_programmer(args.cable).load_bitstream(
            builder.get_bitstream_filename(mode="sram"))

if __name__ == "__main__":
    main()

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 24, 2026
# -----------------------------------------------------------------------------
