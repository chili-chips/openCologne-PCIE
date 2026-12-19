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
//   stream feeds the Writer. With 0, both streams are the user's, as in
//   LitePCIe: the Reader's data goes out on usr_src, and the Writer takes 
//   usr_snk.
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
(
    input  logic              clk,
    input  logic              rst_n,

<<<<<<< HEAD
    input  pcie_id_t         id,            // cfg.id: Requester and Completer ID
    input  logic             link_up,
    input  logic             msi_en,        // cfg.msi_en
    input  logic             bme,           // cfg.bme
    input  pcie_size_e       max_payload,   // cfg.dcommand: Max_Payload_Size
    input  pcie_size_e       max_read_req,  // and Max_Read_Request_Size
    output logic             msi_req,       // to cfg.int_req, held until msi_rdy
    input  logic             msi_rdy,       // cfg.int_rdy
    input  logic             cto_dis,       // Completion Timeout Disable (Device Control 2)
    input  logic             rd_sent,       // cfg.rd_sent: a MemRd went to the link ...
    input  logic             rd_drop,       // ... or was dropped (cfg.rd_drop)
    input  logic       [7:0] rd_tag,        // ... with this Tag
    input  logic       [7:0] fc_nph,        // cfg.fc_nph: NP header credits for a read
    output cpl_err_t         cpl_err,       // failed reads, to the Status registers
    output logic             rd_pend,       // reads outstanding: Transactions Pending
=======
    input  pcie_id_t          id,            // cfg.id: Requester and Completer ID
    input  logic              link_up,
    input  logic              msi_en,        // cfg.msi_en
    input  logic              bme,           // cfg.bme
    input  pcie_size_e        max_payload,   // cfg.dcommand: Max_Payload_Size
    input  pcie_size_e        max_read_req,  // and Max_Read_Request_Size
    output logic              msi_req,       // to cfg.int_req, held until msi_rdy
    input  logic              msi_rdy,       // cfg.int_rdy
    input  logic              cto_dis,       // Completion Timeout Disable (Device Control 2)
    input  logic              rd_sent,       // cfg.rd_sent: a MemRd went to the link ...
    input  logic       [7:0]  rd_tag,        // ... with this Tag
    output cpl_err_t          cpl_err,       // failed reads, to the Status registers
    output logic              rd_pend,       // reads outstanding: Transactions Pending
>>>>>>> af9d9cd (DMA now can send data to LiteX)

    trn_rx_if.dst             rx_tl,         // from the TL
    trn_rx_if.src             rx_dn,         // requests on: hw_pio / trn_bridge
    trn_tx_if.src             tx_tl,         // to the TL
    trn_tx_if.dst             tx_dn,         // from hw_pio / trn_bridge

    // The user's streams (loopback 0)
    output logic              usr_src_vld,   // the Reader's data, to the user
    input  logic              usr_src_rdy,
    output logic       [63:0] usr_src_dat,
    input  logic              usr_snk_vld,   // the Writer's data, from the user
    output logic              usr_snk_rdy,
    input  logic       [63:0] usr_snk_dat
);

  // its settings: top_pkg DMA_*, passed to its blocks here
  localparam int CW = $clog2(DMA_MAX_DW) + 1;  // a DW count, 0 .. DMA_MAX_DW

  // ---- MPS and MRRS, in bytes ----------------------------------------------

  logic [12:0] mps_bytes;
  logic [12:0] mrrs_bytes;

  always_comb begin
    unique case (max_payload)
      SZ_128B: mps_bytes = 13'd128;
      default: mps_bytes = 13'(PCIE_MPS_BYTES);
    endcase
    unique case (max_read_req)
      SZ_128B: mrrs_bytes = 13'd128;
      SZ_256B: mrrs_bytes = 13'd256;
      default: mrrs_bytes = 13'(DMA_MAX_DW * 4);
    endcase
  end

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

  logic [31:0] r_value_hi, r_value_lo, w_value_hi, w_value_lo;
  logic [31:0] r_addr_msb, w_addr_msb;  // table_we: address [63:32]
  logic r_we_stb, r_loop_prog_n, r_reset_stb, r_enable;
  logic w_we_stb, w_loop_prog_n, w_reset_stb, w_enable;
  logic [31:0] r_loop_status, w_loop_status;
  dma_level_t r_level, w_level;
  logic r_idle, w_idle, r_irq, w_irq, loopback;
  logic unexpected;  // an Unexpected Completion
  logic ft_we;  // the DMA test's registers
  logic [8:0] ft_waddr, ft_raddr;
  logic [31:0] ft_wdata, ft_rdata;

  dma_csr u_csr (
      .clk           (clk),
      .rst_n         (rst_n),
      .completer_id  (id),
      .link_up       (link_up),
      .msi_enabled   (msi_en),
      .bme           (bme),
      .mrrs_bytes    (mrrs_bytes),
      .mps_bytes     (mps_bytes),
      .rx            (rx_csr),
      .tx            (tx_csr),
      .w_value_hi    (w_value_hi),
      .w_value_lo    (w_value_lo),
      .w_addr_msb    (w_addr_msb),
      .w_we_stb      (w_we_stb),
      .w_loop_prog_n (w_loop_prog_n),
      .w_reset_stb   (w_reset_stb),
      .w_enable      (w_enable),
      .w_loop_status (w_loop_status),
      .w_level       (w_level),
      .w_idle        (w_idle),
      .r_value_hi    (r_value_hi),
      .r_value_lo    (r_value_lo),
      .r_addr_msb    (r_addr_msb),
      .r_we_stb      (r_we_stb),
      .r_loop_prog_n (r_loop_prog_n),
      .r_reset_stb   (r_reset_stb),
      .r_enable      (r_enable),
      .r_loop_status (r_loop_status),
      .r_level       (r_level),
      .r_idle        (r_idle),
      .loopback      (loopback),
      .ft_we         (ft_we),
      .ft_waddr      (ft_waddr),
      .ft_wdata      (ft_wdata),
      .ft_raddr      (ft_raddr),
      .ft_rdata      (ft_rdata),
      .cpl_err       (cpl_err),
      .unexpected    (unexpected),
      .irqs          ({w_irq, r_irq}),
      .msi_req       (msi_req),
      .msi_rdy       (msi_rdy)
  );

  // ---- Descriptor tables -----------------------------------------------------

  logic r_pvld, r_prdy, r_plast, r_pirq, r_pfirst, r_ret, r_ret_first;
  logic w_pvld, w_prdy, w_plast, w_pirq, w_pfirst, w_ret, w_ret_first;
  dma_addr_t r_paddr, w_paddr;
  logic [9:0] r_pwords, w_pwords;

  dma_table #(
      .DEPTH (DMA_TABLE_DEPTH)
  ) u_rtab (
      .clk          (clk),
      .rst_n        (rst_n),
      .max_bytes    (mrrs_bytes),
      .value_hi     (r_value_hi),
      .value_lo     (r_value_lo),
      .addr_msb     (r_addr_msb),
      .we_stb       (r_we_stb),
      .loop_prog_n  (r_loop_prog_n),
      .reset_stb    (r_reset_stb),
      .loop_status  (r_loop_status),
      .level        (r_level),
      .pc_vld       (r_pvld),
      .pc_rdy       (r_prdy),
      .pc_addr      (r_paddr),
      .pc_words     (r_pwords),
      .pc_last      (r_plast),
      .pc_irq_dis   (r_pirq),
      .pc_first     (r_pfirst),
      .retire       (r_ret),
      .retire_first (r_ret_first)
  );

  dma_table #(
      .DEPTH (DMA_TABLE_DEPTH)
  ) u_wtab (
      .clk          (clk),
      .rst_n        (rst_n),
      .max_bytes    (mps_bytes),
      .value_hi     (w_value_hi),
      .value_lo     (w_value_lo),
      .addr_msb     (w_addr_msb),
      .we_stb       (w_we_stb),
      .loop_prog_n  (w_loop_prog_n),
      .reset_stb    (w_reset_stb),
      .loop_status  (w_loop_status),
      .level        (w_level),
      .pc_vld       (w_pvld),
      .pc_rdy       (w_prdy),
      .pc_addr      (w_paddr),
      .pc_words     (w_pwords),
      .pc_last      (w_plast),
      .pc_irq_dis   (w_pirq),
      .pc_first     (w_pfirst),
      .retire       (w_ret),
      .retire_first (w_ret_first)
  );

  // ---- Reader ------------------------------------------------------------------

  logic q_vld, q_rdy, t_vld, t_rdy, t_last, t_err;
  dma_addr_t          q_addr;
  logic      [CW-1:0] q_dw;
  logic      [  63:0] t_dat;
  logic s_vld, s_rdy;
  logic [63:0] s_dat;
  logic mrd_vld, mrd_rdy;
  dma_addr_t          mrd_addr;
  logic      [CW-1:0] mrd_dw;
  logic      [   7:0] mrd_tag;

  dma_reader #(
      .TAGS   (DMA_TAGS),
      .MAX_DW (DMA_MAX_DW)
  ) u_reader (
      .clk          (clk),
      .rst_n        (rst_n),
      .enable       (r_enable),
      .idle         (r_idle),
      .pc_vld       (r_pvld),
      .pc_rdy       (r_prdy),
      .pc_addr      (r_paddr),
      .pc_words     (r_pwords),
      .pc_last      (r_plast),
      .pc_irq_dis   (r_pirq),
      .pc_first     (r_pfirst),
      .retire       (r_ret),
      .retire_first (r_ret_first),
      .irq          (r_irq),
      .req_vld      (q_vld),
      .req_rdy      (q_rdy),
      .req_addr     (q_addr),
      .req_dw       (q_dw),
      .t_vld        (t_vld),
      .t_rdy        (t_rdy),
      .t_dat        (t_dat),
      .t_last       (t_last),
      .t_err        (t_err),
      .src_vld      (s_vld),
      .src_rdy      (s_rdy),
      .src_dat      (s_dat)
  );

  // The Completion Timeout runs unless disabled, even with Bus Master Enable
  // 0: it covers requests outstanding (2.8; timer start: dma_tags)
  logic  to_en;
  assign to_en = ~cto_dis;

  dma_tags #(
      .TAGS   (DMA_TAGS),
      .MAX_DW (DMA_MAX_DW),
      .TO_W   (DMA_TO_W)
  ) u_tags (
      .clk        (clk),
      .rst_n      (rst_n),
      .id         (id),
      .to_en      (to_en),
      .sent       (rd_sent),
      .sent_drop  (rd_drop),
      .sent_tag   (rd_tag),
      .req_vld    (q_vld),
      .req_rdy    (q_rdy),
      .req_addr   (q_addr),
      .req_dw     (q_dw),
      .mrd_vld    (mrd_vld),
      .mrd_rdy    (mrd_rdy),
      .mrd_addr   (mrd_addr),
      .mrd_dw     (mrd_dw),
      .mrd_tag    (mrd_tag),
      .cpl        (rx_cpl),
      .out_vld    (t_vld),
      .out_rdy    (t_rdy),
      .out_dat    (t_dat),
      .out_last   (t_last),
      .out_err    (t_err),
      .pend       (rd_pend),
      .cpl_err    (cpl_err),
      .unexpected (unexpected)
  );

  // ---- Loopback, Writer ------------------------------------------------------

  logic k_vld, k_rdy;
  logic [63:0] k_dat;
  logic wr_vld, wr_rdy, wd_vld, wd_rdy;
  dma_addr_t          wr_addr;
  logic      [CW-1:0] wr_dw;
  logic      [  63:0] wd_dat;

  // the DMA test: its generator before the Writer, its checker after the Reader
  logic gen_on, gen_vld, gen_rdy, chk_on, chk_vld;
  logic [63:0] gen_dat;

  if (PLUS_DMA_TEST) begin : g_test
    dma_frame_test u_test (
        .clk     (clk),
        .rst_n   (rst_n),
        .we      (ft_we),
        .waddr   (ft_waddr),
        .wdata   (ft_wdata),
        .raddr   (ft_raddr),
        .rdata   (ft_rdata),
        .gen_on  (gen_on),
        .gen_vld (gen_vld),
        .gen_rdy (gen_rdy),
        .gen_dat (gen_dat),
        .chk_on  (chk_on),
        .chk_vld (chk_vld),
        .chk_dat (s_dat)
    );
  end
  else begin : g_no_test
    logic  unused;  // the bank's writes: nothing there
    assign unused   = ^{ft_we, ft_waddr, ft_wdata, ft_raddr, gen_rdy, chk_vld};
    assign ft_rdata = '0;
    assign gen_on   = 1'b0;
    assign gen_vld  = 1'b0;
    assign gen_dat  = '0;
    assign chk_on   = 1'b0;
  end

  // The Writer's stream: the generator, while it is on, else the loopback, else the user's usr_snk.
  // The Reader's: to the checker, or the loopback, or the user's usr_src
  assign chk_vld = s_vld & chk_on;  // check on and slave stream valid
  assign gen_rdy = k_rdy & w_enable;  // master ready for generator
  assign k_vld = gen_on ? gen_vld : loopback ? s_vld : (usr_snk_vld & w_enable);  // master valid
  assign k_dat = gen_on ? gen_dat : loopback ? s_dat : usr_snk_dat;  // master data
  assign usr_snk_rdy = ~gen_on & ~loopback & k_rdy & w_enable;  // master ready for user
  assign usr_src_vld = s_vld & ~chk_on & ~loopback;  // slave valid for user
  assign usr_src_dat = s_dat;
  assign s_rdy = chk_on ? 1'b1 : loopback ? (gen_on | k_rdy) : usr_src_rdy;  // slave ready

  dma_writer #(
      .FIFO_DEPTH (DMA_FIFO_DEPTH),
      .MAX_DW     (DMA_MAX_DW)
  ) u_writer (
      .clk          (clk),
      .rst_n        (rst_n),
      .enable       (w_enable),
      .clr          (w_reset_stb),
      .idle         (w_idle),
      .pc_vld       (w_pvld),
      .pc_rdy       (w_prdy),
      .pc_addr      (w_paddr),
      .pc_words     (w_pwords),
      .pc_last      (w_plast),
      .pc_irq_dis   (w_pirq),
      .pc_first     (w_pfirst),
      .retire       (w_ret),
      .retire_first (w_ret_first),
      .irq          (w_irq),
      .snk_vld      (k_vld),
      .snk_rdy      (k_rdy),
      .snk_dat      (k_dat),
      .wr_vld       (wr_vld),
      .wr_rdy       (wr_rdy),
      .wr_addr      (wr_addr),
      .wr_dw        (wr_dw),
      .wd_vld       (wd_vld),
      .wd_rdy       (wd_rdy),
      .wd_dat       (wd_dat)
  );

  // ---- TX ----------------------------------------------------------------------

  // A read goes to the blocks below: they will want the Tx side for its CplDs
  dw0_t dn_dw0;
  logic  dn_first;  // the next beat down is a TLP's first
  logic  dn_req;
  assign dn_dw0 = dw0_t'(rx_dn.dat[31:0]);
  assign dn_req = rx_dn.vld & rx_dn.rdy & dn_first & ~dn_dw0.fmt[1];
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      dn_first <= 1'b1;
    end
    else if (rx_dn.vld && rx_dn.rdy) begin
      dn_first <= rx_dn.eof;
    end
  end

  dma_tx #(
      .MAX_DW  (DMA_MAX_DW),
      .BURST   (DMA_TX_BURST),
      .WINDOW  (DMA_TX_WINDOW),
      .BACKLOG (DMA_TX_BACKLOG)
  ) u_tx (
      .clk          (clk),
      .rst_n        (rst_n),
      .requester_id (id),
      .bme          (bme),
      .dn_req       (dn_req),
      .fc_nph       (fc_nph),
      .mrd_vld      (mrd_vld),
      .mrd_rdy      (mrd_rdy),
      .mrd_addr     (mrd_addr),
      .mrd_dw       (mrd_dw),
      .mrd_tag      (mrd_tag),
      .wr_vld       (wr_vld),
      .wr_rdy       (wr_rdy),
      .wr_addr      (wr_addr),
      .wr_dw        (wr_dw),
      .wd_vld       (wd_vld),
      .wd_rdy       (wd_rdy),
      .wd_dat       (wd_dat),
      .tx_csr       (tx_csr),
      .tx_tl        (tx_tl),
      .tx_dn        (tx_dn)
  );

endmodule : dma_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
