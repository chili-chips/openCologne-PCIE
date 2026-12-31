// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_top: LitePCIe's DMA, one channel. PLUS_DMA puts it into pcie_core,
//   on the TLP streams (axis_if, trn_pkg) between the TL and the hw_pio
//   blocks:
//
//     TL --rx_tl--+--rx_dn--> hw_pio --> trn_bridge
//                 |  `--> dma_csr (BAR0 0x8000-0xFFFF): registers, MSI
//                 `-----> dma_tags (Completions) --> Reader
//     TL <--tx_tl-- dma_tx <--tx_dn-- hw_pio <-- trn_bridge
//                    ^-- MRd (dma_tags), MemWr (Writer), CplD (dma_csr)
//
//   Reader: descriptor table -> MRds through dma_tags -> stream.
//   Writer: stream -> MemWr, split at Max_Payload_Size.
//
//   Loopback (pcie_dma0 loopback = 1, as dma_test sets it): the Reader's
//   stream feeds the Writer. With 0, both streams are the user's, as in
//   LitePCIe: the Reader's data goes out on dma_src, and the Writer takes
//   dma_snk (axis_if, a 64-bit word a beat).
//
//   DMA test (PLUS_DMA_TEST, dma_frame_test): its generator, when on, feeds
//   the Writer instead, and waits while the Writer is off; its checker, when
//   on, takes the Reader's stream.
//
//   Host addresses: 32 bits, or 64 with PLUS_DMA_ADDR64 (dma_addr_t), as
//   LitePCIe's address_width.
//
//   Sizes: MPS and MRRS from Device Control, clamped to the buffers: MPS to
//   PCIE_MPS_BYTES (the Writer), MRRS to DMA_RD_MAX_DW (a dma_tags slot). The
//   Reader's reads are MRRS long, and dma_tags cuts its buffer into slots
//   of MRRS.
//
//   MSI: LitePCIe's single vector (dma_csr), beside the firmware's MSI on
//   cfg_if.int_req. The TL sends it behind the posted TLPs queued before
//   the request (cpl_gen), so after the Writer's last MemWr. The DMA runs
//   on meanwhile. A Writer stop or start clears its dropped data there.
//==========================================================================

module dma_top
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import dma_pkg::*;
(
    input  logic       clk,
    input  logic       rst_n,
    // the SPI tap's SPI side, which lives through a link down
    input  logic       mac_rst_n,

    // the TL's sideband: our ID, enables, MPS and MRRS, the reads sent, NP credits
    cfg_if.mon         cfg,
    input  logic       link_up,
    output msi_src_t   msi,         // rd, wr: to cfg.int_req, until cfg.int_rdy; soc 0
    output cpl_err_t   cpl_err,     // failed reads, to the Status registers
    output logic       rd_pend,     // reads outstanding: Transactions Pending
    input  link_cnt_t  link_cnt,    // link_counters, for the DMA test's record

    axis_if.slave      rx_tl,       // from the TL; tuser: core_rx_user_t
    axis_if.master     rx_dn,       // requests on: hw_pio / trn_bridge
    axis_if.master     tx_tl,       // to the TL
    axis_if.slave      tx_dn,       // from hw_pio / trn_bridge
    input  trn_words_t tx_tl_free,  // the TL's free TX beats (tl_top tx_free)
    output trn_words_t tx_dn_free,  // ... as the blocks below may see them

    // the user's streams (loopback 0), DMA_WORD_W a beat, no tuser or tlast
    axis_if.master     dma_src,     // the Reader's data, to the user
    axis_if.slave      dma_snk      // the Writer's data, from the user
);

  // ---- MPS and MRRS, in bytes ----------------------------------------------

  // the largest sizes the buffers take, as size codes: a 3-bit compare
  localparam pcie_size_e MPS_TOP  = pcie_size_e'($clog2(PCIE_MPS_BYTES / 128));
  localparam pcie_size_e MRRS_TOP = pcie_size_e'($clog2(DMA_RD_MAX_DW * 4 / 128));

  logic [12:0] mps_bytes;
  logic [12:0] mrrs_bytes;
  pcie_size_e mps_sz, mrrs_sz;  // clamped

  always_comb begin
    mps_sz  = cfg.dcommand.max_payload;
    mrrs_sz = cfg.dcommand.max_read_req;
    if (mps_sz > MPS_TOP) begin
      mps_sz = MPS_TOP;
    end
    if (mrrs_sz > MRRS_TOP) begin
      mrrs_sz = MRRS_TOP;
    end
  end

  assign mps_bytes  = pcie_size_bytes(mps_sz);
  assign mrrs_bytes = pcie_size_bytes(mrrs_sz);

  // ---- RX: Completions, register requests, the rest -------------------------

  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W ($bits(core_rx_user_t))
  ) rx_cpl ();
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W ($bits(core_rx_user_t))
  ) rx_csr ();
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W (CORE_TX_USER_W)
  ) tx_csr ();

  localparam core_rx_user_t CPL_TUSER = '{dma_csr: 1'b0, cpl: 1'b1, bar_hit: '0};
  localparam core_rx_user_t CSR_TUSER = '{dma_csr: 1'b1, cpl: 1'b0, bar_hit: '0};

  core_rx_user_t rx_tuser;  // the TLP's flags
  core_rx_user_t dn_tuser;  // ... as the blocks below see them

  assign rx_tuser = core_rx_user_t'(rx_tl.tuser);
  always_comb begin
    dn_tuser         = rx_tuser;
    dn_tuser.cpl     = 1'b0;  // with the DMA in, no Completion reaches the SOC
    dn_tuser.dma_csr = 1'b0;
  end

  // The TL marks every beat of a TLP (cpl, dma_csr in tuser, from tlp_rx),
  // so no beat waits here, as in hw_pio. rx_tl.tready is the chosen way's
  // tready, in the same clock.
  assign rx_cpl.tdata = rx_tl.tdata;
  assign rx_cpl.tkeep = rx_tl.tkeep;
  assign rx_cpl.tuser = CPL_TUSER;
  assign rx_cpl.tlast = rx_tl.tlast;
  assign rx_cpl.tvalid = rx_tl.tvalid & rx_tuser.cpl;
  assign rx_csr.tdata = rx_tl.tdata;
  assign rx_csr.tkeep = rx_tl.tkeep;
  assign rx_csr.tuser = CSR_TUSER;
  assign rx_csr.tlast = rx_tl.tlast;
  assign rx_csr.tvalid = rx_tl.tvalid & rx_tuser.dma_csr;
  assign rx_dn.tdata = rx_tl.tdata;
  assign rx_dn.tkeep = rx_tl.tkeep;
  assign rx_dn.tuser = dn_tuser;
  assign rx_dn.tlast = rx_tl.tlast;
  assign rx_dn.tvalid = rx_tl.tvalid & ~rx_tuser.cpl & ~rx_tuser.dma_csr;
  assign rx_tl.tready  = rx_tuser.cpl ? rx_cpl.tready
                       : rx_tuser.dma_csr ? rx_csr.tready : rx_dn.tready;

  // ---- Registers and MSI ---------------------------------------------------

  dma_chan_ctl_t r_ctl, w_ctl;  // each channel's registers
  dma_chan_sta_t r_sta, w_sta;
  logic        r_irq, w_irq, loopback;
  logic [1:0]  msi_req;  // dma_csr's: [0] Reader, [1] Writer
  logic        wr_drop;  // the TL dropped a MemWr, the DMA's or the SOC's: bme_drops
  assign       wr_drop = cfg.wr_drop.dma | cfg.wr_drop.soc;
  logic        ft_we;  // the DMA test's registers
  logic [8:0]  ft_waddr, ft_raddr;
  logic [31:0] ft_wdata, ft_rdata, test_rdata, tap_rdata;

  dma_csr u_csr (
      .clk        (clk),
      .rst_n      (rst_n),
      .id         (cfg.id),
      .link_up    (link_up),
      .msi_en     (cfg.msi_en),
      .bme        (cfg.bme),
      .mrrs_bytes (mrrs_bytes),
      .mps_bytes  (mps_bytes),
      .rx         (rx_csr),
      .tx         (tx_csr),
      .w_ctl      (w_ctl),
      .w_sta      (w_sta),
      .r_ctl      (r_ctl),
      .r_sta      (r_sta),
      .loopback   (loopback),
      .ft_we      (ft_we),
      .ft_waddr   (ft_waddr),
      .ft_wdata   (ft_wdata),
      .ft_raddr   (ft_raddr),
      .ft_rdata   (ft_rdata),
      .cpl_err    (cpl_err),
      .wr_drop    (wr_drop),
      .rd_drop    (cfg.rd_drop),
      .irqs       ({w_irq, r_irq}),
      .msi_req    (msi_req),
      .msi_rdy    (cfg.int_rdy)
  );

  // The Writer stopped or started: the TL forgets its dropped data (cpl_gen lost)
  logic w_on;  // w_ctl.enable a clock ago

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      w_on <= 1'b0;
    end
    else begin
      w_on <= w_ctl.enable;
    end
  end

  always_comb begin
    msi            = '0;
    msi.rd         = msi_req[0];
    msi.wr         = msi_req[1];
    msi.wr_restart = w_ctl.enable ^ w_on;
  end

  // ---- Descriptor tables -----------------------------------------------------

  // the streams: a dma_pkg struct a beat (DMA_*_W)
  axis_if #(.DATA_W (DMA_PIECE_W)) r_pc ();  // the next piece, to the Reader
  axis_if #(.DATA_W (DMA_PIECE_W)) w_pc ();  // ... to the Writer
  logic r_ret, r_ret_first, w_ret, w_ret_first;

  dma_table #(
      .DEPTH (DMA_TABLE_DEPTH)
  ) u_rtab (
      .clk          (clk),
      .rst_n        (rst_n),
      .max_bytes    (mrrs_bytes),
      .ctl          (r_ctl),
      .loop_status  (r_sta.loop_status),
      .level        (r_sta.level),
      .m_axis_pc    (r_pc),
      .retire       (r_ret),
      .retire_first (r_ret_first)
  );

  dma_table #(
      .DEPTH (DMA_TABLE_DEPTH)
  ) u_wtab (
      .clk          (clk),
      .rst_n        (rst_n),
      .max_bytes    (mps_bytes),
      .ctl          (w_ctl),
      .loop_status  (w_sta.loop_status),
      .level        (w_sta.level),
      .m_axis_pc    (w_pc),
      .retire       (w_ret),
      .retire_first (w_ret_first)
  );

  // ---- Reader ------------------------------------------------------------------

  axis_if #(.DATA_W (DMA_REQ_W)) rd_req ();  // reads, to dma_tags
  axis_if #(.DATA_W (DMA_MRD_W)) mrd ();  // ... as MRds with a tag, to dma_tx
  axis_if #(.DATA_W (DMA_RD_W)) rd_dat ();  // their data, back to the Reader
  axis_if #(.DATA_W (DMA_WORD_W)) rd_out ();  // the Reader's stream

  dma_reader #(
      .TAGS (DMA_TAGS)
  ) u_reader (
      .clk          (clk),
      .rst_n        (rst_n),
      .enable       (r_ctl.enable),
      .idle         (r_sta.idle),
      .s_axis_pc    (r_pc),
      .retire       (r_ret),
      .retire_first (r_ret_first),
      .irq          (r_irq),
      .m_axis_req   (rd_req),
      .s_axis_rd    (rd_dat),
      .m_axis_dma   (rd_out)
  );

  // The Completion Timeout runs unless disabled, even with Bus Master Enable
  // 0: it covers requests outstanding (2.8; timer start: dma_tags)
  logic  to_en;
  assign to_en = ~cfg.cto_dis;

  dma_tags #(
      .TAGS (DMA_TAGS),
      .TO_W (DMA_TO_W)
  ) u_tags (
      .clk        (clk),
      .rst_n      (rst_n),
      .id         (cfg.id),
      .mrrs_bytes (mrrs_bytes),
      .to_en      (to_en),
      .sent       (cfg.rd_sent),
      .sent_drop  (cfg.rd_drop),
      .sent_tag   (cfg.rd_tag),
      .s_axis_req (rd_req),
      .m_axis_mrd (mrd),
      .cpl        (rx_cpl),
      .m_axis_rd  (rd_dat),
      .pend       (rd_pend),
      .cpl_err    (cpl_err)
  );

  // ---- Loopback, Writer ------------------------------------------------------

  axis_if #(.DATA_W (DMA_WORD_W)) wr_in ();  // the Writer's stream
  axis_if #(.DATA_W (DMA_REQ_W)) wr_req ();  // its MemWrs, to dma_tx ...
  axis_if #(.DATA_W (DMA_WORD_W)) wr_dat ();  // ... and their data

  // the DMA test: its generator before the Writer, its checker after the Reader
  axis_if #(.DATA_W (DMA_WORD_W)) gen ();
  axis_if #(.DATA_W (DMA_WORD_W)) chk ();
  logic gen_on, chk_on;

  if (PLUS_DMA_TEST) begin : g_test
    // The Reader's retire comes with its buffer's last word on the stream:
    // the checker's buffer marks
    dma_frame_test u_test (
        .clk        (clk),
        .rst_n      (rst_n),
        .we         (ft_we),
        .waddr      (ft_waddr),
        .wdata      (ft_wdata),
        .raddr      (ft_raddr),
        .rdata      (test_rdata),
        .gen_on     (gen_on),
        .m_axis_gen (gen),
        .chk_on     (chk_on),
        .chk_last   (r_ret),
        .s_axis_chk (chk),
        .lnk        (link_cnt)
    );
  end
  else begin : g_no_test
    logic unused;  // the bank's writes: nothing there
    assign unused       = ^{ft_we, ft_waddr, ft_wdata, ft_raddr, gen.tready, chk.tvalid, chk.tdata,
                            chk.tkeep, chk.tuser, chk.tlast, link_cnt};
    assign test_rdata = '0;
    assign gen_on = 1'b0;
    assign gen.tvalid = 1'b0;
    assign gen.tdata = '0;
    assign gen.tkeep = '1;
    assign gen.tuser = '0;
    assign gen.tlast = 1'b1;
    assign chk_on = 1'b0;
    assign chk.tready = 1'b1;
  end

  // The SPI tap (PLUS_DMA_SPI): a copy of each word the loopback moves. Its
  // rdy holds the loopback while its FIFO is full. Its registers sit in the
  // test's bank, above the test's: ft_rdata is the OR of both
  logic  tap_vld;
  logic  tap_rdy;
  assign tap_vld = rd_out.tvalid & wr_in.tready & loopback & ~gen_on & ~chk_on;

  if (PLUS_DMA_SPI) begin : g_tap
    dma_spi_tap u_tap (
        .clk       (clk),
        .rst_n     (rst_n),
        .spi_rst_n (mac_rst_n),
        .link_up   (link_up),
        .vld       (tap_vld),
        .dat       (rd_out.tdata),
        .rdy       (tap_rdy),
        .we        (ft_we),
        .waddr     (ft_waddr),
        .wdata     (ft_wdata),
        .raddr     (ft_raddr),
        .rdata     (tap_rdata)
    );
  end
  else begin : g_no_tap
    logic  unused;
    assign unused    = tap_vld & mac_rst_n;
    assign tap_rdy   = 1'b1;
    assign tap_rdata = '0;
  end

  assign ft_rdata       = test_rdata | tap_rdata;

  // The Writer's stream: the generator, while it is on (it waits while the
  // Writer is off, which would drop its words), else the loopback, else the
  // user's dma_snk (it waits likewise). The Reader's: to the checker (it may
  // halt it), or the loopback, or the user's dma_src
  assign chk.tvalid     = rd_out.tvalid & chk_on;
  assign chk.tdata      = rd_out.tdata;
  assign gen.tready     = wr_in.tready & w_ctl.enable;
  assign dma_snk.tready = ~gen_on & ~loopback & wr_in.tready & w_ctl.enable;
  assign dma_src.tvalid = rd_out.tvalid & ~chk_on & ~loopback;
  assign dma_src.tdata  = rd_out.tdata;

  always_comb begin
    if (gen_on) begin
      wr_in.tvalid = gen.tvalid;
      wr_in.tdata  = gen.tdata;
    end
    else if (loopback) begin
      wr_in.tvalid = rd_out.tvalid & tap_rdy;
      wr_in.tdata  = rd_out.tdata;
    end
    else begin
      wr_in.tvalid = dma_snk.tvalid & w_ctl.enable;
      wr_in.tdata  = dma_snk.tdata;
    end
  end

  // a word a beat: no tkeep, tuser or tlast
  assign chk.tkeep     = '1;
  assign chk.tuser     = '0;
  assign chk.tlast     = 1'b1;
  assign wr_in.tkeep   = '1;
  assign wr_in.tuser   = '0;
  assign wr_in.tlast   = 1'b1;
  assign dma_src.tkeep = '1;
  assign dma_src.tuser = '0;
  assign dma_src.tlast = 1'b1;

  // ... so no block reads tlast
  logic unused_last;
  assign unused_last = ^{r_pc.tlast, w_pc.tlast, rd_req.tlast, mrd.tlast, rd_dat.tlast,
                         rd_out.tlast, wr_req.tlast, wr_dat.tlast,
                         dma_snk.tkeep, dma_snk.tuser, dma_snk.tlast};

  // the Reader's stream waits for the checker, the loopback or the user
  always_comb begin
    if (chk_on) begin
      rd_out.tready = chk.tready;
    end
    else if (loopback && !gen_on) begin
      rd_out.tready = wr_in.tready & tap_rdy;
    end
    else if (loopback) begin
      rd_out.tready = 1'b1;  // the generator feeds the Writer: dropped
    end
    else begin
      rd_out.tready = dma_src.tready;
    end
  end

  dma_writer #(
      .FIFO_DEPTH (DMA_FIFO_DEPTH)
  ) u_writer (
      .clk          (clk),
      .rst_n        (rst_n),
      .enable       (w_ctl.enable),
      .clr          (w_ctl.reset_stb),
      .idle         (w_sta.idle),
      .s_axis_pc    (w_pc),
      .retire       (w_ret),
      .retire_first (w_ret_first),
      .irq          (w_irq),
      .s_axis_dma   (wr_in),
      .m_axis_wr    (wr_req),
      .m_axis_wd    (wr_dat)
  );

  // ---- TX ----------------------------------------------------------------------

  // A read goes to the blocks below: they will want the Tx side for its CplDs
  dw0_t dn_dw0;
  logic  dn_first;  // the next beat down is a TLP's first
  logic  dn_req;
  assign dn_dw0 = dw0_t'(rx_dn.tdata[31:0]);
  assign dn_req = rx_dn.tvalid & rx_dn.tready & dn_first & ~tlp_has_data(dn_dw0);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      dn_first <= 1'b1;
    end
    else if (rx_dn.tvalid && rx_dn.tready) begin
      dn_first <= rx_dn.tlast;
    end
  end

  dma_tx #(
      .BURST       (DMA_TX_BURST),
      .BURST_BYTES (DMA_TX_BURST_BYTES),
      .WINDOW      (DMA_TX_WINDOW),
      .BACKLOG     (DMA_TX_BACKLOG)
  ) u_tx (
      .clk        (clk),
      .rst_n      (rst_n),
      .id         (cfg.id),
      .bme        (cfg.bme),
      .dn_req     (dn_req),
      .fc_nph     (cfg.fc_nph),
      .nph_in     (cfg.nph_in),
      .s_axis_mrd (mrd),
      .s_axis_wr  (wr_req),
      .s_axis_wd  (wr_dat),
      .tx_csr     (tx_csr),
      .tx_tl      (tx_tl),
      .tx_tl_free (tx_tl_free),
      .tx_dn      (tx_dn),
      .tx_dn_free (tx_dn_free)
  );

endmodule : dma_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
