// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   pcie_core: the soft PCIE stack, everything between the PIPE interface and
//   the SOC, as in the RTL block diagram (0.doc/2.rtl/block-diagram.drawio):
//
//     pipe <-> MAC <-> DLL <-- dll --> TL <-- trn --> trn_bridge <-> s_axis_tx / m_axis_rx
//                                       \--- cfg ---------------------------------> SOC
//
//   - MAC (mac_top): the LTSSM trains the link. Then the MAC sends and
//     receives the ordered sets and scrambled data on PIPE.
//   - DLL (dll_top): sequence numbers and LCRC, Ack/Nak and replay,
//     flow-control DLLPs. It starts once the LTSSM is in L0.
//   - TL (tl_top): flow control, the configuration space, and the TLPs to
//     and from the SOC. They go on trn_tx_if / trn_rx_if, derived from the
//     TRN bus of the PCIE_2_1 hard block.
//   - dma_top (PLUS_DMA): LitePCIe's DMA, on TRN below the TL. It takes the
//     Completions and the requests to its registers (BAR0 0x8000-0xFFFF),
//     and sends its MRd, MemWr and CplD between the TLPs from below. Its MSI
//     shares the one vector (cfg.int_req).
//   - hw_pio, one per BAR (PLUS_BAR2_BURSTPIO, PLUS_BAR1_PIO, PLUS_BAR0_PIO:
//     no CPU): PIO in hardware, block RAM and the user's soc_if (top_pkg
//     BARn_SOC_IF). Each serves the MemWr and MemRd of its BAR and passes the
//     rest on, unregistered.
//   - msi_doorbell (no CPU): the firmware's MSI doorbell and PASS, in
//     hardware, above the BAR0 hw_pio. Without the CPU nothing reaches
//     trn_bridge, and the Completions are dropped (the DMA takes its own).
//   - trn_bridge (openPCIE): AXI-Stream to and from TRN, and the SOC's TX
//     throttle.
//
//   Resets: dll_up (UG477 trn_lnk_up) is DL_Active. core_rst_n, of
//   trn_bridge and the SOC, follows it a PCLK later; a link drop or
//   mac_rst_n asserts it again. The TL runs on mac_rst_n: it resets its
//   parts on DL_Down itself, and takes the partner's InitFC credit limits in
//   DL_Init (3.2.1).
//==========================================================================

module pcie_core
  import top_pkg::*;
  import pipe_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import dll_pkg::*;
(
    input logic rst_pipe_n,  // PIPE Reset#
    input logic mac_rst_n,   // PCLK: MAC and DLL

    pipe_if.mac pipe,

    output logic dll_up,     // PCLK
    output logic core_rst_n, // PCLK

    axis_if.slave  s_axis_tx,  // TLPs from the SOC (tuser: tx_tuser_t)
    axis_if.master m_axis_rx,  // TLPs to the SOC   (tuser: rx_tuser_t)

    cfg_if.core cfg,  // status sideband to the SOC

    soc_if.MST bar0_soc,  // the user's logic behind each hw_pio (BARn_SOC_IF)
    soc_if.MST bar1_soc,
    soc_if.MST bar2_soc,

    output logic hw_pass,  // PCLK: msi_doorbell has taken a MemRd (PLUS_EDUBOS5 0; else 0)

    // The DMA's user streams. Without the DMA: usr_src_vld and usr_snk_rdy 0
    output logic        usr_src_vld,  // the Reader's data
    input  logic        usr_src_rdy,
    output logic [63:0] usr_src_dat,
    input  logic        usr_snk_vld,  // the Writer's data
    output logic        usr_snk_rdy,
    input  logic [63:0] usr_snk_dat
);


  mac_if mac ();
  dll_if dll ();

  trn_tx_if trn_tx ();  // TL side
  trn_rx_if trn_rx ();
  trn_tx_if dm_tx ();  // below the DMA
  trn_rx_if dm_rx ();
  trn_tx_if b2_tx ();  // below the hw_pio of BAR2
  trn_rx_if b2_rx ();
  trn_tx_if b1_tx ();  // ... of BAR1
  trn_rx_if b1_rx ();
  trn_rx_if d0_rx ();  // below msi_doorbell
  trn_tx_if db_tx ();  // its MWr
  trn_tx_if b0_tx ();  // below the hw_pio of BAR0
  trn_rx_if b0_rx ();
  trn_tx_if br_tx ();  // trn_bridge side
  trn_rx_if br_rx ();
  cfg_if cfg_tl ();  // the TL's: int_req is the SOC's, the DMA's and msi_doorbell's

  // PIPE Reset#: rst_pipe_n from clk_rst_gen, passed through
  assign pipe.reset_n = rst_pipe_n;

  // What this module reads of the PIPE, taken before pipe goes on to u_mac.
  // After that, Icarus 14 reads no member of it here
  logic       pclk;
  rx_status_e rx_status;
  logic  rx_buf_err;
  assign pclk       = pipe.pclk;
  assign rx_status  = pipe.rx_status;
  assign rx_buf_err = pipe.rx_buf_err;

  mac_top u_mac (
      .rst_n (mac_rst_n),
      .pipe  (pipe),
      .mac   (mac)
  );

  logic  dll_reset;  // the DLL resets active high
  assign dll_reset = ~mac_rst_n;

  dll_top u_dll (
      .phy_clk   (pclk),
      .phy_reset (dll_reset),
      .mac       (mac),
      .tl        (dll)
  );

  assign dll_up = (dll.dl_state == DL_ACTIVE);

  // core_rst_n (header)
  always_ff @(posedge pclk or negedge mac_rst_n) begin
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
      .clk             (pclk),
      .rst_n           (mac_rst_n),
      .ltssm_state     (mac.ltssm_state),
      .link_up         (mac.link_up),
      .rx_status       (rx_status),
      .rx_buf_err      (rx_buf_err),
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
      .clk          (pclk),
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
  assign cfg.rd_sent    = cfg_tl.rd_sent;
  assign cfg.rd_drop    = cfg_tl.rd_drop;
  assign cfg.rd_tag     = cfg_tl.rd_tag;
  assign cfg.fc_nph     = cfg_tl.fc_nph;
  assign cfg.nph_in     = cfg_tl.nph_in;
  assign cfg.int_rdy    = cfg_tl.int_rdy;
  logic  db_msi_req;  // msi_doorbell's
  assign cfg_tl.int_req = cfg.int_req | dma_msi_req | db_msi_req;

  if (PLUS_DMA) begin : g_dma
    if (BAR0_SIZE_BITS < 16) begin : g_bar0_check
      $fatal(1, "PLUS_DMA: BAR0_SIZE_BITS must be 16 or more (DMA registers at 0x8000)");
    end

    dma_top u_dma (
        .clk          (pclk),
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
        .rd_sent      (cfg_tl.rd_sent),
        .rd_drop      (cfg_tl.rd_drop),
        .rd_tag       (cfg_tl.rd_tag),
        .fc_nph       (cfg_tl.fc_nph),
        .nph_in       (cfg_tl.nph_in),
        .cpl_err      (dma_cpl_err),
        .rd_pend      (dma_rd_pend),
        .rx_tl        (trn_rx),
        .rx_dn        (dm_rx),
        .tx_tl        (trn_tx),
        .tx_dn        (dm_tx),
        .usr_src_vld  (usr_src_vld),
        .usr_src_rdy  (usr_src_rdy),
        .usr_src_dat  (usr_src_dat),
        .usr_snk_vld  (usr_snk_vld),
        .usr_snk_rdy  (usr_snk_rdy),
        .usr_snk_dat  (usr_snk_dat)
    );
  end
  else begin : g_no_dma
    assign usr_src_vld      = 1'b0;
    assign usr_src_dat      = '0;
    assign usr_snk_rdy      = 1'b0;
    logic  unused_usr;  // the user's side of the streams: no DMA to take it
    assign unused_usr       = ^{usr_src_rdy, usr_snk_vld, usr_snk_dat};
    assign dma_msi_req      = 1'b0;
    assign dma_cpl_err      = '0;
    assign dma_rd_pend      = 1'b0;
    assign dm_rx.dat        = trn_rx.dat;
    assign dm_rx.eof        = trn_rx.eof;
    assign dm_rx.vld        = trn_rx.vld;
    assign dm_rx.bar_hit    = trn_rx.bar_hit;
    assign dm_rx.cpl        = trn_rx.cpl;
    assign dm_rx.dma_csr    = trn_rx.dma_csr;
    assign trn_rx.rdy       = dm_rx.rdy;
    assign trn_tx.dat       = dm_tx.dat;
    assign trn_tx.sof       = dm_tx.sof;
    assign trn_tx.eof       = dm_tx.eof;
    assign trn_tx.vld       = dm_tx.vld;
    assign dm_tx.rdy        = trn_tx.rdy;
    assign dm_tx.free_words = trn_tx.free_words;
  end

  // The hw_pio blocks and msi_doorbell are always here; without its option each
  // is a wire. Not in a generate block: on Icarus 14 an instance there cannot
  // take this module's interface instances (iverilog#1957)
  hw_pio #(
      .ON            (PLUS_BAR2_BURSTPIO),
      .BAR           (2),
      .BAR_SIZE_BITS (BAR2_SIZE_BITS),
      .RAM_SIZE_KB   (BAR2_RAM_KB),
      .SOC_IF        (BAR2_SOC_IF)
  ) u_pio_bar2 (
      .clk          (pclk),
      .rst_n        (core_rst_n),
      .completer_id (cfg.id),
      .max_payload  (cfg_tl.dcommand.max_payload),
      .rx_tl        (dm_rx),
      .rx_br        (b2_rx),
      .tx_tl        (dm_tx),
      .tx_br        (b2_tx),
      .soc          (bar2_soc)
  );

  hw_pio #(
      .ON            (PLUS_BAR1_PIO),
      .BAR           (1),
      .BAR_SIZE_BITS (BAR1_SIZE_BITS),
      .RAM_SIZE_KB   (BAR1_RAM_KB),
      .SOC_IF        (BAR1_SOC_IF)
  ) u_pio_bar1 (
      .clk          (pclk),
      .rst_n        (core_rst_n),
      .completer_id (cfg.id),
      .max_payload  (cfg_tl.dcommand.max_payload),
      .rx_tl        (b2_rx),
      .rx_br        (b1_rx),
      .tx_tl        (b2_tx),
      .tx_br        (b1_tx),
      .soc          (bar1_soc)
  );

  msi_doorbell u_msi_doorbell (
      .clk          (pclk),
      .rst_n        (core_rst_n),
      .completer_id (cfg.id),
      .msi_en       (cfg_tl.msi_en),
      .bme          (cfg_tl.bme),
      .msi_req      (db_msi_req),
      .msi_rdy      (cfg_tl.int_rdy),
      .pass         (hw_pass),
      .rx_tl        (b1_rx),
      .rx_pio       (d0_rx),
      .tx_db        (db_tx)
  );

  hw_pio #(
      .ON            (PLUS_BAR0_PIO),
      .BAR           (0),
      .BAR_SIZE_BITS (BAR0_SIZE_BITS),
      .RAM_SIZE_KB   (BAR0_RAM_KB),
      .SOC_IF        (BAR0_SOC_IF)
  ) u_pio_bar0 (
      .clk          (pclk),
      .rst_n        (core_rst_n),
      .completer_id (cfg.id),
      .max_payload  (cfg_tl.dcommand.max_payload),
      .rx_tl        (d0_rx),
      .rx_br        (b0_rx),
      .tx_tl        (b1_tx),
      .tx_br        (b0_tx),
      .soc          (bar0_soc)
  );

  // Below the hw_pio of BAR0: trn_bridge with the CPU. Without it no TLP goes
  // to or comes from trn_bridge, so synthesis removes it, and msi_doorbell's
  // MWr takes its place on TX
  if (PLUS_EDUBOS5) begin : g_cpu
    assign br_rx.dat        = b0_rx.dat;
    assign br_rx.eof        = b0_rx.eof;
    assign br_rx.vld        = b0_rx.vld;
    assign br_rx.bar_hit    = b0_rx.bar_hit;
    assign br_rx.cpl        = b0_rx.cpl;
    assign br_rx.dma_csr    = b0_rx.dma_csr;
    assign b0_rx.rdy        = br_rx.rdy;

    assign b0_tx.dat        = br_tx.dat;
    assign b0_tx.sof        = br_tx.sof;
    assign b0_tx.eof        = br_tx.eof;
    assign b0_tx.vld        = br_tx.vld;
    assign br_tx.rdy        = b0_tx.rdy;
    assign br_tx.free_words = b0_tx.free_words;

    assign db_tx.rdy        = 1'b0;
    assign db_tx.free_words = '0;

    logic  unused;  // msi_doorbell's MWr: none with the CPU
    assign unused = ^{db_tx.dat, db_tx.sof, db_tx.eof, db_tx.vld};
  end
  else begin : g_no_cpu
    assign br_rx.dat        = b0_rx.dat;
    assign br_rx.eof        = b0_rx.eof;
    assign br_rx.vld        = 1'b0;
    assign br_rx.bar_hit    = '0;
    assign br_rx.cpl        = 1'b0;
    assign br_rx.dma_csr    = 1'b0;
    assign b0_rx.rdy        = 1'b1;

    assign b0_tx.dat        = db_tx.dat;
    assign b0_tx.sof        = db_tx.sof;
    assign b0_tx.eof        = db_tx.eof;
    assign b0_tx.vld        = db_tx.vld;
    assign db_tx.rdy        = b0_tx.rdy;
    assign db_tx.free_words = b0_tx.free_words;
    assign br_tx.rdy        = 1'b0;
    assign br_tx.free_words = '0;

    logic unused;  // what is not taken: the rest of b0_rx, trn_bridge's TX
    assign unused = ^{b0_rx.vld, b0_rx.bar_hit, b0_rx.cpl, b0_rx.dma_csr,
                      br_rx.rdy, br_tx.dat, br_tx.sof, br_tx.eof, br_tx.vld};
  end

  trn_top u_trn_bridge (
      .s_axis_tx  (s_axis_tx),
      .m_axis_rx  (m_axis_rx),
      .trn_tx     (br_tx),
      .trn_rx     (br_rx),
      .clk        (pclk),
      .core_rst_n (core_rst_n)
  );

endmodule : pcie_core

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
