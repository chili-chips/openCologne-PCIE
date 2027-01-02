// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tlp_rx_dispatch: takes TLPs out of the queues in PCIe order (2.4.1) and
//   does the action tlp_rx chose: to the user word by word, or here
//   (Configuration Requests, Messages, Unsupported Requests).
//==========================================================================

module tlp_rx_dispatch
  import tl_pkg::*;
  import trn_pkg::*;  // pio_hit_t
  import dll_pkg::*;
(
    input  logic               clk,
    input  logic               rst_n,

    // the queues' heads, [0] P with the Completions, [1] NP
    input  tl_rxq_t     [1:0]  q_head,
    input  logic        [1:0]  q_valid,
    output logic        [1:0]  q_pop,
    input  logic               p_commit,       // a posted TLP came into its queue, a non-posted one
    input  logic               np_commit,

    axis_if.master             m_axis_app,     // TLPs to the user; tuser: tl_app_user_t

    output tl_cfg_acc_t        cfg_acc,
    input  logic        [31:0] cfg_rdata,
    output tl_id_t             id,
    output tl_sspl_t           sspl,

    input  logic               cpl_ready,
    input  logic               cpl_soon,       // ... or soon: cpl_gen sends a posted TLP of its own
    output logic               cpl_hold,       // one is on its way: keep the place free
    output logic               cpl_due,        // one is taken now: no MSI starts
    output logic               cpl_req,
    output tl_cpl_t            cpl,
    output logic               np_take,        // a non-posted TLP taken, a clock late (D2a) ...
    output logic               np_cpl,         // ... and cpl_gen answers it

    output fc_rel_t            rel,            // the TLP has left the queue: its credits
    output logic               ev_ur,          // a posted UR, dropped
    output logic               ev_ur_np,       // a non-posted UR, answered with a UR Completion
    output logic               ev_poison_mwr,  // a poisoned MWr dropped
    output logic               ev_poisoned
);

  typedef enum logic [1:0] {
    IDLE = 2'd0,
    XFER = 2'd1,  // its words leave the queue
    DONE = 2'd2,  // what is to be done with it is done, unless it went to the user
    READ = 2'd3   // a CfgRd: the config space's read data into a flop, then DONE
  } state_e;

  state_e              state;
  logic                np;  // which queue
  logic         [63:0] word;  // the queue's head
  logic                word_last;
  tl_act_e             act;
  pio_hit_t            hit;  // BAR2, BAR1
  logic                dma_csr;
  logic                is_cpl;
  tl_rxq_cred_t        credits;
  logic         [ 1:0] n;  // the TLP's words so far: 0 to 2, then 3
  // checkrtl: data, the header as it was taken; acted on only after (DONE)
  (* checkrtl_data *)
  hdr_dw01_t           dw01;
  (* checkrtl_data *)
  hdr_dw23_t           dw23;
  logic         [31:0] dw4;

  // the user's beat on m_axis_app, and its skid register (below)
  typedef struct packed {
    logic         last;  // [67]
    tl_app_user_t user;  // [66:64]
    logic [63:0]  data;  // [63:0]
  } app_beat_t;

  app_beat_t app_in;
  app_beat_t app_q;
  app_beat_t sk_q;
  logic      app_valid;
  logic      app_ready;
  logic      sk_valid;
  logic      app_room;  // a beat can go: the skid register is free
  logic      app_busy;  // a beat is still on its way to the user

  // ---- Which TLP next ---------------------------------------------------------------------
  // A non-posted TLP waits for the posted ones before it (2.4.1); a posted
  // one waits for none. Each queued non-posted TLP counts the posted ones
  // ahead of it; header credits bound both.
  localparam int P_W  = $clog2(int'(INIT_PH) + 1);
  localparam int NP_W = $clog2(int'(INIT_NPH));
  logic [      P_W-1:0]          p_in;  // posted TLPs in the queue
  logic [(1<<NP_W)-1:0][P_W-1:0] ahead;
  logic [NP_W-1:0] np_wr, np_rd;
  logic p_gone, np_gone;
  logic np_waits;
  logic [1:0] can, go;

  function automatic logic needs_cpl(input tl_act_e a);
    return (a == A_CFG_RD) | (a == A_CFG_WR) | (a == A_UR_CPL) | (a == A_PME);
  endfunction

  assign np_waits = (ahead[np_rd] != '0);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      p_in  <= '0;
      ahead <= '0;
      np_wr <= '0;
      np_rd <= '0;
    end
    else begin
      p_in <= p_in + P_W'(p_commit) - P_W'(p_gone);
      for (int i = 0; i < (1 << NP_W); i++) begin
        if (p_gone && (ahead[i] != '0)) begin
          ahead[i] <= ahead[i] - 1'b1;
        end
      end
      if (np_commit) begin
        ahead[np_wr] <= p_in - P_W'(p_gone);
        np_wr        <= np_wr + 1'b1;
      end
      np_rd <= np_rd + NP_W'(np_gone);
    end
  end

  always_comb begin
    for (int q = 0; q < 2; q++) begin
      can[q] = q_valid[q]
             & ((q_head[q].act != A_APP) | app_room)
             & (~needs_cpl(q_head[q].act) | ~app_busy)
             & (~needs_cpl(q_head[q].act) | cpl_ready);
    end
  end
  // both: the non-posted one goes. One we answer here waits for the user's
  // last beat to go: nothing new to the user meanwhile, or a stream of DMA
  // Completions would hold a Configuration Request as long as it lasts.
  // Also while cpl_gen sends an MSI: MSIs back to back would let the stream
  // on between them (cpl_soon).
  logic hold_p;

  assign hold_p = q_valid[1]
                & ~np_waits
                & needs_cpl(q_head[1].act)
                & cpl_soon
                & (q_head[0].act == A_APP);
  assign go[1] = (state == IDLE) & can[1] & ~np_waits;
  assign go[0] = (state == IDLE) & can[0] & ~hold_p;

  // ---- Its words ----------------------------------------------------------------------------
  logic to_app, take, last;

  assign word      = q_head[np].data;
  assign word_last = q_head[np].last;
  assign to_app    = (state == XFER) & (act == A_APP);
  assign take      = (state == XFER) & ((act != A_APP) | app_room);
  assign last      = take & word_last;
  assign q_pop     = {take & np, take & ~np};
  assign p_gone    = last & ~np & ~is_cpl;
  assign np_gone   = last & np;

  // The user's beat comes from flops: the RAM word passes the queue mux, and
  // the DMA checks a Completion's tag in the clock it arrives. One beat a
  // clock.
  // Skid register: it takes the beat that comes while the user holds one.
  // So the queue side sees only flops, not the user's tready, which comes
  // through dma_top, msi_doorbell and hw_pio (timing).
  // A Request the TL answers waits until both are empty, so no read passes
  // a write still on its way to the user (2.4.1). A posted TLP the TL takes
  // need not wait: only a read would show the order.
  always_comb begin
    app_in.last         = to_app & word_last;
    app_in.user.hit     = hit;
    app_in.user.cpl     = is_cpl;
    app_in.user.dma_csr = dma_csr;
    app_in.data         = word;
  end

  assign app_room = ~sk_valid;
  assign app_busy = app_valid | sk_valid;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      app_valid <= 1'b0;
      app_q     <= '0;
      sk_valid  <= 1'b0;
      sk_q      <= '0;
    end
    else if (~app_valid | app_ready) begin  // the skid's beat first: to_app waits for it
      app_valid <= sk_valid | to_app;
      app_q     <= sk_valid ? sk_q : app_in;
      sk_valid  <= 1'b0;
    end
    else if (to_app && app_room) begin  // the user holds its beat
      sk_valid <= 1'b1;
      sk_q     <= app_in;
    end
  end

  assign m_axis_app.tvalid = app_valid;
  assign m_axis_app.tlast  = app_q.last;
  assign m_axis_app.tkeep  = TLP_KEEP_ALL;
  assign m_axis_app.tuser  = app_q.user;
  assign m_axis_app.tdata  = app_q.data;
  assign app_ready         = m_axis_app.tready;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state   <= IDLE;
      np      <= 1'b0;
      act     <= A_APP;
      hit     <= '0;
      dma_csr <= 1'b0;
      is_cpl  <= 1'b0;
      credits <= '0;
      n       <= '0;
      rel     <= '0;
    end
    else begin
      unique case (state)
        IDLE: begin
          np      <= go[1];
          act     <= q_head[go[1]].act;
          hit     <= q_head[go[1]].hit;
          dma_csr <= q_head[go[1]].dma_csr;
          is_cpl  <= q_head[go[1]].is_cpl;
          credits <= q_head[go[1]].credits;
          n       <= '0;
          if (|go) begin
            state <= XFER;
          end
        end
        XFER: begin
          if (take && (n != 2'd3)) begin
            n <= n + 1'b1;
          end
          // if/else here and below: Icarus takes no ?: of enum values (#18)
          if (last && (act == A_APP)) begin
            state <= IDLE;
          end
          else if (last && (act == A_CFG_RD)) begin
            state <= READ;
          end
          else if (last) begin
            state <= DONE;
          end
        end
        READ:    state <= DONE;
        default: state <= IDLE;
      endcase
      rel.valid <= last & ~is_cpl;
      if (np) begin
        rel.fc_class <= FC_NP;
      end
      else begin
        rel.fc_class <= FC_P;
      end
      rel.data <= fc_data_t'(credits);
    end
  end

  always_ff @(posedge clk) begin
    if (take) begin
      if (n == 2'd0) begin
        dw01 <= word;
      end
      if (n == 2'd1) begin
        dw23 <= word;
      end
    end
  end

  // ---- What is done with it -------------------------------------------------------------------
  logic      done;
  logic      poisoned;
  tlp_kind_e kind;
  assign kind           = tlp_kind(dw01.dw0);
  assign done           = (state == DONE);
  assign poisoned       = dw01.dw0.ep & tlp_has_data(dw01.dw0);
  assign ev_poisoned    = poisoned & (done | (last & (act == A_APP)));
  assign ev_poison_mwr  = done & poisoned & (act == A_DROP) & (kind == K_MWR);
  assign ev_ur          = done & (act == A_UR_DROP);
  assign ev_ur_np       = done & (act == A_UR_CPL);

  // Configuration
  assign cfg_acc.write  = done & (act == A_CFG_WR);
  assign cfg_acc.regnum = cfg_reg_e'({dw23.dw2.cfg.ext_reg, dw23.dw2.cfg.reg_num});
  assign cfg_acc.be     = dw01.dw1.req.first_be;
  assign cfg_acc.wdata  = dw_byte_swap(dw23.dw3.data);
  // Every CfgWr to function 0 gives us our number (2.2.6.2), taken with its
  // word, as its own Completion carries it. Not a poisoned one: it is not
  // written (2.7.2.2), and its UR goes with the number we had
  hdr_dw23_t cur_hdr_dw23;  // the word as a TLP's second
  assign cur_hdr_dw23 = word;
  assign id.capture     = take
                        & (n == 2'd1)
                        & (kind == K_CFGWR0)
                        & ~poisoned
                        & (cur_hdr_dw23.dw2.cfg.id.func == 3'd0);
  assign id.target = cur_hdr_dw23.dw2.cfg.id;

  // Set_Slot_Power_Limit: one DW behind the header, 3 or 4 DWs
  dw_bytes_t sspl_dw4;
  assign sspl_dw4     = dw_byte_swap(dw4);
  assign sspl.capture = done & (act == A_SSPL);
  assign sspl.value   = sspl_dw4[0];
  assign sspl.scale   = sspl_dw4[1][1:0];

  always_ff @(posedge clk) begin
    if (take && (n == 2'd2)) begin
      dw4 <= word[31:0];
    end
  end

  // A CfgRd's data, taken in READ: the config space's read mux is deep and
  // far away. A clock more for a config read does not matter
  logic [31:0] rdata;

  always_ff @(posedge clk) begin
    if (state == READ) begin
      rdata <= cfg_rdata;
    end
  end

  // The Completion, or the Message PME_TO_Ack
  logic [1:0] fbe_lo, fbe_hi, lbe_hi;
  logic [10:0] len;
  logic [ 4:0] addr;
  logic is_mrd, is_atomic;

  assign is_mrd    = (kind == K_MRD) | (kind == K_MRDLK);
  assign is_atomic = (kind == K_ATOMIC);
  assign fbe_lo    = be_first_on(dw01.dw1.req.first_be[2:0]);
  assign fbe_hi    = be_last_on(dw01.dw1.req.first_be[3:1]);
  assign lbe_hi    = be_last_on(dw01.dw1.req.last_be[3:1]);
  assign len       = tlp_length_dw(dw01.dw0);
  assign addr      = tlp_4dw(dw01.dw0) ? dw23.dw3.addr_lo.addr[4:0] : dw23.dw2.addr_lo.addr[4:0];

  // tlp_tx counts the posted TLPs a Completion waits for from its request
  // (D2a): the request taken, from flops
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      np_take <= 1'b0;
    end
    else begin
      np_take <= (state == IDLE) & go[1];
    end
  end
  assign np_cpl   = needs_cpl(act);

  assign cpl_hold = (state != IDLE) & needs_cpl(act);
  // cpl_hold comes a clock after go: an MSI starting in that clock would
  // take cpl_gen, and the request's cpl_req would be lost. Only that clock:
  // a request waiting longer must not hold an MSI (msi_doorbell takes no
  // RX while its MSI waits)
  assign cpl_due  = (go[0] & needs_cpl(q_head[0].act)) | (go[1] & needs_cpl(q_head[1].act));
  assign cpl_req  = done & needs_cpl(act);

  always_comb begin
    cpl              = '0;
    cpl.is_msg       = (act == A_PME);
    cpl.with_data    = (act == A_CFG_RD);
    cpl.locked       = (kind == K_MRDLK);
    cpl.tc           = dw01.dw0.tc;
    cpl.attr         = dw01.dw0.attr;
    cpl.requester_id = dw01.dw1.req.requester_id;
    cpl.tag          = dw01.dw1.req.tag;
    cpl.data         = rdata;
    cpl.msg_code     = MSG_PME_TO_ACK;
    cpl.msg_route    = MSG_ROUTE_GATHER;
    cpl.status       = CPL_SC;
    if (act == A_UR_CPL) begin
      cpl.status = CPL_UR;
    end
    // Byte Count and Lower Address (2.2.9): 4 and 0, except memory reads and AtomicOps
    cpl.byte_count = 12'd4;
    if (is_mrd) begin
      cpl.byte_count = 12'({len, 2'b00} - 13'(fbe_lo) - 13'(lbe_hi));
      if (dw01.dw1.req.first_be == 4'b0000) begin  // a read of no bytes: Length 1
        cpl.byte_count = 12'd1;
      end
      else if (len == 11'd1) begin
        cpl.byte_count = 12'd4 - 12'(fbe_lo) - 12'(fbe_hi);
      end
      cpl.lower_addr = {addr, (dw01.dw1.req.first_be == 4'b0000) ? 2'd0 : fbe_lo};
    end
    else if (is_atomic) begin
      cpl.byte_count = (dw01.dw0.tlp_type == TLP_TYPE_CAS) ? {len, 1'b0} : 12'({len, 2'b00});
    end
  end

endmodule : tlp_rx_dispatch

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
