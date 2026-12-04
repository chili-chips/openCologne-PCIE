// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
//                   Copyright (C) 2026 Chili.CHIPS
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1. Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
//
// 3. Neither the name of the copyright holder nor the names of its
// contributors may be used to endorse or promote products derived
// from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
// IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
// TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
// PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//
//              https://opensource.org/license/bsd-3-clause
//--------------------------------------------------------------------------
// Description:
//   pcie_core: the soft PCIE stack, everything between the PIPE interface and
//   the SOC, as in the RTL block diagram (0.doc/2.rtl/block-diagram.drawio):
//
//     pipe <-> MAC <-> DLL <-- dll --> TL <-- trn --> trn_bridge <-> s_axis_tx / m_axis_rx
//                                       \--- cfg ---------------------------------> SOC
//
//   - MAC (ccfpga_mac_top, Cologne Chip): the LTSSM trains the link,
//     then sends and receives the ordered sets and scrambled data on PIPE.
//   - DLL (dll_top): sequence numbers and LCRC, Ack/Nak and
//     replay, flow-control DLLPs; it starts once the LTSSM is in L0.
//   - TL (tl_top): flow control, the configuration space, and the TLPs to
//     and from the SOC, on trn_tx_if / trn_rx_if (derived from the TRN bus
//     of the PCIE_2_1 hard block).
//   - dma_top (PLUS_DMA): LitePCIe's DMA, on TRN next to the TL. It takes
//     the Completions and the requests to BAR0 0x8000-0xFFFF (its
//     registers), sends its MRd, MemWr and CplD between the TLPs from below,
//     and adds its MSI to the SOC's on cfg.int_req (one vector: one MSI
//     serves both).
//   - pio_bar2 (PLUS_BAR2_BURSTPIO): BAR2 Burst PIO in block RAM, on TRN
//     between the TL and trn_bridge; it serves BAR2 MemWr and MemRd itself.
//   - trn_bridge (openPCIE): AXI-Stream to and from TRN, and the SOC's TX
//     throttle.
//
//   The data link is up (dll_up, UG477 trn_lnk_up) when the DLL is in
//   DL_Active. core_rst_n, the reset of trn_bridge and the SOC, follows it
//   one PCLK later; a link drop or mac_rst_n asserts it again. The TL runs on
//   mac_rst_n: it resets its parts on DL_Down itself, and takes the link
//   partner's InitFC credit limits in DL_Init (3.2.1).
//==========================================================================

module pcie_core
  import top_pkg::*;
  import pipe_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import dll_pkg::*;
(
    input  logic   rst_pipe_n,  // PIPE Reset#
    input  logic   mac_rst_n,   // PCLK: MAC and DLL

    pipe_if.mac    pipe,

    output logic   dll_up,      // PCLK: data link up (DL_Active)
    output logic   core_rst_n,  // PCLK: trn_bridge and the SOC, follows dll_up

    axis_if.slave  s_axis_tx,   // TLPs from the SOC (tuser: tx_tuser_t)
    axis_if.master m_axis_rx,   // TLPs to the SOC   (tuser: rx_tuser_t)

    cfg_if.core    cfg          // status sideband to the SOC
);


  mac_if mac ();
  dll_if dll ();

  trn_tx_if trn_tx ();  // TL side
  trn_rx_if trn_rx ();
  trn_tx_if dm_tx ();  // below the DMA
  trn_rx_if dm_rx ();
  trn_tx_if br_tx ();  // trn_bridge side
  trn_rx_if br_rx ();
  cfg_if cfg_tl ();  // the TL's: int_req is the SOC's and the DMA's

  // PIPE Reset#: rst_pipe_n from clk_rst_gen, passed through
  assign pipe.reset_n = rst_pipe_n;

  ccfpga_mac_top u_mac (
      .i_reset_n (mac_rst_n),
      .pipe      (pipe),
      .mac       (mac)
  );

  logic  dll_reset;  // the DLL resets active high
  assign dll_reset = ~mac_rst_n;

  dll_top u_dll (
      .phy_clk   (pipe.pclk),
      .phy_reset (dll_reset),
      .mac       (mac),
      .tl        (dll)
  );

  assign dll_up = (dll.dl_state == DL_ACTIVE);

  // core_rst_n: the trn_bridge and SOC reset, follows the data link
  always_ff @(posedge pipe.pclk or negedge mac_rst_n) begin
    if (!mac_rst_n) begin
      core_rst_n <= 1'b0;
    end
    else begin
      core_rst_n <= dll_up;
    end
  end

  // what goes wrong on the link, counted past a link down, for the host
  link_cnt_t                  link_cnt;
  logic      [LINK_CNT_N-1:0] link_cnt_clr;

  link_counters u_link_counters (
      .clk             (pipe.pclk),
      .rst_n           (mac_rst_n),
      .ltssm_state     (mac.ltssm_state),
      .link_up         (mac.link_up),
      .rx_status       (pipe.rx_status),
      .rx_buf_err      (pipe.rx_buf_err),
      .bad_tlp         (dll.dl_err.bad_tlp),
      .bad_dllp        (dll.dl_err.bad_dllp),
      .replay_timeout  (dll.dl_err.replay_timeout),
      .replay_rollover (dll.dl_err.replay_rollover),
      .dl_ev           (dll.dl_ev),
      .clr             (link_cnt_clr),
      .cnt             (link_cnt)
  );

  logic     dma_msi_req;
  cpl_err_t dma_cpl_err;  // the DMA's failed reads, to the Status registers
  logic     dma_rd_pend;  // it has reads outstanding

  tl_top u_tl (
      .clk          (pipe.pclk),
      .rst_n        (mac_rst_n),
      .dll          (dll),
      .trn_tx       (trn_tx),
      .trn_rx       (trn_rx),
      .cpl_err      (dma_cpl_err),
      .rd_pend      (dma_rd_pend),
      .link_cnt     (link_cnt),
      .link_cnt_clr (link_cnt_clr),
      .cfg          (cfg_tl)
  );


  assign cfg.id         = cfg_tl.id;
  assign cfg.msi_en     = cfg_tl.msi_en;
  assign cfg.bme        = cfg_tl.bme;
  assign cfg.command    = cfg_tl.command;
  assign cfg.dcommand   = cfg_tl.dcommand;
  assign cfg.cto_dis    = cfg_tl.cto_dis;
  assign cfg.int_rdy    = cfg_tl.int_rdy;
  assign cfg_tl.int_req = cfg.int_req | dma_msi_req;

  if (PLUS_DMA) begin : g_dma
    if (BAR0_SIZE_BITS < 16) begin : g_bar0_check
      $fatal(1, "PLUS_DMA: BAR0_SIZE_BITS must be 16 or more (DMA registers at 0x8000)");
    end

    dma_top u_dma (
        .clk          (pipe.pclk),
        .rst_n        (core_rst_n),
        .id           (cfg_tl.id),
        .link_up      (dll_up),
        .msi_en       (cfg_tl.msi_en),
        .bme          (cfg_tl.bme),
        .max_payload  (cfg_tl.dcommand.max_payload),
        .max_read_req (cfg_tl.dcommand.max_read_req),
        .msi_req      (dma_msi_req),
        .msi_rdy      (cfg_tl.int_rdy),
        .cto_dis      (cfg_tl.cto_dis),
        .cpl_err      (dma_cpl_err),
        .rd_pend      (dma_rd_pend),
        .rx_tl        (trn_rx),
        .rx_dn        (dm_rx),
        .tx_tl        (trn_tx),
        .tx_dn        (dm_tx)
    );
  end
  else begin : g_no_dma
    assign dma_msi_req      = 1'b0;
    assign dma_cpl_err      = '0;
    assign dma_rd_pend      = 1'b0;
    assign dm_rx.dat        = trn_rx.dat;
    assign dm_rx.eof        = trn_rx.eof;
    assign dm_rx.vld        = trn_rx.vld;
    assign dm_rx.bar2       = trn_rx.bar2;
    assign trn_rx.rdy       = dm_rx.rdy;
    assign trn_tx.dat       = dm_tx.dat;
    assign trn_tx.sof       = dm_tx.sof;
    assign trn_tx.eof       = dm_tx.eof;
    assign trn_tx.vld       = dm_tx.vld;
    assign dm_tx.rdy        = trn_tx.rdy;
    assign dm_tx.free_words = trn_tx.free_words;
  end

  if (PLUS_BAR2_BURSTPIO) begin : g_bar2
    pio_bar2 u_pio_bar2 (
        .clk          (pipe.pclk),
        .rst_n        (core_rst_n),
        .completer_id (cfg.id),
        .max_payload  (cfg_tl.dcommand.max_payload),
        .rx_tl        (dm_rx),
        .rx_br        (br_rx),
        .tx_tl        (dm_tx),
        .tx_br        (br_tx)
    );
  end
  else begin : g_no_bar2
    assign br_rx.dat        = dm_rx.dat;
    assign br_rx.eof        = dm_rx.eof;
    assign br_rx.vld        = dm_rx.vld;
    assign br_rx.bar2       = dm_rx.bar2;
    assign dm_rx.rdy        = br_rx.rdy;
    assign dm_tx.dat        = br_tx.dat;
    assign dm_tx.sof        = br_tx.sof;
    assign dm_tx.eof        = br_tx.eof;
    assign dm_tx.vld        = br_tx.vld;
    assign br_tx.rdy        = dm_tx.rdy;
    assign br_tx.free_words = dm_tx.free_words;
  end

  trn_top u_trn_bridge (
      .s_axis_tx  (s_axis_tx),
      .m_axis_rx  (m_axis_rx),
      .trn_tx     (br_tx),
      .trn_rx     (br_rx),
      .clk        (pipe.pclk),
      .core_rst_n (core_rst_n)
  );

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
