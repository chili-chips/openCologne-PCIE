# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   GateMatePCIEPHY: openCologne-PCIE, the soft PCIe Gen1 x1 EP on the
#   GateMate CC_SERDES, as a LitePCIe PHY. Modeled on LitePCIe's 64-bit
#   S7PCIEPHY (litepcie/phy/s7pciephy.py, Florent Kermarrec, BSD-2-Clause):
#   the core's user side is the 64-bit AXI-Stream and cfg sideband of the
#   7-series PCIE_2_1, so the streams, byte order (endianness "big") and RX
#   alignment are the same. Instantiates pcie_litex_top and adds its sources
#   (2.rtl/pcie_litex_top.filelist) to the platform.
#==========================================================================

import os
import subprocess

from migen import *
from migen.genlib.cdc import MultiReg

from litex.gen import *

from litex.soc.interconnect.csr import *

from litepcie.common import *
from litepcie.phy.common import *

# GateMatePCIEPHY

class GateMatePCIEPHY(LiteXModule):
    endianness    = "big"
    qword_aligned = False

    def __init__(self, platform, pads, rtl_dir, clk_aon, data_width=64, cd="sys",
        bar0_size = 0x10000, # Must match BAR0_SIZE_BITS in top_pkg (16: 64 KB).
        clk_freq  = 31.25e6, # PCLK at Gen1, 64-bit PIPE.
        ):
        assert data_width == 64
        assert bar0_size  == 0x10000, "BAR0 size is set in top_pkg (BAR0_SIZE_BITS = 16)."

        # Streams
        self.sink   = stream.Endpoint(phy_layout(data_width)) # packet to host
        self.source = stream.Endpoint(phy_layout(data_width)) # packet from host
        self.msi    = stream.Endpoint(msi_layout()) # interrupt request

        # Registers
        self._link_status = CSRStatus(fields=[
            CSRField("status", size=1, values=[
                ("``0b0``", "Link Down."),
                ("``0b1``", "Link Up (DL_Active)."),
            ]),
            # rate, width and ltssm are not driven: they read 0.
            CSRField("rate",  size=1, description="Link rate. Not driven: reads 0 (the link is 2.5 GT/s)."),
            CSRField("width", size=2, description="Link width. Not driven: reads 0 (the link is x1)."),
            CSRField("ltssm", size=6, description="LTSSM state. Not driven: reads 0 (the core does not export it)."),
        ])
        self._msi_enable        = CSRStatus(description="MSI Enable Status. ``1``: MSI is enabled.")
        self._msix_enable       = CSRStatus(description="MSI-X Enable Status (not supported, 0).")
        self._bus_master_enable = CSRStatus(description="Bus Mastering Status. ``1``: Bus Mastering enabled.")
        self._max_request_size  = CSRStatus(16, description="Negotiated Max Request Size (in bytes).")
        self._max_payload_size  = CSRStatus(16, description="Negotiated Max Payload Size (in bytes).")

        # Parameters
        self.platform         = platform
        self.rtl_dir          = os.path.abspath(rtl_dir)
        self.data_width       = data_width
        self.nlanes           = 1
        self.id               = Signal(16, reset_less=True)
        self.bar0_size        = bar0_size
        self.bar0_mask        = get_bar_mask(bar0_size)
        self.max_request_size = Signal(16, reset_less=True)
        self.max_payload_size = Signal(16, reset_less=True)

        # Clocking / Reset
        # PCLK (SerDes PLL)
        # the user side is held in reset while the data link is down
        pcie_clk   = Signal()
        pcie_rst_n = Signal()
        self.cd_pcie = ClockDomain()
        self.comb += [
            self.cd_pcie.clk.eq(pcie_clk),
            self.cd_pcie.rst.eq(~pcie_rst_n),
        ]
        platform.add_period_constraint(pcie_clk, 1e9/clk_freq)

        # TX (FPGA --> HOST) CDC
        self.tx_datapath = PHYTXDatapath(
            core_data_width = data_width,
            pcie_data_width = 64,
            clock_domain    = cd)
        self.comb += self.sink.connect(self.tx_datapath.sink)
        s_axis_tx = self.tx_datapath.source

        # RX (HOST --> FPGA) CDC
        self.rx_datapath = PHYRXDatapath(
            core_data_width = data_width,
            pcie_data_width = 64,
            clock_domain    = cd,
            with_aligner    = True)
        m_axis_rx = self.rx_datapath.sink
        self.comb += self.rx_datapath.source.connect(self.source)

        # MSI CDC
        if cd == "pcie":
            cfg_msi = self.msi
        else:
            self.msi_cdc = msi_cdc = stream.ClockDomainCrossing(
                layout          = msi_layout(),
                cd_from         = cd,
                cd_to           = "pcie",
                with_common_rst = True,
            )
            self.comb += self.msi.connect(msi_cdc.sink)
            cfg_msi = msi_cdc.source

        # Configuration
        def convert_size(command, size, max_size):
            cases = {}
            value = 128
            for i in range(6):
                cases[i] = size.eq(value)
                value = min(value*2, max_size)
            return Case(command, cases)

        cfg_id       = Signal(16)
        cfg_command  = Signal(16)
        cfg_dcommand = Signal(16)
        cfg_bme      = Signal()
        cfg_msi_en   = Signal()
        dll_up       = Signal()
        m_axis_rx_tlast = Signal()
        m_axis_rx_tkeep = Signal(8)

        # resync to sys
        dcommand = self.add_resync(cfg_dcommand)
        self.comb += [
            # cfg_id is {bus[15:8], device[7:3], function[2:0]}
            self.id.eq(self.add_resync(cfg_id)),
            convert_size(dcommand[12:15], self.max_request_size, max_size=512),
            # The core's buffers hold 256-byte payloads (top_pkg PCIE_MPS_BYTES).
            convert_size(dcommand[5:8],   self.max_payload_size, max_size=256),
            self._bus_master_enable.status.eq(self.add_resync(cfg_bme)),
            self._msi_enable.status.eq(self.add_resync(cfg_msi_en)),
            self._link_status.fields.status.eq(self.add_resync(dll_up)),
            self._max_request_size.status.eq(self.max_request_size),
            self._max_payload_size.status.eq(self.max_payload_size),
        ]

        # RX: 64-bit mode, packet boundaries from tlast, byte enables from tkeep
        self.comb += [
            m_axis_rx.first.eq(0),
            m_axis_rx.last.eq(m_axis_rx_tlast),
            m_axis_rx.be.eq(m_axis_rx_tkeep),
        ]

        # Core
        self.dll_up = dll_up
        self.specials += Instance("pcie_litex_top",
            # Board
            i_clk_brd          = clk_aon, # Board clock
            i_perst_n          = pads.rst_n,
            o_clkreq_n         = pads.clkreq_n,

            # Clock / Reset / Status
            o_pcie_clk         = pcie_clk,
            o_pcie_rst_n       = pcie_rst_n,
            o_dll_up           = dll_up,

            # TX
            i_s_axis_tx_tdata  = s_axis_tx.dat,
            i_s_axis_tx_tkeep  = s_axis_tx.be,
            i_s_axis_tx_tlast  = s_axis_tx.last,
            i_s_axis_tx_tvalid = s_axis_tx.valid,
            o_s_axis_tx_tready = s_axis_tx.ready,
            i_s_axis_tx_tuser  = 0,

            # RX
            o_m_axis_rx_tdata  = m_axis_rx.dat,
            o_m_axis_rx_tkeep  = m_axis_rx_tkeep,
            o_m_axis_rx_tlast  = m_axis_rx_tlast,
            o_m_axis_rx_tvalid = m_axis_rx.valid,
            i_m_axis_rx_tready = m_axis_rx.ready,
            o_m_axis_rx_tuser  = Open(),

            # Configuration
            o_cfg_id           = cfg_id,
            o_cfg_command      = cfg_command,
            o_cfg_dcommand     = cfg_dcommand,
            o_cfg_bme          = cfg_bme,
            o_cfg_msi_en       = cfg_msi_en,
            i_cfg_int_req      = cfg_msi.valid,
            o_cfg_int_rdy      = cfg_msi.ready,
        )
        self.add_sources(platform)

    # Resync Helper
    def add_resync(self, sig, clk="sys"):
        _sig = Signal.like(sig)
        self.specials += MultiReg(sig, _sig, clk)
        return _sig

    # Sources
    def add_sources(self, platform):
        rtl_dir   = self.rtl_dir
        build_dir = os.path.join(rtl_dir, "..", "4.build", "hw_build")
        serdes    = os.path.join(rtl_dir, "1.phy", "2.openSERDES_BFM", "1.gatemate", "1.model", "synth.filelist")
        if not os.path.exists(serdes):
            raise OSError(f"{serdes} not found: run 'git submodule update --init 2.rtl/1.phy/2.openSERDES_BFM'.")

        # litex file list
        files = subprocess.check_output(["bash", os.path.join(build_dir, "filelist.sh"),
            os.path.join(rtl_dir, "pcie_litex_top.filelist"), serdes], cwd="/", text=True).split()

        # GateMate primitives
        os.makedirs("build", exist_ok=True)
        bb = os.path.abspath(os.path.join("build", "gatemate_bb.v"))
        with open(bb, "w") as f:
            f.write(subprocess.check_output(["bash", "-c",
                f'. "{build_dir}/sources.sh"; gatemate_bb "$(yosys-config --datdir)"'], text=True))

        platform.yosys_use_slang    = True
        platform.yosys_slang_plugin = True
        platform.yosys_slang_opts   = "-D SYNTHESIS -D PCIE_LITEX --top pcie_litex_top"
        platform.add_source(bb, language="systemverilog")
        for f in files:
            platform.add_source(f, language="systemverilog")

    # LTSSM Tracer (API compatibility)
    def add_ltssm_tracer(self):
        pass

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 13, 2026
# -----------------------------------------------------------------------------
