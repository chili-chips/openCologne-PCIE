// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   msi_doorbell: for an endpoint without a CPU (top_pkg PLUS_EDUBOS5 0),
//   in hardware what the EP firmware (3.sw/EP/main.c) does besides its PIO
//   memory. On the RX stream just above BAR0's hw_pio; its MWr goes into
//   that hw_pio's TX in trn_bridge's place (pcie_core). With the CPU: a wire.
//
//   Doorbell (openPCIE_BFM ep_msi.h, our choice):
//   - A 1-DW MemWr to BAR0 0xF80-0xFFF, First DW BE 1111, with MSI Enable and
//     Bus Master Enable, rings it. The MemWr goes on to the PIO memory too.
//   - It writes that DW to host memory at BAR0_MSI_MARKER, then raises one
//     MSI (6.1.4), which the TL sends after the marker (2.4.1).
//   - No request is taken meanwhile, as in the firmware.
//   - If either enable is cleared meanwhile, the TL takes the MSI request at
//     once, and without Bus Master Enable drops a waiting marker (tlp_tx):
//     the doorbell goes idle and BAR0 is answered. The TL drops the MSI with
//     its marker. After the marker it waits until Bus Master Enable is back.
//     MSI Enable 0 drops it (cpl_gen).
//   - A ring without both enables is not taken: no marker, no MSI to keep.
//
//   pass: the first MemRd to BAR0, the firmware's PASS (an LED).
//==========================================================================

module msi_doorbell
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
#(
    parameter bit ON = PLUS_BAR0_PIO  // 0: a wire (with the CPU)
) (
    input  logic     clk,
    input  logic     rst_n,    // core_rst_n

    input  pcie_id_t id,       // the core ID (cfg_if)
    input  logic     msi_en,   // MSI Enable
    input  logic     bme,      // Bus Master Enable
    output logic     msi_req,  // to cfg.int_req, held until msi_rdy
    input  logic     msi_rdy,  // cfg.int_rdy
    output logic     pass,     // a MemRd to BAR0 has been taken

    axis_if.slave    rx_tl,    // TLPs from above; tuser: core_rx_user_t
    axis_if.master   rx_pio,   // on to the hw_pio of BAR0
    axis_if.master   tx_db     // the doorbell's MWr
);

  typedef enum logic [1:0] {
    DB_IDLE = 2'd0,
    DB_SEND = 2'd1,  // the MWr, header beat then data beat
    DB_MSI  = 2'd2   // the MSI, until msi_rdy
  } db_state_e;

  if (ON) begin : g_on
    db_state_e            db_st;
    core_rx_user_t        rx_tuser;  // the TLP's flags
    logic                 busy;  // the doorbell's MWr and MSI
    logic                 take;  // a BAR0 beat moves
    logic          [ 1:0] pos;  // its beat in the TLP: 0, 1, 2 and on
    trn_dat_t             beat;  // first DW in [31:0]
    hdr_dw01_t            b_dw01;  // the beat as header DW0, DW1
    hdr_dw23_t            b_dw23;  // ... as DW2, DW3
    logic                 wr_1dw;  // the TLP is a 1-DW MemWr
    logic                 four;  // a 4-DW header
    logic                 hit_q;  // ... to the doorbell (its address beat)
    logic                 addr_hit;
    logic          [31:0] db_now;  // the payload DW, in the last beat
    logic                 db_go;
    logic          [31:0] db_dat;
    dw0_t                 mwr_h0;
    dw1_req_t             mwr_h1;
    logic tx_vld, tx_sof, tx_eof;
    trn_dat_t tx_dat;

    assign busy = (db_st != DB_IDLE);

    // TX: the MWr, into the hw_pio below; whole beats
    assign tx_db.tdata = tx_dat;
    assign tx_db.tkeep = '1;
    assign tx_db.tuser = '0;
    assign tx_db.tlast = tx_eof;
    assign tx_db.tvalid = tx_vld;

    // RX: on to the PIO memory, none while busy
    assign rx_pio.tdata = rx_tl.tdata;
    assign rx_pio.tkeep = rx_tl.tkeep;
    assign rx_pio.tuser = rx_tl.tuser;
    assign rx_pio.tlast = rx_tl.tlast;
    assign rx_pio.tvalid = rx_tl.tvalid & ~busy;
    assign rx_tl.tready = rx_pio.tready & ~busy;

    // ---- The doorbell: a 1-DW MemWr to BAR0 0xF80-0xFFF -------------------------
    // BAR1 and BAR2 above took theirs: a request here is BAR0's
    assign rx_tuser = core_rx_user_t'(rx_tl.tuser);
    assign take = rx_tl.tvalid & rx_tl.tready & ~rx_tuser.cpl;
    assign beat = rx_tl.tdata;
    assign b_dw01 = hdr_dw01_t'(beat);
    assign b_dw23 = hdr_dw23_t'(beat);
    // the address beat: DW2 of a 3-DW header, DW3 (the low half) of a 4-DW one
    assign addr_hit = (four ? b_dw23.dw3.addr_lo[15:7] : b_dw23.dw2.addr_lo[15:7]) == BAR0_DOORBELL;
    assign db_now = (pos == 2'd1) ? b_dw23.dw3.data : beat[31:0];
    assign db_go = take & rx_tl.tlast & wr_1dw & msi_en & bme & ((pos == 2'd1) ? addr_hit : hit_q);

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        pos    <= '0;
        wr_1dw <= 1'b0;
        four   <= 1'b0;
        hit_q  <= 1'b0;
        pass   <= 1'b0;
      end
      else if (take) begin
        if (rx_tl.tlast) begin
          pos <= '0;
        end
        else if (pos != 2'd2) begin
          pos <= pos + 2'd1;
        end
        if (pos == 2'd0) begin
          // a whole DW: First DW BE 1111, as the firmware takes it
          wr_1dw <= tlp_has_data(b_dw01.dw0)
                 & (b_dw01.dw0.length == tlp_len_t'(1))
                 & (b_dw01.dw1.req.first_be == 4'hF);
          four <= tlp_4dw(b_dw01.dw0);
          if (!tlp_has_data(b_dw01.dw0)) begin
            pass <= 1'b1;  // a MemRd
          end
        end
        if (pos == 2'd1) begin
          hit_q <= addr_hit;
        end
      end
    end

    // The MWr to BAR0_MSI_MARKER, as 3.sw/common send_mwr32 builds it:
    // 3-DW header, Tag 0, First DW BE 1111 (2.2.7).
    always_comb begin
      mwr_h0              = '0;
      mwr_h0.fmt          = TLP_FMT_3DW_DATA;
      mwr_h0.tlp_type     = TLP_TYPE_MEM;
      mwr_h0.length       = tlp_len_t'(1);
      mwr_h1              = '0;
      mwr_h1.requester_id = id;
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
              tx_dat <= {mwr_h1, mwr_h0};
              db_st  <= DB_SEND;
            end
          end
          DB_SEND: begin
            if (tx_db.tready && tx_sof) begin
              tx_sof <= 1'b0;
              tx_eof <= 1'b1;
              tx_dat <= {db_dat, BAR0_MSI_MARKER};
            end
            else if (tx_db.tready) begin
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
  else begin : g_wire
    assign rx_pio.tdata  = rx_tl.tdata;
    assign rx_pio.tkeep  = rx_tl.tkeep;
    assign rx_pio.tuser  = rx_tl.tuser;
    assign rx_pio.tlast  = rx_tl.tlast;
    assign rx_pio.tvalid = rx_tl.tvalid;
    assign rx_tl.tready  = rx_pio.tready;

    assign tx_db.tdata   = '0;
    assign tx_db.tkeep   = '0;
    assign tx_db.tuser   = '0;
    assign tx_db.tlast   = 1'b0;
    assign tx_db.tvalid  = 1'b0;

    assign msi_req       = 1'b0;
    assign pass          = 1'b0;

    logic  unused;  // the inputs of g_on
    assign unused = ^{clk, rst_n, id, msi_en, bme, msi_rdy, tx_db.tready};
  end

endmodule : msi_doorbell

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 8, 2026
// -----------------------------------------------------------------------------
