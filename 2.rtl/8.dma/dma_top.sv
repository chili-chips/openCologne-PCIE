// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_top: LitePCIe's DMA, one channel. PLUS_DMA puts it into pcie_core,
//   on TRN between the TL and the hw_pio blocks:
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
//   stream feeds the Writer. With 0, the Reader's data is dropped and the
//   Writer gets none.
//
//   DMA test (PLUS_DMA_TEST, dma_frame_test): its generator, when on, feeds
//   the Writer instead, and waits while the Writer is off; its checker, when
//   on, takes the Reader's stream.
//
//   Host addresses: 32 bits, or 64 with PLUS_DMA_ADDR64 (dma_addr_t), as
//   LitePCIe's address_width.
//
//   Sizes: MPS and MRRS from Device Control, clamped to the buffers: MPS to
//   PCIE_MPS_BYTES (the Writer), MRRS to 512 bytes (a dma_tags buffer).
//
//   MSI: LitePCIe's single vector (dma_csr), beside the firmware's MSI on
//   cfg_if.int_req. The TL sends it behind the posted TLPs queued before
//   the request (cpl_gen), so after the Writer's last MemWr. The DMA runs
//   on meanwhile.
//==========================================================================

module dma_top
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import dma_pkg::*;
(
    input  logic      clk,
    input  logic      rst_n,

    // the TL's sideband: our ID, enables, MPS and MRRS, the reads sent, NP credits
    cfg_if.mon        cfg,
    input  logic      link_up,
    output logic      msi_req,   // to cfg.int_req, held until cfg.int_rdy
    output cpl_err_t  cpl_err,   // failed reads, to the Status registers
    output logic      rd_pend,   // reads outstanding: Transactions Pending
    input  link_cnt_t link_cnt,  // link_counters, for the DMA test's record

    trn_rx_if.dst     rx_tl,     // from the TL
    trn_rx_if.src     rx_dn,     // requests on: hw_pio / trn_bridge
    trn_tx_if.src     tx_tl,     // to the TL
    trn_tx_if.dst     tx_dn      // from hw_pio / trn_bridge
);

  // ---- MPS and MRRS, in bytes ----------------------------------------------

  // the largest sizes the buffers take, as size codes: a 3-bit compare
  localparam pcie_size_e MPS_TOP  = pcie_size_e'($clog2(PCIE_MPS_BYTES / 128));
  localparam pcie_size_e MRRS_TOP = pcie_size_e'($clog2(DMA_MAX_DW * 4 / 128));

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

  trn_rx_if rx_cpl ();
  trn_rx_if rx_csr ();
  trn_tx_if tx_csr ();

  // The TL marks every beat of a TLP (rx_tl.cpl, rx_tl.dma_csr, from
  // tlp_rx), so no beat waits here, as in hw_pio. rx_tl.rdy is the chosen
  // way's rdy, in the same clock.
  assign rx_cpl.dat     = rx_tl.dat;
  assign rx_cpl.eof     = rx_tl.eof;
  assign rx_cpl.vld     = rx_tl.vld & rx_tl.cpl;
  assign rx_cpl.bar_hit = '0;
  assign rx_cpl.cpl     = 1'b1;
  assign rx_cpl.dma_csr = 1'b0;
  assign rx_csr.dat     = rx_tl.dat;
  assign rx_csr.eof     = rx_tl.eof;
  assign rx_csr.vld     = rx_tl.vld & rx_tl.dma_csr;
  assign rx_csr.bar_hit = '0;
  assign rx_csr.cpl     = 1'b0;
  assign rx_csr.dma_csr = 1'b1;
  assign rx_dn.dat      = rx_tl.dat;
  assign rx_dn.eof      = rx_tl.eof;
  assign rx_dn.vld      = rx_tl.vld & ~rx_tl.cpl & ~rx_tl.dma_csr;
  assign rx_dn.bar_hit  = rx_tl.bar_hit;
  assign rx_dn.cpl      = 1'b0;  // with the DMA in, no Completion reaches the SOC
  assign rx_dn.dma_csr  = 1'b0;
  assign rx_tl.rdy      = rx_tl.cpl ? rx_cpl.rdy : rx_tl.dma_csr ? rx_csr.rdy : rx_dn.rdy;

  // ---- Registers and MSI ---------------------------------------------------

  dma_chan_ctl_t r_ctl, w_ctl;  // each channel's registers
  dma_chan_sta_t r_sta, w_sta;
  logic r_irq, w_irq, loopback;
  logic ft_we;  // the DMA test's registers
  logic [8:0] ft_waddr, ft_raddr;
  logic [31:0] ft_wdata, ft_rdata;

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
      .irqs       ({w_irq, r_irq}),
      .msi_req    (msi_req),
      .msi_rdy    (cfg.int_rdy)
  );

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
        .rdata      (ft_rdata),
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
    assign ft_rdata = '0;
    assign gen_on = 1'b0;
    assign gen.tvalid = 1'b0;
    assign gen.tdata = '0;
    assign gen.tkeep = '1;
    assign gen.tuser = '0;
    assign gen.tlast = 1'b1;
    assign chk_on = 1'b0;
    assign chk.tready = 1'b1;
  end

  // The Writer's stream: the generator, while it is on (it waits while the
  // Writer is off, which would drop its words), else the loopback. The
  // Reader's: to the checker (it may halt it), or the loopback, or dropped
  assign chk.tvalid   = rd_out.tvalid & chk_on;
  assign chk.tdata    = rd_out.tdata;
  assign gen.tready   = wr_in.tready & w_ctl.enable;
  assign wr_in.tvalid = gen_on ? gen.tvalid : (rd_out.tvalid & loopback);
  assign wr_in.tdata  = gen_on ? gen.tdata  : rd_out.tdata;

  // a word a beat: no tkeep, tuser or tlast
  assign chk.tkeep    = '1;
  assign chk.tuser    = '0;
  assign chk.tlast    = 1'b1;
  assign wr_in.tkeep  = '1;
  assign wr_in.tuser  = '0;
  assign wr_in.tlast  = 1'b1;

  // ... so no block reads tlast
  logic unused_last;
  assign unused_last = ^{r_pc.tlast, w_pc.tlast, rd_req.tlast, mrd.tlast, rd_dat.tlast,
                         rd_out.tlast, wr_req.tlast, wr_dat.tlast};

  // the Reader's stream waits for the checker, or for the loopback
  always_comb begin
    if (chk_on) begin
      rd_out.tready = chk.tready;
    end
    else if (loopback && !gen_on) begin
      rd_out.tready = wr_in.tready;
    end
    else begin
      rd_out.tready = 1'b1;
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
  assign dn_dw0 = dw0_t'(rx_dn.dat[31:0]);
  assign dn_req = rx_dn.vld & rx_dn.rdy & dn_first & ~tlp_has_data(dn_dw0);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      dn_first <= 1'b1;
    end
    else if (rx_dn.vld && rx_dn.rdy) begin
      dn_first <= rx_dn.eof;
    end
  end

  dma_tx #(
      .BURST   (DMA_TX_BURST),
      .WINDOW  (DMA_TX_WINDOW),
      .BACKLOG (DMA_TX_BACKLOG)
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
      .tx_dn      (tx_dn)
  );

endmodule : dma_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
