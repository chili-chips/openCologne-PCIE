// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   cpl_gen: builds the TL's own TLPs: Cpl and CplD for Configuration and
//   Unsupported Requests, PME_TO_Ack, the error Messages and the MSI MWr.
//
//   MSI: a posted write, so it may not pass the user's posted TLPs queued
//   before its request (2.4.1): the data it reports. It waits for those
//   only. TLPs queued after the request never hold it, so a running DMA
//   does not starve it (msi_ahead, below). No MSI or Message starts in the
//   clock a request we answer is taken (cpl_due): its Completion goes first.
//   An MSI asked for while Bus Master Enable is 0 waits (msi_pend), unless
//   the data it follows was dropped. Data dropped before the request came
//   drops that source's next MSI (lost), unless the Writer restarts first.
//==========================================================================

module cpl_gen
  import tl_pkg::*;
  import dll_pkg::*;
#(
    // Simulation only: 1 plants an MSI that passes the user's posted TLPs
    // (5.sim MSI_PASS=1)
`ifdef CPL_GEN_SIM_MSI_PASS
    parameter bit SIM_MSI_PASS = 1'b1
`else
    parameter bit SIM_MSI_PASS = 1'b0
`endif
) (
    input  logic     clk,
    input  logic     rst_n,
    input  pcie_id_t id,
    input  logic     cpl_req,
    input  tl_cpl_t  cpl,
    input  logic     cpl_hold,
    input  logic     cpl_due,     // a request to answer is taken now: it goes first
    output logic     cpl_ready,
    output logic     cpl_soon,    // cpl_ready, or a posted TLP of ours under way: soon
    input  err_msg_t msg,         // the error Messages to send (config_space)
    input  tl_msi_t  msi,         // the MSI capability
    input  logic     bus_master,  // Bus Master Enable: MSI is a write
    input  logic     app_p_in,    // a user's posted TLP: its first word into the TX queue
    input  logic     app_p_out,   // ... and out of it
    input  tx_src_t  app_p_drop,  // ... dropped: Bus Master Enable 0 (tlp_tx wr_drop)
    input  logic     int_req,     // UG477 cfg_interrupt: held until int_rdy
    input  msi_src_t int_src,     // ... who asks: the data it reports
    output logic     int_rdy,     // UG477 cfg_interrupt_rdy: the MSI is on its way
    axis_if.master   m_axis_tlp   // our TLPs to tlp_tx; tuser: tl_src_user_t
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

  assign pending   = pending_cor | pending_nonfatal | pending_fatal;
  assign start_cpl = (state == IDLE) & cpl_req;
  assign start_msg = (state == IDLE) & ~cpl_req & ~cpl_hold & ~cpl_due & pending;
  // An MSI may not pass the error Messages or the user's earlier posted TLPs (2.4.1)
  logic  msi_clear;  // no posted TLP of the user ahead of the MSI
  logic  msi_pend;  // an MSI held back by Bus Master Enable 0 (below)
  logic  msi_kill;  // a request for data dropped before: taken, no MSI (below)
  assign start_msi = (state == IDLE)
                   & ~cpl_req
                   & ~cpl_hold
                   & ~cpl_due
                   & ~pending
                   & (int_req | msi_pend)
                   & msi.enable
                   & bus_master
                   & msi_clear;
  // With MSI Enable or Bus Master Enable clear no MSI may go (6.1.4,
  // 7.5.1.1). The request is taken at once all the same: holding it would
  // stall msi_doorbell, and the CfgWr that sets the bits again waits
  // behind it (S5).
  assign int_rdy = int_req & (start_msi | ~(msi.enable & bus_master) | msi_kill);
  assign msi_4dw = (msi.uaddr != '0);

  assign cpl_ready = (state == IDLE) & ~cpl_req;
  // An MSI or a Message waits for no posted TLP (int_go in tlp_tx): a few clocks
  assign cpl_soon = cpl_ready | ((state != IDLE) & (src_class == FC_P));
  tl_src_user_t src_user;
  logic         src_ready;

  assign src_user.first = (state == WORD0);
  assign src_user.half = half;
  assign src_user.fc_class = src_class;
  assign src_user.data_credits = src_credits;

  assign m_axis_tlp.tvalid = (state != IDLE);
  assign m_axis_tlp.tlast = ((state == WORD1) & ~three) | (state == WORD2);
  assign m_axis_tlp.tkeep = TLP_KEEP_ALL;
  assign m_axis_tlp.tuser = src_user;
  assign m_axis_tlp.tdata  = (state == WORD2) ? {32'h0000_0000, word2_data}
                           : (state == WORD1) ? word1_hdr_dw23 : word0_hdr_dw01;
  assign src_ready = m_axis_tlp.tready;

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
    cpl_dw1.completer_id = id;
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
    msg_dw1.requester_id = id;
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
    msi_dw1.requester_id = id;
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
            // MWr of the Message Data to the Message Address (6.1.4). Words:
            // 3DW {DW1, DW0}, {data, DW2}; 4DW {DW1, DW0}, {DW3, DW2}, {-, data}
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

  // ---- The user's posted TLPs ahead of an MSI (2.4.1) ----------------------
  // p_queued: the user's posted TLPs in the TX queue, from their first word
  // written to their first word read. A request takes that count as it
  // comes, with the one entering now (msi_ahead). It counts down as they
  // leave. The DMA's IRQ comes after its MemWr's first word is in.
  // A newer request takes a new count: the queue keeps order, so it covers
  // the older one too (a pending MSI, below).
  // A source that joins a waiting request takes a new count too. Its posted
  // TLPs came after the first source's, and the shared int_rdy clears it.
  p_cnt_t p_queued, msi_ahead;
  logic     msi_armed;  // msi_ahead is the waiting request's
  msi_src_t asked;  // the sources asking last clock
  msi_src_t joined;  // a source asking from now on
  logic  req_now;  // a request, or a source joining one: count now
  assign joined  = int_src & ~asked;
  assign req_now = int_req & (~msi_armed | (joined != '0));  // a recount is always safe

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      p_queued  <= '0;
      msi_ahead <= '0;
      msi_armed <= 1'b0;
      asked     <= '0;
    end
    else begin
      p_queued  <= p_queued + p_cnt_t'(app_p_in) - p_cnt_t'(app_p_out);
      msi_armed <= int_req & ~int_rdy;
      asked     <= int_src;
      if (req_now) begin
        msi_ahead <= p_queued + p_cnt_t'(app_p_in) - p_cnt_t'(app_p_out);
      end
      else if (app_p_out && (msi_ahead != '0)) begin
        msi_ahead <= msi_ahead - 1'b1;
      end
    end
  end

  // A count is ready a clock after it is taken
  assign msi_clear = ~req_now & ((msi_ahead == '0) | SIM_MSI_PASS);

  // ---- The pending MSI (6.1.4) -----------------------------------------------
  // Bus Master Enable 0 with MSI Enable 1: the MSI is not lost. It waits as
  // msi_pend, like the Pending bit of a masked vector (PCI 3.0, 6.8.3.4),
  // and goes once Bus Master Enable is 1 again. Dropped, it would leave a
  // driver waiting for it forever. One vector: more requests share it.
  // It is cleared, the MSI lost:
  // - MSI Enable 0: the function may not use MSI (PCI 3.0, 6.8.1.3). Sent
  //   after software sets it up again, it would be spurious (6.1.4).
  // - A posted TLP ahead of it dropped: the MSI must follow that data
  //   (2.4.1), and it never reached the host. bme_drops counts it (dma_csr).
  // app_p_drop comes with that TLP's app_p_out, so msi_ahead still holds it.
  // A request coming now (req_now) has it ahead too: it is in the queue.
  logic  msi_lost;
  logic  p_ahead;  // a TLP leaving now is ahead of a request
  assign p_ahead  = (msi_ahead != '0) | req_now;
  assign msi_lost = (app_p_drop.dma | app_p_drop.soc) & p_ahead;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      msi_pend <= 1'b0;
    end
    else if (!msi.enable || msi_lost || start_msi) begin
      msi_pend <= 1'b0;
    end
    else if (int_req && !bus_master && !msi_kill) begin
      msi_pend <= 1'b1;
    end
  end

  // ---- Data dropped before the request (2.4.1) ---------------------------------
  // msi_ahead sees only the TLPs still queued as a request comes. A posted
  // TLP dropped before that sets lost for its source. That source's next
  // request is then taken at once, and no MSI goes (msi_kill): it would
  // report data the host never got. Per source, so a SOC drop never kills a
  // DMA MSI, nor the other way round.
  // lost clears:
  // - with a request of that source, sent or dropped;
  // - with MSI Enable 0, as msi_pend;
  // - the Writer's, when it is stopped or started (wr_restart). The driver
  //   reprograms it then, so the next buffer is new data. This beats a drop
  //   in the same clock: no new MemWr is queued yet.
  // The SOC and msi_doorbell have no stop or start: their lost waits for a request.
  // A request with the Reader's IRQ always goes: no posted data of its own.
  // A drop ahead of a waiting MSI that reports that source sets nothing: that
  // MSI is lost already (msi_lost). msi_who: the sources msi_ahead covers.
  tx_src_t lost;
  tx_src_t ask;  // the sources whose data this request reports
  tx_src_t msi_who;
  tx_src_t who_now;  // msi_who, with the request now

  assign ask.dma = int_src.wr;
  assign ask.soc = int_src.soc;
  assign who_now.dma = msi_who.dma | (int_req & ask.dma);
  assign who_now.soc = msi_who.soc | (int_req & ask.soc);
  assign msi_kill    = int_req
                     & ~msi_armed
                     & ~int_src.rd
                     & (ask.dma | ask.soc)
                     & (~ask.dma | lost.dma)
                     & (~ask.soc | lost.soc);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      msi_who <= '0;
    end
    else if (int_req) begin
      msi_who <= who_now;
    end
    else if (msi_ahead == '0) begin
      msi_who <= '0;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lost <= '0;
    end
    else if (!msi.enable) begin
      lost <= '0;
    end
    else begin
      lost.dma <= (lost.dma & ~(int_rdy & ask.dma)) | (app_p_drop.dma & ~(p_ahead & who_now.dma));
      lost.soc <= (lost.soc & ~(int_rdy & ask.soc)) | (app_p_drop.soc & ~(p_ahead & who_now.soc));
      if (int_src.wr_restart) begin
        lost.dma <= 1'b0;
      end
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
      if (msg.cor) begin
        pending_cor <= 1'b1;
      end
      else if (start_msg && !pending_fatal && !pending_nonfatal) begin
        pending_cor <= 1'b0;
      end
      if (msg.nonfatal) begin
        pending_nonfatal <= 1'b1;
      end
      else if (start_msg && !pending_fatal) begin
        pending_nonfatal <= 1'b0;
      end
      if (msg.fatal) begin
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
