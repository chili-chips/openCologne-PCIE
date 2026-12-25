#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   LitePCIe for GateMate: the gasket between our core and a LiteX SoC. The
#   core holds the whole PCIE stack and LitePCIe's DMA, with its register map
#   (2.rtl/8.dma), so LiteX adds no LitePCIe endpoint or DMA.
#   This module puts litepcie_gatemate into the design and gives LiteX:
#
#     source   the DMA Reader's data (host -> card)
#     sink     the DMA Writer's data (card -> host)
#     bar0_bus with_bar0_bus: the host's BAR0 requests as a Wishbone master
#              (add it to the SoC's bus: soc.bus.add_master())
#     cd_pcie  PCLK and the core's reset, for logic that runs in it
#     dll_up, fw_pass, and a link_status CSR
#
#   The streams carry data only while the driver's loopback is 0 (as
#   litepcie_util -e dma_test or dma_rate set it); with 1 the core loops the
#   data inside.
#
#   The core's settings are top_pkg, top_pkg_gen.py writes the build's own
#   top_pkg.sv. generate_software() puts the driver's csr.h and soc.h, ours,
#   where LitePCIe's driver is built.
#
#==========================================================================

import os
import re
import shutil
import subprocess

from migen import *
from migen.genlib.cdc import MultiReg

from litex.gen import *

from litex.soc.interconnect import stream
from litex.soc.interconnect import wishbone
from litex.soc.interconnect.csr import *

import top_pkg_gen

# Paths

LITEX_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_DIR  = os.path.dirname(LITEX_DIR)
RTL_DIR   = os.path.join(REPO_DIR, "2.rtl")
TOP_PKG   = os.path.join(RTL_DIR, "top_pkg.sv")
FIRMWARE  = os.path.join(REPO_DIR, "4.build", "sw_build", "firmware.hex")

# The DMA's data, 64 bits a word, as LitePCIe's dma_layout(64)
def dma_data_layout(data_width=64):
    return [("data", data_width)]

# soc_if to Wishbone

class SocIfToWishbone(LiteXModule):
    """The host's requests on a hw_pio's soc_if, as a Wishbone master.

    soc_if is the master's side here: vld with addr, we and
    wdat, held until rdy; we 0 is a read, whose rdat comes with rdy. One request at a
    time, and each must be answered, or the BAR stalls. Wishbone classic takes it as it
    is: cyc and stb from vld, rdy from ack or err.

    addr      : the DW offset in the BAR window (soc_addr_t, 30 bits).
    base      : the bus byte address of the window's first DW past the hw_pio's RAM
                (ram_bytes): BAR offset ram_bytes + x reaches base + x.
    ram_bytes : the hw_pio's RAM (BARn_RAM_KB x 1024).
    bus       : the Wishbone master, 32-bit, word addressed.

    A read that ends in err gives 0xFFFFFFFF, as a failed PCIe read does; a write that
    ends in err is lost. An address with no slave is answered by the SoC's bus timeout
    (SoC bus_timeout): keep it well under the host's Completion Timeout.
    """
    def __init__(self, base, ram_bytes):
        if base % 4:
            raise ValueError(f"base 0x{base:x}: not a multiple of 4")
        self.vld  = Signal()
        self.rdy  = Signal()
        self.addr = Signal(30)
        self.we   = Signal(4)
        self.wdat = Signal(32)
        self.rdat = Signal(32)
        self.bus  = bus = wishbone.Interface(data_width=32, adr_width=30, addressing="word")

        # # #

        write = Signal()
        self.comb += [
            write.eq(self.we != 0),
            bus.cyc.eq(self.vld),
            bus.stb.eq(self.vld),
            bus.we.eq(write),
            bus.sel.eq(Mux(write, self.we, 0b1111)),
            bus.adr.eq(self.addr + (((base - ram_bytes) >> 2) % 2**30)),
            bus.dat_w.eq(self.wdat),
            self.rdy.eq(bus.ack | bus.err),
            self.rdat.eq(Mux(bus.err, 0xFFFFFFFF, bus.dat_r)),
        ]

# LitePCIe for GateMate

class LitePCIeGateMate(LiteXModule):
    """Our core in a LiteX SoC: the PCIE stack and LitePCIe's DMA, in RTL.

    platform  : the CologneChipPlatform (CCGM1A1).
    pads      : the "pcie_x1" resource: rst_n (PERST#) and clkreq_n.
    clk_brd   : the board oscillator's pad signal, also the CRG's PLL input.
    settings  : {top_pkg NAME: value}, e.g. {"PLUS_DMA": 1}; the rest as in top_pkg.
    build_dir : where the build's top_pkg.sv and the GateMate stubs go.
    cd        : the clock domain of source and sink.
    fifo_depth: the words of each clock-crossing FIFO (block RAM: GateMate has no LUT RAM).
    with_bar0_bus: BAR0 to LiteX's bus: the host's BAR0 requests past the hw_pio's RAM
                (BAR0_SOC_IF 1, set here; no CPU) on bar0_bus, a Wishbone master in cd.
                Add it to the SoC: soc.bus.add_master(name="pcie_bar0", master=bar0_bus).
    bar0_base : with_bar0_bus: the bus byte address that BAR0 offset BAR0_RAM_KB KB
                reaches (0x1000 with the default 4 KB): offset 0x1000 + x reaches
                bar0_base + x, as far as 0x7FFF with the DMA (its registers above).
    firmware  : eduBOS5's RAM image; soc_top reads "firmware.hex" from Yosys's directory, the
                gateware directory, whether the CPU is on or not.
    """
    def __init__(self, platform, pads, clk_brd, settings=None, build_dir="build",
        cd         = "sys",
        fifo_depth = 64,
        pclk_freq  = 31.25e6, # PCLK at Gen1, 64-bit PIPE.
        firmware   = FIRMWARE,
        with_bar0_bus = False,
        bar0_base     = None,
        ):
        self.platform  = platform
        self.build_dir = os.path.abspath(build_dir)
        self.firmware  = os.path.abspath(firmware)
        if not os.path.exists(self.firmware):
            raise OSError(f"{self.firmware} not found: build it in 4.build/sw_build.")

        # The core's settings, checked against top_pkg
        self.settings = {s.name: s.default for s in top_pkg_gen.read_settings(TOP_PKG)}
        for name, value in (settings or {}).items():
            if name not in self.settings:
                raise KeyError(f"top_pkg has no setting {name}")
            self.settings[name] = value
        self.with_dma = bool(self.settings["PLUS_DMA"])

        # BAR0 to LiteX's bus: BAR0's hw_pio, with soc_if past its RAM
        self.with_bar0_bus = with_bar0_bus
        if with_bar0_bus:
            if self.settings["PLUS_EDUBOS5"]:
                raise ValueError("with_bar0_bus: BAR0 needs its hw_pio, so PLUS_EDUBOS5 0 "
                    "(with the CPU the firmware answers BAR0).")
            if "BAR0_SOC_IF" in (settings or {}) and not settings["BAR0_SOC_IF"]:
                raise ValueError("with_bar0_bus needs BAR0_SOC_IF 1.")
            self.settings["BAR0_SOC_IF"] = 1
            if bar0_base is None:
                raise ValueError("with_bar0_bus: give bar0_base, the bus address BAR0 reaches.")
            ram_kb = self.settings["BAR0_RAM_KB"]
            if ram_kb != 0 and (ram_kb < 4 or ram_kb & (ram_kb - 1)):
                raise ValueError(f"BAR0_RAM_KB {ram_kb}: 0, or a power of 2 of 4 and up, "
                    "with BAR0_SOC_IF 1 (a TLP never crosses 4 KB).")

        # Streams
        self.source = stream.Endpoint(dma_data_layout()) # the Reader's data: host -> card
        self.sink   = stream.Endpoint(dma_data_layout()) # the Writer's data: card -> host

        # Status
        self.dll_up  = Signal() # data link up
        self.fw_pass = Signal() # PASS: the firmware's, or msi_doorbell's without the CPU
        self._link_status = CSRStatus(fields=[
            CSRField("dll_up",  size=1, description="``1``: the data link is up (DL_Active)."),
            CSRField("fw_pass", size=1,
                description="``1``: PASS (the firmware's, or msi_doorbell's without the CPU)."),
        ], description="openCologne-PCIE link status, resynchronized to sys.")

        # Clocking / Reset: PCLK runs only once the SerDes PLL is up
        pcie_clk   = Signal()
        pcie_rst_n = Signal()
        self.cd_pcie = ClockDomain()
        self.comb += [
            self.cd_pcie.clk.eq(pcie_clk),
            self.cd_pcie.rst.eq(~pcie_rst_n),
        ]
        platform.add_period_constraint(pcie_clk, 1e9/pclk_freq)

        # The DMA's streams in PCLK, the core's side
        src = stream.Endpoint(dma_data_layout()) # from the Reader
        snk = stream.Endpoint(dma_data_layout()) # to the Writer

        if self.with_dma:
            # Reader -> source: PCLK to cd
            self.rd_cdc = rd_cdc = stream.ClockDomainCrossing(
                layout          = dma_data_layout(),
                cd_from         = "pcie",
                cd_to           = cd,
                depth           = fifo_depth,
                buffered        = True, # a registered read: block RAM
                with_common_rst = True,
            )
            # sink -> Writer: cd to PCLK
            self.wr_cdc = wr_cdc = stream.ClockDomainCrossing(
                layout          = dma_data_layout(),
                cd_from         = cd,
                cd_to           = "pcie",
                depth           = fifo_depth,
                buffered        = True,
                with_common_rst = True,
            )
            self.comb += [
                src.connect(rd_cdc.sink),
                rd_cdc.source.connect(self.source),
                self.sink.connect(wr_cdc.sink),
                wr_cdc.source.connect(snk),
            ]
        else:
            # No DMA: nothing comes out, and nothing is taken
            self.comb += [
                self.source.valid.eq(0),
                self.sink.ready.eq(0),
                src.ready.eq(1),
                snk.valid.eq(0),
            ]

        # BAR0: soc_if in PCLK -> Wishbone master in cd
        bar0_vld  = Signal()
        bar0_rdy  = Signal()
        bar0_addr = Signal(30)
        bar0_we   = Signal(4)
        bar0_wdat = Signal(32)
        bar0_rdat = Signal(32)

        if with_bar0_bus:
            self.bar0_bus = wishbone.Interface(data_width=32, adr_width=30, addressing="word")
            conv = ClockDomainsRenamer("pcie")(SocIfToWishbone(
                base      = bar0_base,
                ram_bytes = self.settings["BAR0_RAM_KB"] * 1024,
            ))
            self.bar0_conv = conv
            self.comb += [
                conv.vld.eq(bar0_vld),
                conv.addr.eq(bar0_addr),
                conv.we.eq(bar0_we),
                conv.wdat.eq(bar0_wdat),
                bar0_rdy.eq(conv.rdy),
                bar0_rdat.eq(conv.rdat),
            ]
            # PCLK to cd: one request in flight, so small FIFOs (a direct wire when cd is "pcie")
            self.bar0_cdc = wishbone.ClockDomainCrossing(conv.bus, self.bar0_bus,
                cd_from = "pcie",
                cd_to   = cd,
            )
        else:
            # No bus: every request ends at once (BAR0_SOC_IF 0 makes none)
            self.comb += [
                bar0_rdy.eq(1),
                bar0_rdat.eq(0),
            ]

        # Status to sys
        self.specials += [
            MultiReg(self.dll_up,  self._link_status.fields.dll_up,  "sys"),
            MultiReg(self.fw_pass, self._link_status.fields.fw_pass, "sys"),
        ]

        # The core
        self.specials += Instance("litepcie_gatemate",
            # Board
            i_clk_brd     = clk_brd,
            i_perst_n     = pads.rst_n,
            o_clkreq_n    = pads.clkreq_n,

            # Clocks, resets, status
            o_pcie_clk    = pcie_clk,
            o_pcie_rst_n  = pcie_rst_n,
            o_dll_up      = self.dll_up,
            o_fw_pass     = self.fw_pass,

            # DMA: the Reader's data out, the Writer's in (PCLK)
            o_dma_src_vld = src.valid,
            i_dma_src_rdy = src.ready,
            o_dma_src_dat = src.data,
            i_dma_snk_vld = snk.valid,
            o_dma_snk_rdy = snk.ready,
            i_dma_snk_dat = snk.data,

            # BAR0: the host's requests past BAR0's RAM (PCLK)
            o_bar0_vld    = bar0_vld,
            i_bar0_rdy    = bar0_rdy,
            o_bar0_addr   = bar0_addr,
            o_bar0_we     = bar0_we,
            o_bar0_wdat   = bar0_wdat,
            i_bar0_rdat   = bar0_rdat,
        )
        self.add_sources()

    # Sources

    def add_sources(self):
        build_dir = self.build_dir
        hw_build  = os.path.join(REPO_DIR, "4.build", "hw_build")
        serdes    = os.path.join(RTL_DIR, "1.phy", "2.openSERDES_BFM", "1.gatemate", "1.model", "synth.filelist")
        if not os.path.exists(serdes):
            raise OSError(f"{serdes} not found: run 'git submodule update --init 2.rtl/1.phy/2.openSERDES_BFM'.")

        # The build's top_pkg.sv
        pkg = top_pkg_gen.write(TOP_PKG, os.path.join(build_dir, "top_pkg"), self.settings)

        # litepcie_gatemate and everything under it, in compile order
        files = subprocess.check_output(["bash", os.path.join(hw_build, "filelist.sh"),
            os.path.join(RTL_DIR, "litepcie_gatemate.filelist"), serdes], cwd="/", text=True).split()
        files = [pkg if os.path.abspath(f) == TOP_PKG else f for f in files]
        if pkg not in files:
            raise RuntimeError("litepcie_gatemate.filelist names no 2.rtl/top_pkg.sv")

        # GateMate primitives as black boxes
        os.makedirs(build_dir, exist_ok=True)
        bb = os.path.join(build_dir, "gatemate_bb.v")
        with open(bb, "w") as f:
            f.write(subprocess.check_output(["bash", "-c",
                f'. "{hw_build}/sources.sh"; gatemate_bb "$(yosys-config --datdir)"'], text=True))

        self.platform.yosys_use_slang    = True
        self.platform.yosys_slang_plugin = True
        self.platform.yosys_slang_opts   = "-D SYNTHESIS --top litepcie_gatemate"
        self.platform.add_source(bb, language="systemverilog")
        for f in files:
            self.platform.add_source(f, language="systemverilog")

    # Firmware: soc_top's $readmemh("firmware.hex") opens it in Yosys's directory
    # The Builder sets platform.output_dir before it finalizes the SoC

    def copy_firmware(self, gateware_dir):
        os.makedirs(gateware_dir, exist_ok=True)
        shutil.copy(self.firmware, os.path.join(gateware_dir, "firmware.hex"))

    def do_finalize(self):
        output_dir = getattr(self.platform, "output_dir", None)
        if output_dir is not None:
            self.copy_firmware(os.path.join(output_dir, "gateware"))

    # Software

    def generate_software(self, dst_dir):
        src_dir = os.path.join(REPO_DIR, "6.test", "1.sw", "litepcie")
        os.makedirs(dst_dir, exist_ok=True)
        shutil.copy(os.path.join(src_dir, "csr.h"), dst_dir)
        with open(os.path.join(src_dir, "soc.h")) as f:
            soc_h = f.read()
        width = 64 if self.settings["PLUS_DMA_ADDR64"] else 32
        soc_h, n = re.subn(r"#define DMA_ADDR_WIDTH \d+", f"#define DMA_ADDR_WIDTH {width}", soc_h)
        if n != 1:
            raise RuntimeError("soc.h: no single DMA_ADDR_WIDTH")
        with open(os.path.join(dst_dir, "soc.h"), "w") as f:
            f.write(soc_h)
        return dst_dir

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 24, 2026
# -----------------------------------------------------------------------------
