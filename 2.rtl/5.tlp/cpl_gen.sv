// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   cpl_gen: builds the TL's own TLPs: Cpl and CplD for Configuration and Unsupported
//   Requests, PME_TO_Ack, the error Messages, and the MSI MWr.
//==========================================================================

module cpl_gen
  import tl_pkg::*;
  import dll_pkg::*;
(
    input  logic     clk,
    input  logic     rst_n,
    input  pcie_id_t own_id,
    input  logic     cpl_req,
    input  tl_cpl_t  cpl,
    input  logic     cpl_hold,
    output logic     cpl_ready,
    input  logic     msg_cor,
    input  logic     msg_nonfatal,
    input  logic     msg_fatal,
    input  tl_msi_t  msi,           // the MSI capability
    input  logic     bus_master,    // Bus Master Enable: MSI is a write
    input  logic     app_idle,      // no TLP of the user in the TX queue
    input  logic     int_req,       // UG477 cfg_interrupt: held until int_rdy
    output logic     int_rdy,       // UG477 cfg_interrupt_rdy: the MSI is on its way
    output tl_src_t  src,
    input  logic     src_ready
);

  typedef enum logic [1:0] {
    IDLE  = 2'd0,
    WORD0 = 2'd1,
    WORD1 = 2'd2,
    WORD2 = 2'd3   // a 4DW MSI: its data
  } state_e;

  state_e           state;
  hdr_dw01_t        word0_hdr_dw01;
  hdr_dw23_t        word1_hdr_dw23;
  logic      [31:0] word2_data;
  logic             three;  // three words: a 4DW MSI
  logic             half;
  fc_class_e        src_class;
  fc_data_t         src_credits;
  logic             pending_cor;
  logic             pending_nonfatal;
  logic             pending_fatal;
  msg_code_e        err_code;  // the error Message to send: the most severe pending

  logic             pending;
  logic             start_cpl;
  logic             start_msg;
  logic             start_msi;
  logic             msi_4dw;
  dw0_t             msi_dw0;
  dw1_req_t         msi_dw1;

  dw0_t             cpl_dw0;
  dw1_cpl_t         cpl_dw1;
  dw2_cpl_t         cpl_dw2;
  dw0_t             msg_dw0;
  dw1_msg_t         msg_dw1;

  assign pending = pending_cor | pending_nonfatal | pending_fatal;
  assign start_cpl = (state == IDLE) & cpl_req;
  assign start_msg = (state == IDLE) & ~cpl_req & ~cpl_hold & pending;
  // an MSI after every TLP the user sent before it (it may not pass them,
  // 2.4.1), and after the error Messages
  assign start_msi = (state == IDLE)
                   & ~cpl_req
                   & ~cpl_hold
                   & ~pending
                   & int_req
                   & msi.enable
                   & bus_master
                   & app_idle;
  // A request while MSI Enable or Bus Master Enable is clear is dropped: no
  // MSI may go then (Base 2.1, 6.1.4; 7.5.1.1: Bus Master Enable 0, no
  // Memory Requests, MSI being one), and a request held would hold its user:
  // msi_doorbell takes no RX meanwhile, and the CfgWr that would set them
  // again waits behind it (S5). Our choice: no MSI once they are set again,
  // the user's status (dma_csr's vector, the firmware's) still shows the event
  assign int_rdy = start_msi | (int_req & ~(msi.enable & bus_master));
  assign msi_4dw = (msi.uaddr != '0);

  assign cpl_ready = (state == IDLE) & ~cpl_req;
  assign src.valid = (state != IDLE);
  assign src.first = (state == WORD0);
  assign src.last = ((state == WORD1) & ~three) | (state == WORD2);
  assign src.half = half;
  assign src.fc_class = src_class;
  assign src.data_credits = src_credits;
  assign src.data = (state == WORD2) ? {32'h0000_0000, word2_data}
                  : (state == WORD1) ? word1_hdr_dw23 : word0_hdr_dw01;

  // if/else here and below: Icarus takes no ?: of enum values (#18)
  always_comb begin
    if (pending_fatal) begin
      err_code = MSG_ERR_FATAL;
    end
    else if (pending_nonfatal) begin
      err_code = MSG_ERR_NONFATAL;
    end
    else begin
      err_code = MSG_ERR_COR;
    end
  end

  always_comb begin
    cpl_dw0     = '0;
    cpl_dw0.fmt = TLP_FMT_3DW;
    if (cpl.with_data) begin
      cpl_dw0.fmt = TLP_FMT_3DW_DATA;
    end
    cpl_dw0.tlp_type = TLP_TYPE_CPL;
    if (cpl.locked) begin
      cpl_dw0.tlp_type = TLP_TYPE_CPL_LK;
    end
    cpl_dw0.tc           = cpl.tc;
    cpl_dw0.attr         = cpl.attr;
    cpl_dw0.length       = cpl.with_data ? 10'd1 : 10'd0;

    cpl_dw1              = '0;
    cpl_dw1.completer_id = own_id;
    cpl_dw1.cpl_status   = cpl.status;
    cpl_dw1.byte_count   = cpl.byte_count;

    cpl_dw2              = '0;
    cpl_dw2.requester_id = cpl.requester_id;
    cpl_dw2.tag          = cpl.tag;
    cpl_dw2.lower_addr   = cpl.lower_addr;

    msg_dw0              = '0;
    msg_dw0.fmt          = TLP_FMT_4DW;
    msg_dw0.tlp_type     = tlp_type_e'({TLP_TYPE_MSG, cpl_req ? cpl.msg_route : MSG_ROUTE_TO_RC});

    msg_dw1              = '0;
    msg_dw1.requester_id = own_id;
    msg_dw1.msg_code     = err_code;
    if (cpl_req) begin
      msg_dw1.msg_code = cpl.msg_code;
    end

    msi_dw0     = '0;
    msi_dw0.fmt = TLP_FMT_3DW_DATA;
    if (msi_4dw) begin
      msi_dw0.fmt = TLP_FMT_4DW_DATA;
    end
    msi_dw0.tlp_type     = TLP_TYPE_MEM;
    msi_dw0.length       = 10'd1;

    msi_dw1              = '0;
    msi_dw1.requester_id = own_id;
    msi_dw1.first_be     = 4'hF;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state          <= IDLE;
      word0_hdr_dw01 <= '0;
      word1_hdr_dw23 <= '0;
      word2_data     <= '0;
      three          <= 1'b0;
      half           <= 1'b0;
      src_class      <= FC_CPL;
      src_credits    <= 12'd0;
    end
    else begin
      unique case (state)
        IDLE: begin
          if (start_cpl && !cpl.is_msg) begin
            word0_hdr_dw01.dw1.cpl  <= cpl_dw1;
            word0_hdr_dw01.dw0      <= cpl_dw0;
            word1_hdr_dw23.dw3.data <= cpl.with_data ? dw_byte_swap(cpl.data) : 32'h0000_0000;
            word1_hdr_dw23.dw2.cpl  <= cpl_dw2;
            half                    <= ~cpl.with_data;
            three                   <= 1'b0;
            src_class               <= FC_CPL;
            src_credits             <= cpl.with_data ? 12'd1 : 12'd0;
            state                   <= WORD0;
          end
          else if (start_cpl || start_msg) begin
            word0_hdr_dw01.dw1.msg <= msg_dw1;
            word0_hdr_dw01.dw0     <= msg_dw0;
            word1_hdr_dw23         <= '0;
            half                   <= 1'b0;
            three                  <= 1'b0;
            src_class              <= FC_P;
            src_credits            <= 12'd0;
            state                  <= WORD0;
          end
          else if (start_msi) begin
            // MWr of the Message Data to the Message Address (6.1.4): 3DW
            // {DW1, DW0}, {data, DW2}; 4DW {DW1, DW0}, {DW3, DW2}, {-, data}
            word0_hdr_dw01.dw1.req <= msi_dw1;
            word0_hdr_dw01.dw0     <= msi_dw0;
            if (msi_4dw) begin
              word1_hdr_dw23.dw2.addr_hi <= msi.uaddr;
              word1_hdr_dw23.dw3.addr_lo <= '{addr: msi.addr, rsvd0: 2'b00};
            end
            else begin
              word1_hdr_dw23.dw2.addr_lo <= '{addr: msi.addr, rsvd0: 2'b00};
              word1_hdr_dw23.dw3.data    <= dw_byte_swap({16'h0000, msi.data});
            end
            word2_data  <= dw_byte_swap({16'h0000, msi.data});
            half        <= msi_4dw;
            three       <= msi_4dw;
            src_class   <= FC_P;
            src_credits <= 12'd1;
            state       <= WORD0;
          end
        end
        WORD0: begin
          if (src_ready) begin
            state <= WORD1;
          end
        end
        WORD1: begin
          if (src_ready && three) begin
            state <= WORD2;
          end
          else if (src_ready) begin
            state <= IDLE;
          end
        end
        WORD2: begin
          if (src_ready) begin
            state <= IDLE;
          end
        end
        default: ;
      endcase
    end
  end

  // One Message per pending kind, the most severe first (err_code)
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pending_cor      <= 1'b0;
      pending_nonfatal <= 1'b0;
      pending_fatal    <= 1'b0;
    end
    else begin
      if (msg_cor) begin
        pending_cor <= 1'b1;
      end
      else if (start_msg && !pending_fatal && !pending_nonfatal) begin
        pending_cor <= 1'b0;
      end
      if (msg_nonfatal) begin
        pending_nonfatal <= 1'b1;
      end
      else if (start_msg && !pending_fatal) begin
        pending_nonfatal <= 1'b0;
      end
      if (msg_fatal) begin
        pending_fatal <= 1'b1;
      end
      else if (start_msg) begin
        pending_fatal <= 1'b0;
      end
    end
  end

endmodule : cpl_gen

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 21, 2026
// -----------------------------------------------------------------------------
