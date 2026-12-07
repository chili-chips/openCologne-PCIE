// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   fw_bar0: what the EP firmware (3.sw/EP/main.c) does for the host, in
//   hardware, for an endpoint without a CPU (top_pkg PLUS_EDUBOS5 0). It
//   sits on TRN between pio_bar2 and trn_bridge; with the CPU it is a wire.
//
//     - BAR0, the Singular PIO: 4 KB of block RAM, aliased over the BAR
//       (offset bits [11:0]), MemWr with its Byte Enables, MemRd answered with
//       CplDs: pio_bar2, SIZE_BITS 12. The TL has taken the DMA's registers
//       (BAR0 0x8000-0xFFFF, PLUS_DMA) and Unsupported Requests already: what
//       reaches here is BAR0 MemWr and MemRd, and Completions, which are
//       dropped (we send no request: the DMA takes its own).
//     - The MSI doorbell (openPCIE_BFM ep_msi.h, our choice): a 1-DW MemWr to
//       BAR0 0xF80-0xFFF, with MSI Enable and Bus Master Enable on, writes that
//       DW to the host's memory at MSI_MARKER, then raises one MSI (6.1.4).
//       The TL sends the MSI after the marker (2.4.1). Meanwhile no request is
//       taken, as the firmware handles one at a time.
//     - pass: the first MemRd served, the firmware's PASS (an LED).
//
//   No trn_bridge, no SOC behind it: no TLP goes to them, none comes from
//   them, and synthesis removes them.
//==========================================================================

module fw_bar0
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
(
    input  logic       clk,
    input  logic       rst_n,         // core_rst_n

    input  pcie_id_t   completer_id,  // the core ID (cfg_if)
    input  pcie_size_e max_payload,   // Max_Payload_Size, as the host set it
    input  logic       msi_en,        // MSI Enable
    input  logic       bme,           // Bus Master Enable
    output logic       msi_req,       // to cfg.int_req, held until msi_rdy
    input  logic       msi_rdy,       // cfg.int_rdy
    output logic       pass,          // a MemRd has been served

    trn_rx_if.dst      rx_tl,         // TLPs from the TL
    trn_rx_if.src      rx_br,         // to trn_bridge
    trn_tx_if.src      tx_tl,         // TLPs to the TL
    trn_tx_if.dst      tx_br          // from trn_bridge
);

  typedef enum logic [1:0] {
    DB_IDLE = 2'd0,
    DB_SEND = 2'd1,  // the MWr, header beat then data beat
    DB_MSI  = 2'd2   // the MSI, until msi_rdy
  } db_state_e;

  if (PLUS_EDUBOS5) begin : g_wire
    assign rx_br.dat        = rx_tl.dat;
    assign rx_br.eof        = rx_tl.eof;
    assign rx_br.vld        = rx_tl.vld;
    assign rx_br.bar2       = rx_tl.bar2;
    assign rx_br.cpl        = rx_tl.cpl;
    assign rx_br.dma_csr    = rx_tl.dma_csr;
    assign rx_tl.rdy        = rx_br.rdy;

    assign tx_tl.dat        = tx_br.dat;
    assign tx_tl.sof        = tx_br.sof;
    assign tx_tl.eof        = tx_br.eof;
    assign tx_tl.vld        = tx_br.vld;
    assign tx_br.rdy        = tx_tl.rdy;
    assign tx_br.free_words = tx_tl.free_words;

    assign msi_req          = 1'b0;
    assign pass             = 1'b0;

    logic  unused;  // the inputs of g_hw
    assign unused = ^{clk, rst_n, completer_id, max_payload, msi_en, bme, msi_rdy};
  end
  else begin : g_hw
    localparam logic [31:0] MSI_MARKER = 32'h0020_0000;  // host memory (ep_msi.h EP_MSI_MARKER)
    localparam logic [ 8:0] DOORBELL   = 9'h01F;         // BAR0 offset [15:7]: 0xF80, 32 DWs

    // The interfaces of pio_bar2 here: an instance in a generate block takes
    // only those of its own block on Icarus 14 (iverilog#1957)
    trn_rx_if pio_rx ();  // our TLPs: bar2 marks the BAR0 requests
    trn_rx_if pio_drop ();  // the others (Completions), dropped
    trn_tx_if pio_tx ();  // to the TL: the CplDs and our MWr
    trn_tx_if db_tx ();  // the doorbell's MWr, into pio_bar2's TX

    db_state_e        db_st;
    logic             busy;  // the doorbell's MWr and MSI: no request taken meanwhile
    logic             take;  // a request beat moves
    logic      [ 1:0] pos;  // its beat in the TLP: 0, 1, 2 and on
    trn_dat_t         beat;  // first DW in [31:0]
    logic      [ 1:0] fmt;  // the first beat: DW0 Fmt [30:29] (2.2.1): [1] data, [0] 4-DW header
    tlp_len_t         len;  // ... and Length [9:0]
    logic             wr_1dw;  // the TLP is a 1-DW MemWr
    logic             four;  // a 4-DW header
    logic             hit_q;  // ... to the doorbell (its address beat)
    logic             addr_hit;
    logic      [31:0] db_now;  // the payload DW, in the last beat
    logic             db_go;
    logic      [31:0] db_dat;
    dw0_t             mwr_h0;
    dw1_req_t         mwr_h1;
    logic tx_vld, tx_sof, tx_eof;
    trn_dat_t tx_dat;

    assign busy              = (db_st != DB_IDLE);

    // RX: requests to the PIO memory, the rest dropped; none to trn_bridge
    assign pio_rx.dat        = rx_tl.dat;
    assign pio_rx.eof        = rx_tl.eof;
    assign pio_rx.vld        = rx_tl.vld & ~busy;
    assign pio_rx.bar2       = ~rx_tl.cpl;
    assign pio_rx.cpl        = rx_tl.cpl;
    assign pio_rx.dma_csr    = 1'b0;
    assign pio_drop.rdy      = 1'b1;
    assign rx_tl.rdy         = pio_rx.rdy & ~busy;

    assign rx_br.dat         = rx_tl.dat;
    assign rx_br.eof         = rx_tl.eof;
    assign rx_br.vld         = 1'b0;
    assign rx_br.bar2        = 1'b0;
    assign rx_br.cpl         = 1'b0;
    assign rx_br.dma_csr     = 1'b0;

    // TX: pio_bar2's, with our MWr in trn_bridge's place
    assign tx_tl.dat         = pio_tx.dat;
    assign tx_tl.sof         = pio_tx.sof;
    assign tx_tl.eof         = pio_tx.eof;
    assign tx_tl.vld         = pio_tx.vld;
    assign pio_tx.rdy        = tx_tl.rdy;
    assign pio_tx.free_words = tx_tl.free_words;
    assign tx_br.rdy         = 1'b0;
    assign tx_br.free_words  = '0;

    assign db_tx.dat         = tx_dat;
    assign db_tx.sof         = tx_sof;
    assign db_tx.eof         = tx_eof;
    assign db_tx.vld         = tx_vld;

    pio_bar2 #(
        .ON        (1'b1),
        .SIZE_BITS (12)
    ) u_pio (
        .clk          (clk),
        .rst_n        (rst_n),
        .completer_id (completer_id),
        .max_payload  (max_payload),
        .rx_tl        (pio_rx),
        .rx_br        (pio_drop),
        .tx_tl        (pio_tx),
        .tx_br        (db_tx)
    );

    // ---- The doorbell: a 1-DW MemWr to BAR0 0xF80-0xFFF -------------------------
    assign take     = rx_tl.vld & rx_tl.rdy & ~rx_tl.cpl;
    assign beat     = trn_dw_swap(rx_tl.dat);
    assign fmt      = beat[30:29];
    assign len      = beat[9:0];
    // the address beat: DW2 of a 3-DW header, DW3 (the low half) of a 4-DW one
    assign addr_hit = (four ? beat[47:39] : beat[15:7]) == DOORBELL;
    assign db_now   = (pos == 2'd1) ? beat[63:32] : beat[31:0];
    assign db_go    = take & rx_tl.eof & wr_1dw & msi_en & bme & ((pos == 2'd1) ? addr_hit : hit_q);

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        pos    <= '0;
        wr_1dw <= 1'b0;
        four   <= 1'b0;
        hit_q  <= 1'b0;
        pass   <= 1'b0;
      end
      else if (take) begin
        if (rx_tl.eof) begin
          pos <= '0;
        end
        else if (pos != 2'd2) begin
          pos <= pos + 2'd1;
        end
        if (pos == 2'd0) begin
          wr_1dw <= fmt[1] & (len == tlp_len_t'(1));
          four   <= fmt[0];
          if (!fmt[1]) begin
            pass <= 1'b1;  // a MemRd
          end
        end
        if (pos == 2'd1) begin
          hit_q <= addr_hit;
        end
      end
    end

    // The MWr to MSI_MARKER, as 3.sw/common send_mwr32: 3-DW header, Tag 0,
    // First DW BE 1111 (2.2.7)
    always_comb begin
      mwr_h0              = '0;
      mwr_h0.fmt          = TLP_FMT_3DW_DATA;
      mwr_h0.tlp_type     = TLP_TYPE_MEM;
      mwr_h0.length       = tlp_len_t'(1);
      mwr_h1              = '0;
      mwr_h1.requester_id = completer_id;
      mwr_h1.first_be     = 4'hF;
    end

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        db_st   <= DB_IDLE;
        db_dat  <= '0;
        tx_vld  <= 1'b0;
        tx_sof  <= 1'b0;
        tx_eof  <= 1'b0;
        tx_dat  <= '0;
        msi_req <= 1'b0;
      end
      else begin
        unique case (db_st)
          DB_IDLE: begin
            if (db_go) begin
              db_dat <= db_now;
              tx_vld <= 1'b1;
              tx_sof <= 1'b1;
              tx_dat <= trn_dw_swap({mwr_h1, mwr_h0});
              db_st  <= DB_SEND;
            end
          end
          DB_SEND: begin
            if (db_tx.rdy && tx_sof) begin
              tx_sof <= 1'b0;
              tx_eof <= 1'b1;
              tx_dat <= trn_dw_swap({db_dat, MSI_MARKER});
            end
            else if (db_tx.rdy) begin
              tx_vld  <= 1'b0;
              tx_eof  <= 1'b0;
              msi_req <= 1'b1;
              db_st   <= DB_MSI;
            end
          end
          DB_MSI: begin
            if (msi_rdy) begin
              msi_req <= 1'b0;
              db_st   <= DB_IDLE;
            end
          end
          default: db_st <= DB_IDLE;
        endcase
      end
    end
  end

endmodule : fw_bar0

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
