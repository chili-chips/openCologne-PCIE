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
//     pipe <-> MAC <-> DLL <-- dll --> TL <-- axis --> trn_bridge <-> s_axis_tx / m_axis_rx
//                                       \--- cfg ---------------------------------> SOC
//
//   - MAC (mac_top): the LTSSM trains the link. Then the MAC sends and
//     receives the ordered sets and scrambled data on PIPE.
//   - DLL (dll_top): sequence numbers and LCRC, Ack/Nak and replay,
//     flow-control DLLPs. It starts once the LTSSM is in L0.
//   - TL (tl_top): flow control, the configuration space, and the TLPs to
//     and from the SOC. They go on two axis_if streams (trn_pkg), as the
//     AXI interface of the PCIE_2_1 hard block; trn_compat maps them to TRN.
//   - dma_top (PLUS_DMA): LitePCIe's DMA, on the streams below the TL. It takes the
//     Completions and the requests to its registers (BAR0 0x8000-0xFFFF),
//     and sends its MRd, MemWr and CplD between the TLPs from below. Its MSI
//     shares the one vector (cfg.int_req). With loopback 0 its data goes to
//     the user on dma_src and comes from dma_snk. Without it there is no
//     requester: every Completion is Unexpected (AER), then dropped.
//   - hw_pio, one per BAR (PLUS_BAR2_BURSTPIO, PLUS_BAR1_PIO, PLUS_BAR0_PIO:
//     no CPU): PIO in hardware, block RAM and the user's soc_if (top_pkg
//     BARn_SOC_IF). Each serves the MemWr and MemRd of its BAR and passes the
//     rest on, unregistered.
//   - msi_doorbell (no CPU): the firmware's MSI doorbell and PASS, in
//     hardware, above the BAR0 hw_pio. Without the CPU nothing reaches
//     trn_bridge, and the Completions are dropped (the DMA takes its own).
//   - trn_bridge (openPCIE): a register each way to and from the SOC, and
//     the SOC's TX throttle.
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
    input  logic   rst_pipe_n,  // PIPE Reset#
    input  logic   mac_rst_n,   // PCLK: MAC and DLL

    pipe_if.mac    pipe,

    output logic   dll_up,      // PCLK
    output logic   core_rst_n,  // PCLK

    axis_if.slave  s_axis_tx,   // TLPs from the SOC (tuser: tx_tuser_t)
    axis_if.master m_axis_rx,   // TLPs to the SOC   (tuser: rx_tuser_t)

    cfg_if.core    cfg,         // status sideband to the SOC

    soc_if.MST     bar0_soc,    // the user's logic behind each hw_pio (BARn_SOC_IF)
    soc_if.MST     bar1_soc,
    soc_if.MST     bar2_soc,

    output logic   hw_pass,     // PCLK: msi_doorbell has taken a MemRd (PLUS_EDUBOS5 0; else 0)

    // The DMA's user streams, DMA_WORD_W a beat (dma_top). Without the DMA:
    // dma_src.tvalid and dma_snk.tready 0
    axis_if.master dma_src,     // the Reader's data
    axis_if.slave  dma_snk      // the Writer's data
);


  mac_if mac ();
  dll_if dll ();

  // TLPs between the TL and the DLL, a 64-bit word a beat (dll_top);
  // tuser: the DLL's ok, on the way in
  axis_if #(
      .DATA_W (DATA_WIDTH),
      .USER_W (1)
  ) tl_dll ();
  axis_if #(
      .DATA_W (DATA_WIDTH),
      .USER_W (1)
  ) dll_tl ();

  // The TLP streams below the TL, a 64-bit word a beat (trn_pkg). Each
  // block takes them from above and passes the rest on down. Beside each TX
  // stream: the free TX beats, as the block above shows them
  localparam int RXU_W = $bits(core_rx_user_t);
  localparam int TXU_W = CORE_TX_USER_W;

  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (TXU_W)
  ) tl_tx ();  // TL side
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (RXU_W)
  ) tl_rx ();
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (TXU_W)
  ) dm_tx ();  // below the DMA
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (RXU_W)
  ) dm_rx ();
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (TXU_W)
  ) b2_tx ();  // below the hw_pio of BAR2
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (RXU_W)
  ) b2_rx ();
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (TXU_W)
  ) b1_tx ();  // ... of BAR1
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (RXU_W)
  ) b1_rx ();
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (RXU_W)
  ) d0_rx ();  // below msi_doorbell
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (TXU_W)
  ) db_tx ();  // its MWr
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (TXU_W)
  ) b0_tx ();  // below the hw_pio of BAR0
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (RXU_W)
  ) b0_rx ();
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (TXU_W)
  ) br_tx ();  // trn_bridge side
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (RXU_W)
  ) br_rx ();
  trn_words_t tl_free, dm_free, b2_free, b1_free, b0_free, br_free;
  cfg_if cfg_tl ();  // the TL's: int_req is the SOC's, the DMA's and msi_doorbell's

  // PIPE Reset#: rst_pipe_n from clk_rst_gen, passed through
  assign pipe.reset_n = rst_pipe_n;

  // What this module reads of the PIPE, taken before pipe goes on to u_mac.
  // After that, Icarus 14 reads no member of it here
  logic       pclk;
  rx_status_e rx_status;
  assign pclk      = pipe.pclk;
  assign rx_status = pipe.rx_status;

  mac_top u_mac (
      .rst_n (mac_rst_n),
      .pipe  (pipe),
      .mac   (mac)
  );

  logic  dll_reset;  // the DLL resets active high
  assign dll_reset = ~mac_rst_n;

  dll_top u_dll (
      .phy_clk    (pclk),
      .phy_reset  (dll_reset),
      .mac        (mac),
      .tl         (dll),
      .s_axis_tlp (tl_dll),
      .m_axis_tlp (dll_tl)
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

  // five link events, counted past a link down, for the host
  link_cnt_t                  link_cnt;
  logic      [LINK_CNT_N-1:0] link_cnt_clr;

  link_counters u_link_counters (
      .clk         (pclk),
      .rst_n       (mac_rst_n),
      .ltssm_state (mac.ltssm_state),
      .link_up     (mac.link_up),
      .rx_status   (rx_status),
      .dl_ev       (dll.dl_ev),
      .dl_err      (dll.dl_err),
      .clr         (link_cnt_clr),
      .cnt         (link_cnt)
  );

  logic     [1:0] dma_msi_req;  // [0] Reader, [1] Writer
  msi_src_t       int_src;  // who asks for the MSI: cpl_gen drops a source's after its data
  cpl_err_t       dma_cpl_err;  // the DMA's failed reads, or stray Cpls: Status, AER
  logic           dma_rd_pend;  // it has reads outstanding

  tl_top u_tl (
      .clk          (pclk),
      .rst_n        (mac_rst_n),
      .dll          (dll),
      .m_axis_tlp   (tl_dll),
      .s_axis_tlp   (dll_tl),
      .s_axis_tx    (tl_tx),
      .m_axis_rx    (tl_rx),
      .tx_free      (tl_free),
      .cpl_err      (dma_cpl_err),
      .rd_pend      (dma_rd_pend),
      .int_src      (int_src),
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
  assign cfg.wr_drop    = cfg_tl.wr_drop;
  assign cfg.fc_nph     = cfg_tl.fc_nph;
  assign cfg.nph_in     = cfg_tl.nph_in;
  assign cfg.int_rdy    = cfg_tl.int_rdy;
  logic  db_msi_req;  // msi_doorbell's
  assign int_src.rd     = dma_msi_req[0];
  assign int_src.wr     = dma_msi_req[1];
  assign int_src.soc    = cfg.int_req | db_msi_req;
  assign cfg_tl.int_req = int_src.rd | int_src.wr | int_src.soc;

  // top_pkg's sizes (Sizes: one knob); the retry buffer checks its own
  if (PCIE_MPS_BYTES != 128 && PCIE_MPS_BYTES != 256 && PCIE_MPS_BYTES != 512) begin : g_mps_check
    $fatal(1, "PCIE_MPS_BYTES %0d: 128, 256 or 512", PCIE_MPS_BYTES);
  end
  if (TL_P_NEED_WORDS > 511) begin : g_tlq_check
    $fatal(
        1,
        "TL P queue: %0d words, one block RAM holds 511: a smaller DMA_RD_BUF_BYTES",
        TL_P_NEED_WORDS
    );
  end

  if (PLUS_DMA) begin : g_dma
    if (BAR0_SIZE_BITS < 16) begin : g_bar0_check
      $fatal(1, "PLUS_DMA: BAR0_SIZE_BITS must be 16 or more (DMA registers at 0x8000)");
    end
    if (DMA_TAGS < 2 || DMA_TAGS > 16 || (DMA_TAGS & (DMA_TAGS - 1)) != 0) begin : g_tags_check
      $fatal(1, "DMA_TAGS %0d: a power of 2, 2 to 16", DMA_TAGS);
    end
    if ((DMA_RD_BUF_DW & (DMA_RD_BUF_DW - 1)) != 0 || DMA_RD_BUF_DW < 2 * DMA_RD_MAX_DW
        || DMA_RD_BUF_DW > DMA_TAGS * DMA_RD_MAX_DW) begin : g_rdbuf_check
      $fatal(
          1,
          "DMA_RD_BUF_BYTES %0d: a power of 2, 2 to DMA_TAGS reads of DMA_RD_MAX_DW",
          DMA_RD_BUF_BYTES
      );
    end
    if (DMA_TX_BURST_BYTES < PCIE_MPS_BYTES) begin : g_turn_check
      $fatal(
          1,
          "DMA_TX_BURST_BYTES %0d: a largest MemWr (%0d) at least",
          DMA_TX_BURST_BYTES,
          PCIE_MPS_BYTES
      );
    end

    dma_top u_dma (
        .clk        (pclk),
        .rst_n      (core_rst_n),
        .cfg        (cfg_tl),
        .link_up    (dll_up),
        .msi_req    (dma_msi_req),
        .cpl_err    (dma_cpl_err),
        .rd_pend    (dma_rd_pend),
        .link_cnt   (link_cnt),
        .rx_tl      (tl_rx),
        .rx_dn      (dm_rx),
        .tx_tl      (tl_tx),
        .tx_tl_free (tl_free),
        .tx_dn      (dm_tx),
        .tx_dn_free (dm_free),
        .dma_src    (dma_src),
        .dma_snk    (dma_snk)
    );
  end
  else begin : g_no_dma
    // No requester, so every Completion is an Unexpected Completion (2.3.2).
    // One pulse a TLP, on its last beat, for AER. The TLP goes on and is
    // dropped below, by the firmware or at BAR0's hw_pio
    logic          cpl_unexp;
    core_rx_user_t rx_tuser;

    assign rx_tuser = core_rx_user_t'(tl_rx.tuser);

    always_ff @(posedge pclk or negedge core_rst_n) begin
      if (!core_rst_n) begin
        cpl_unexp <= 1'b0;
      end
      else begin
        cpl_unexp <= tl_rx.tvalid & tl_rx.tready & tl_rx.tlast & rx_tuser.cpl;
      end
    end

    always_comb begin
      dma_cpl_err            = '0;
      dma_cpl_err.unexpected = cpl_unexp;
    end

    // no DMA: the user's streams idle
    assign dma_src.tdata  = '0;
    assign dma_src.tkeep  = '1;
    assign dma_src.tuser  = '0;
    assign dma_src.tlast  = 1'b1;
    assign dma_src.tvalid = 1'b0;
    assign dma_snk.tready = 1'b0;

    logic unused_dma;
    assign unused_dma = ^{dma_src.tready, dma_snk.tdata, dma_snk.tkeep, dma_snk.tuser,
                          dma_snk.tlast, dma_snk.tvalid};

    assign dma_msi_req = '0;
    assign dma_rd_pend = 1'b0;
    assign dm_rx.tdata = tl_rx.tdata;
    assign dm_rx.tkeep = tl_rx.tkeep;
    assign dm_rx.tuser = tl_rx.tuser;
    assign dm_rx.tlast = tl_rx.tlast;
    assign dm_rx.tvalid = tl_rx.tvalid;
    assign tl_rx.tready = dm_rx.tready;
    assign tl_tx.tdata = dm_tx.tdata;
    assign tl_tx.tkeep = dm_tx.tkeep;
    assign tl_tx.tuser = dm_tx.tuser;
    assign tl_tx.tlast = dm_tx.tlast;
    assign tl_tx.tvalid = dm_tx.tvalid;
    assign dm_tx.tready = tl_tx.tready;
    assign dm_free = tl_free;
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
      .clk         (pclk),
      .rst_n       (core_rst_n),
      .id          (cfg.id),
      .max_payload (cfg_tl.dcommand.max_payload),
      .rx_tl       (dm_rx),
      .rx_br       (b2_rx),
      .tx_tl       (dm_tx),
      .tx_br       (b2_tx),
      .tx_tl_free  (dm_free),
      .tx_br_free  (b2_free),
      .soc         (bar2_soc)
  );

  hw_pio #(
      .ON            (PLUS_BAR1_PIO),
      .BAR           (1),
      .BAR_SIZE_BITS (BAR1_SIZE_BITS),
      .RAM_SIZE_KB   (BAR1_RAM_KB),
      .SOC_IF        (BAR1_SOC_IF)
  ) u_pio_bar1 (
      .clk         (pclk),
      .rst_n       (core_rst_n),
      .id          (cfg.id),
      .max_payload (cfg_tl.dcommand.max_payload),
      .rx_tl       (b2_rx),
      .rx_br       (b1_rx),
      .tx_tl       (b2_tx),
      .tx_br       (b1_tx),
      .tx_tl_free  (b2_free),
      .tx_br_free  (b1_free),
      .soc         (bar1_soc)
  );

  msi_doorbell u_msi_doorbell (
      .clk     (pclk),
      .rst_n   (core_rst_n),
      .id      (cfg.id),
      .msi_en  (cfg_tl.msi_en),
      .bme     (cfg_tl.bme),
      .msi_req (db_msi_req),
      .msi_rdy (cfg_tl.int_rdy),
      .pass    (hw_pass),
      .rx_tl   (b1_rx),
      .rx_pio  (d0_rx),
      .tx_db   (db_tx)
  );

  hw_pio #(
      .ON            (PLUS_BAR0_PIO),
      .BAR           (0),
      .BAR_SIZE_BITS (BAR0_SIZE_BITS),
      .RAM_SIZE_KB   (BAR0_RAM_KB),
      .SOC_IF        (BAR0_SOC_IF)
  ) u_pio_bar0 (
      .clk         (pclk),
      .rst_n       (core_rst_n),
      .id          (cfg.id),
      .max_payload (cfg_tl.dcommand.max_payload),
      .rx_tl       (d0_rx),
      .rx_br       (b0_rx),
      .tx_tl       (b1_tx),
      .tx_br       (b0_tx),
      .tx_tl_free  (b1_free),
      .tx_br_free  (b0_free),
      .soc         (bar0_soc)
  );

  // Below the hw_pio of BAR0: trn_bridge with the CPU. Without it no TLP goes
  // to or comes from trn_bridge, so synthesis removes it, and msi_doorbell's
  // MWr takes its place on TX
  if (PLUS_EDUBOS5) begin : g_cpu
    assign br_rx.tdata  = b0_rx.tdata;
    assign br_rx.tkeep  = b0_rx.tkeep;
    assign br_rx.tuser  = b0_rx.tuser;
    assign br_rx.tlast  = b0_rx.tlast;
    assign br_rx.tvalid = b0_rx.tvalid;
    assign b0_rx.tready = br_rx.tready;

    assign b0_tx.tdata  = br_tx.tdata;
    assign b0_tx.tkeep  = br_tx.tkeep;
    assign b0_tx.tuser  = br_tx.tuser;
    assign b0_tx.tlast  = br_tx.tlast;
    assign b0_tx.tvalid = br_tx.tvalid;
    assign br_tx.tready = b0_tx.tready;
    assign br_free      = b0_free;

    assign db_tx.tready = 1'b0;

    logic  unused;  // msi_doorbell's MWr: none with the CPU
    assign unused = ^{db_tx.tdata, db_tx.tkeep, db_tx.tuser, db_tx.tlast, db_tx.tvalid};
  end
  else begin : g_no_cpu
    assign br_rx.tdata  = b0_rx.tdata;
    assign br_rx.tkeep  = b0_rx.tkeep;
    assign br_rx.tuser  = '0;
    assign br_rx.tlast  = b0_rx.tlast;
    assign br_rx.tvalid = 1'b0;
    assign b0_rx.tready = 1'b1;

    assign b0_tx.tdata  = db_tx.tdata;
    assign b0_tx.tkeep  = db_tx.tkeep;
    assign b0_tx.tuser  = db_tx.tuser;
    assign b0_tx.tlast  = db_tx.tlast;
    assign b0_tx.tvalid = db_tx.tvalid;
    assign db_tx.tready = b0_tx.tready;
    assign br_tx.tready = 1'b0;
    assign br_free      = '0;

    logic unused;  // what is not taken: the rest of b0_rx, trn_bridge's TX
    assign unused = ^{b0_rx.tvalid, b0_rx.tuser, b0_free, br_rx.tready,
                      br_tx.tdata, br_tx.tkeep, br_tx.tuser, br_tx.tlast, br_tx.tvalid};
  end

  trn_top u_trn_bridge (
      .s_axis_tx  (s_axis_tx),
      .m_axis_rx  (m_axis_rx),
      .tx_tl      (br_tx),
      .rx_tl      (br_rx),
      .tx_free    (br_free),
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
