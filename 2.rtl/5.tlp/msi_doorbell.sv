// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   msi_doorbell: what the EP firmware (3.sw/EP/main.c) does for the host
//   besides its PIO memory, in hardware, for an endpoint without a CPU
//   (top_pkg PLUS_EDUBOS5 0). It sits on TRN RX just above the hw_pio of
//   BAR0, and sends its MWr into that hw_pio's TX in trn_bridge's place
//   (pcie_core). With the CPU (ON 0) it is a wire.
//
//     - The MSI doorbell (openPCIE_BFM ep_msi.h, our choice): a 1-DW MemWr, First DW BE 1111, to
//       BAR0 0xF80-0xFFF, with MSI Enable and Bus Master Enable on, writes that
//       DW to the host's memory at BAR0_MSI_MARKER, then raises one MSI (6.1.4).
//       The TL sends the MSI after the marker (2.4.1). Meanwhile no request is
//       taken, as the firmware handles one at a time. Bus Master Enable or MSI
//       Enable cleared meanwhile: the TL drops the MSI request (cpl_gen), and
//       with Bus Master Enable the marker too if it waits (tlp_tx); so the
//       doorbell is idle again, and BAR0 answered. The MemWr itself goes on
//       to the PIO memory, as with the firmware.
//     - pass: the first MemRd to BAR0, the firmware's PASS (an LED).
//==========================================================================

module msi_doorbell
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
#(
    parameter bit ON = PLUS_BAR0_PIO  // 0: a wire (with the CPU)
) (
    input  logic     clk,
    input  logic     rst_n,         // core_rst_n

    input  pcie_id_t completer_id,  // the core ID (cfg_if)
    input  logic     msi_en,        // MSI Enable
    input  logic     bme,           // Bus Master Enable
    output logic     msi_req,       // to cfg.int_req, held until msi_rdy
    input  logic     msi_rdy,       // cfg.int_rdy
    output logic     pass,          // a MemRd to BAR0 has been taken

    trn_rx_if.dst    rx_tl,         // TLPs from above
    trn_rx_if.src    rx_pio,        // on to the hw_pio of BAR0
    trn_tx_if.src    tx_db          // the doorbell's MWr
);

  typedef enum logic [1:0] {
    DB_IDLE = 2'd0,
    DB_SEND = 2'd1,  // the MWr, header beat then data beat
    DB_MSI  = 2'd2   // the MSI, until msi_rdy
  } db_state_e;

  if (ON) begin : g_on
    db_state_e        db_st;
    logic             busy;  // the doorbell's MWr and MSI: no request taken meanwhile
    logic             take;  // a BAR0 beat moves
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

    assign busy = (db_st != DB_IDLE);

    // TX: the MWr, into the hw_pio below
    assign tx_db.dat = tx_dat;
    assign tx_db.sof = tx_sof;
    assign tx_db.eof = tx_eof;
    assign tx_db.vld = tx_vld;

    // RX: on to the PIO memory, none while busy
    assign rx_pio.dat = rx_tl.dat;
    assign rx_pio.eof = rx_tl.eof;
    assign rx_pio.vld = rx_tl.vld & ~busy;
    assign rx_pio.bar_hit = rx_tl.bar_hit;
    assign rx_pio.cpl = rx_tl.cpl;
    assign rx_pio.dma_csr = rx_tl.dma_csr;
    assign rx_tl.rdy = rx_pio.rdy & ~busy;

    // ---- The doorbell: a 1-DW MemWr to BAR0 0xF80-0xFFF -------------------------
    // (the hw_pio of BAR1 and BAR2 above have taken theirs: a request here is BAR0's)
    assign take = rx_tl.vld & rx_tl.rdy & ~rx_tl.cpl;
    assign beat = trn_dw_swap(rx_tl.dat);
    assign fmt = beat[30:29];
    assign len = beat[9:0];
    // the address beat: DW2 of a 3-DW header, DW3 (the low half) of a 4-DW one
    assign addr_hit = (four ? beat[47:39] : beat[15:7]) == BAR0_DOORBELL;
    assign db_now = (pos == 2'd1) ? beat[63:32] : beat[31:0];
    assign db_go = take & rx_tl.eof & wr_1dw & msi_en & bme & ((pos == 2'd1) ? addr_hit : hit_q);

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
          // a whole DW: First DW BE (DW1 [3:0]) 1111, as the firmware takes it
          wr_1dw <= fmt[1] & (len == tlp_len_t'(1)) & (beat[35:32] == 4'hF);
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

    // The MWr to BAR0_MSI_MARKER, as 3.sw/common send_mwr32: 3-DW header, Tag 0,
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
            if (tx_db.rdy && tx_sof) begin
              tx_sof <= 1'b0;
              tx_eof <= 1'b1;
              tx_dat <= trn_dw_swap({db_dat, BAR0_MSI_MARKER});
            end
            else if (tx_db.rdy) begin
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

    logic  unused;  // the TX room: the hw_pio below holds the MWr until rdy
    assign unused = ^tx_db.free_words;
  end
  else begin : g_wire
    assign rx_pio.dat     = rx_tl.dat;
    assign rx_pio.eof     = rx_tl.eof;
    assign rx_pio.vld     = rx_tl.vld;
    assign rx_pio.bar_hit = rx_tl.bar_hit;
    assign rx_pio.cpl     = rx_tl.cpl;
    assign rx_pio.dma_csr = rx_tl.dma_csr;
    assign rx_tl.rdy      = rx_pio.rdy;

    assign tx_db.dat      = '0;
    assign tx_db.sof      = 1'b0;
    assign tx_db.eof      = 1'b0;
    assign tx_db.vld      = 1'b0;

    assign msi_req        = 1'b0;
    assign pass           = 1'b0;

    logic  unused;  // the inputs of g_on
    assign unused = ^{clk, rst_n, completer_id, msi_en, bme, msi_rdy, tx_db.rdy, tx_db.free_words};
  end

endmodule : msi_doorbell

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 8, 2026
// -----------------------------------------------------------------------------
