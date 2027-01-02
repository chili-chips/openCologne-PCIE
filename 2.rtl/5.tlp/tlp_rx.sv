// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tlp_rx: the TL's receive side, up to the queues. The DLL hands words over
//   as they come and says at the end whether the TLP is good. Here the header
//   is decoded, the TLP checked (Malformed, Receiver Overflow), its credits
//   counted and its action decided. It also keeps the credits given to the
//   host.
//==========================================================================

module tlp_rx
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;  // pio_hit_t
  import dll_pkg::*;
(
    input  logic           clk,
    input  logic           rst_n,

    axis_if.slave          s_axis_tlp,     // from the DLL: tuser ok (dll_top)
    input  tl_cfg_t        cfg,            // the BARs, Max_Payload_Size

    // to the queues, [0] P with the Completions, [1] NP
    output tl_rxq_t        q_word,
    output logic           q_start,
    output logic     [1:0] q_we,
    output logic     [1:0] q_commit,
    output logic           p_commit,       // ... a posted one, no Completion

    input  fc_rel_t        rel,            // a TLP has left the queues: its credits are free
    output fc_cred_t [1:0] alloc,          // the credits given to the host so far, P and NP
    output logic     [1:0] alloc_new,      // a pulse as they grow: the DLL owes an UpdateFC
    output logic           err_malformed,
    output logic           err_overflow
);

  // ---- The DLL's words (dll_top) --------------------------------------------------------
  // Every word is taken: tready 1. A TLP's first word is the one after tlast
  // (sop). Of tkeep, one bit counts: half (dll_pkg). tuser[0] is the DLL's ok.
  logic in_tlp;  // from a TLP's first word to its tlast
  logic sop;
  logic rx_valid, rx_last, rx_half, rx_ok;
  logic [TRN_DATA_W-1:0] rx_data;

  assign s_axis_tlp.tready = 1'b1;
  assign sop               = ~in_tlp;
  assign rx_valid          = s_axis_tlp.tvalid;
  assign rx_last           = s_axis_tlp.tlast;
  assign rx_half           = keep_to_half(s_axis_tlp.tkeep);
  assign rx_ok             = s_axis_tlp.tuser[0];
  assign rx_data           = s_axis_tlp.tdata;

  // ---- The first word, and what the rest of the TLP is checked against ----------------
  typedef struct packed {
    logic       half;      // [32]   the last word is one DW
    tlp_kind_e  kind;      // [31:28]
    fc_class_e  fc_class;  // [27:26]
    logic       four_dw;   // [25]
    logic       poisoned;  // [24]
    logic       bad;       // [23]   the header is malformed
    tlp_words_t words;     // [22:12] the whole TLP, in words
    fc_data_t   credits;   // [11:0] its data credits
  } ctx_t;

  hdr_dw01_t   h;  // rx_data as a TLP's first word
  ctx_t        h_ctx;
  tlp_dw_cnt_t mps_dw;
  logic cfg_io, cfg_io_bad, too_long, tc0_msg, bad_msg;

  assign h = wire_byte_swap(rx_data);
  assign h_ctx.kind = tlp_kind(h.dw0);
  assign h_ctx.fc_class = tlp_class(h_ctx.kind);
  assign h_ctx.four_dw = tlp_4dw(h.dw0);
  assign h_ctx.poisoned = h.dw0.ep & tlp_has_data(h.dw0);
  assign h_ctx.words = tlp_words(h.dw0);
  assign h_ctx.half = tlp_last_half(h.dw0);
  assign h_ctx.credits = tlp_data_credits(h.dw0);

  assign mps_dw = tlp_dw_cnt_t'(pcie_size_bytes(cfg.dev_control.max_payload) >> 2);

  // Malformed by the header alone (2.2.7, 2.2.8.6, 2.2.2):
  // - a Configuration or I/O request with a bad TC, Attributes, Length or Last BEs;
  // - a payload over Max_Payload_Size;
  // - a Message that must use TC0, with another TC.
  assign cfg_io = (h_ctx.kind == K_CFGRD0)
                | (h_ctx.kind == K_CFGWR0)
                | (h_ctx.kind == K_CFGRD1)
                | (h_ctx.kind == K_CFGWR1)
                | (h_ctx.kind == K_IORD)
                | (h_ctx.kind == K_IOWR);
  assign cfg_io_bad = (h.dw0.tc          != 3'd0)
                    | (h.dw0.attr        != 2'd0)
                    | (h.dw0.length      != 10'd1)
                    | (h.dw1.req.last_be != 4'd0);
  assign too_long = tlp_has_data(h.dw0) & (tlp_length_dw(h.dw0) > mps_dw);
  // Messages that must use TC0; the Receiver checks (Malformed). INTx
  // 2.2.8.1, Power Management 2.2.8.2, Error Signaling 2.2.8.3, Unlock
  // 2.2.8.4, Set_Slot_Power_Limit 2.2.8.5. Vendor-defined ones may use any TC.
  assign tc0_msg = (h.dw1.msg.msg_code == MSG_UNLOCK)
                 | (h.dw1.msg.msg_code == MSG_PM_ASPM_NAK)
                 | (h.dw1.msg.msg_code == MSG_PM_PME)
                 | (h.dw1.msg.msg_code == MSG_PME_TURN_OFF)
                 | (h.dw1.msg.msg_code == MSG_PME_TO_ACK)
                 | (h.dw1.msg.msg_code[7:3] == 5'b00100)  // Assert/Deassert_INTx
      | (h.dw1.msg.msg_code == MSG_ERR_COR)
                 | (h.dw1.msg.msg_code == MSG_ERR_NONFATAL)
                 | (h.dw1.msg.msg_code == MSG_ERR_FATAL)
                 | (h.dw1.msg.msg_code == MSG_SET_SLOT_POWER);
  assign bad_msg = ((h_ctx.kind == K_MSG) | (h_ctx.kind == K_MSGD)) & tc0_msg & (h.dw0.tc != 3'd0);
  assign h_ctx.bad = (h_ctx.kind == K_UNKNOWN) | (cfg_io & cfg_io_bad) | too_long | bad_msg;

  ctx_t       ctx;
  tlp_words_t seen;  // words so far
  logic  seen_half;  // the last word so far holds one DW (the DLL: END in byte 11)
  logic  is_np;
  assign is_np = (ctx.fc_class == FC_NP);

  // ---- The words, two clocks on their way to the queue ----------------------------------
  // A TLP's first word waits for the second; the action goes into the queue
  // with it, in the RAM's spare bits. From there on, flops feed the RAM.
  hdr_dw01_t w0;  // the word on hold
  logic w0_v, w0_first, w0_last;
  logic      push;  // it goes on: the next word is here, or there is none
  hdr_dw23_t next;  // rx_data as a TLP's second word
  logic bar0, bar1, bar2, dma_csr;

  assign next = wire_byte_swap(rx_data);
  assign push = w0_v & (rx_valid | w0_last);

  localparam logic [31:0] BAR0_MASK = ~((32'd1 << BAR0_SIZE_BITS) - 32'd1);
  localparam logic [31:0] BAR1_MASK = ~((32'd1 << BAR1_SIZE_BITS) - 32'd1);
  localparam logic [31:0] BAR2_MASK = ~((32'd1 << BAR2_SIZE_BITS) - 32'd1);

  // ubase: the BAR's Address[63:32], 0 for a 32-bit BAR. A 4-DW request hits
  // when its Address[63:32] equals ubase, a 3-DW one only while ubase is 0
  // (2.2.4.1). A 4-DW one below 4 GB is unspecified; we take it.
  function automatic logic bar_hit(
      input hdr_dw23_t        dw23,
      input logic             four_dw,
      input logic      [31:0] ubase,
      input logic      [31:0] base,
      input logic      [31:0] mask
  );
    logic [31:0] lo;
    lo = four_dw ? dw23.dw3.addr_lo : dw23.dw2.addr_lo;
    return (four_dw ? (dw23.dw2.addr_hi == ubase) : (ubase == '0)) & (((lo ^ base) & mask) == '0);
  endfunction

  // Settled: the host sends no request to a BAR before its write of the BAR
  // or Command has completed
  assign bar0 = cfg.memory_enable & bar_hit(next, ctx.four_dw, '0, cfg.bar0_base, BAR0_MASK);
  // BAR1, BAR2: MemRd and MemWr only, all their hw_pio serves
  assign bar1 = cfg.memory_enable
              & PLUS_BAR1_PIO
              & bar_hit(next, ctx.four_dw, '0, cfg.bar1_base, BAR1_MASK)
              & ((ctx.kind == K_MRD) | (ctx.kind == K_MWR));
  assign bar2 = cfg.memory_enable
              & PLUS_BAR2_BURSTPIO
              & bar_hit(next, ctx.four_dw, cfg.bar2_ubase, cfg.bar2_base, BAR2_MASK)
              & ((ctx.kind == K_MRD) | (ctx.kind == K_MWR));
  // PLUS_DMA: a 3-DW MRd or MWr to BAR0 0x8000-0xFFFF (Address[15]) is for
  // LitePCIe's registers (dma_csr); a 4-DW one goes to the firmware.
  assign dma_csr = PLUS_DMA
                 & bar0
                 & ~ctx.four_dw
                 & ((ctx.kind == K_MRD) | (ctx.kind == K_MWR))
                 & next.dw2.addr_lo.addr[13];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ctx       <= '0;
      seen      <= '0;
      seen_half <= 1'b0;
      w0_v      <= 1'b0;
      w0_first  <= 1'b0;
      in_tlp    <= 1'b0;
      w0_last   <= 1'b0;
      q_we      <= '0;
      q_start   <= 1'b0;
    end
    else begin
      if (rx_valid) begin
        // Stops at the top: a TLP of any length never looks shorter
        seen      <= sop ? 11'd1 : seen + 11'(seen != '1);
        seen_half <= rx_half;
        if (sop) begin
          ctx <= h_ctx;
        end
        w0_first <= sop;
        w0_last  <= rx_last;
        in_tlp   <= ~rx_last;
      end
      w0_v    <= rx_valid | (w0_v & ~push);
      q_we    <= {push & is_np, push & ~is_np};
      q_start <= w0_first;
    end
  end

  always_ff @(posedge clk) begin
    if (rx_valid) begin
      w0 <= h;
    end
    q_word.data <= w0;
    q_word.last <= w0_last;
    q_word.act <= tlp_action(
        ctx.kind,
        ctx.poisoned,
        bar0 | bar1 | bar2,
        next.dw2.cfg.id.func == 3'd0,
        w0.dw1.msg.msg_code
    );
    q_word.hit <= pio_hit_t'({bar1, bar2});
    q_word.dma_csr <= dma_csr;
    q_word.is_cpl <= (ctx.fc_class == FC_CPL);
    q_word.credits <= tl_rxq_cred_t'(ctx.credits);
  end

  // ---- The verdict, a clock after the DLL's ------------------------------------------------
  // A TLP the DLL finds bad is never committed; the next one overwrites it.
  // Credits count for every good one of a known kind (2.6.1.2).
  logic           ok;
  fc_cred_t [1:0] recv;  // credits received, P and NP
  fc_cred_t recv_new, left;
  logic known, malformed, overflow, counted, good;

  // A TLP of an undefined Type is Malformed, its buffer unknown: discarded
  // "without updating Receiver Flow Control information" (2.3)
  assign known = (ctx.kind != K_UNKNOWN);
  assign recv_new.hdr = recv[is_np].hdr + 8'd1;
  assign recv_new.data = recv[is_np].data + ctx.credits;
  assign left.hdr = alloc[is_np].hdr - recv_new.hdr;
  assign left.data = alloc[is_np].data - recv_new.data;
  // past the credits given: the distance wraps past half the counter
  assign overflow      = known
                       & (ctx.fc_class != FC_CPL)
                       & ((left.hdr >= FC_HDR_HALF) | (left.data >= FC_DATA_HALF));
  // Malformed (2.3, 6.2.3.4): Length must match the payload to the DW, TD 1
  // needs the digest (2.2.2, 2.2.3). We compare the words and the last one's
  // half against the header; a mismatch is dropped, a Fatal error (6.2.7).
  assign malformed = ctx.bad | (seen != ctx.words) | (seen_half != ctx.half);
  assign good = ok & ~malformed & ~overflow;
  assign counted = ok & known & ~overflow & (ctx.fc_class != FC_CPL);

  logic     bad_rel;  // a malformed TLP's credits are free at once ...
  logic     bad_rel_np;
  fc_data_t bad_rel_data;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ok            <= 1'b0;
      recv          <= '0;
      p_commit      <= 1'b0;
      q_commit      <= '0;
      bad_rel       <= 1'b0;
      bad_rel_np    <= 1'b0;
      bad_rel_data  <= '0;
      err_malformed <= 1'b0;
      err_overflow  <= 1'b0;
    end
    else begin
      ok <= rx_ok;
      if (counted) begin
        recv[is_np] <= recv_new;
      end
      q_commit      <= {good & is_np, good & ~is_np};
      p_commit      <= good & (ctx.fc_class == FC_P);
      bad_rel       <= counted & malformed;
      bad_rel_np    <= is_np;
      bad_rel_data  <= ctx.credits;
      err_malformed <= ok & malformed & ~overflow;
      err_overflow  <= ok & overflow;
    end
  end

  // ---- The credits given to the host (2.6.1.2) ----------------------------------------------
  // CREDITS_ALLOCATED: the initial credits, plus those of each TLP that left
  // the queues (rel) or was malformed (bad_rel). 0 is infinite: it stays.
  localparam fc_cred_t [1:0] INIT      = {INIT_NPH, INIT_NPD, INIT_PH, INIT_PD};
  // its parts, as Icarus 14 cannot read a member of a parameter
  localparam fc_hdr_t  [1:0] INIT_HDR  = {INIT_NPH, INIT_PH};
  localparam fc_data_t [1:0] INIT_DATA = {INIT_NPD, INIT_PD};

  for (genvar c = 0; c < 2; c++) begin : g_alloc  // FC_P, FC_NP
    logic hit_a, hit_b;
    fc_cred_t inc;
    assign hit_a    = bad_rel & (bad_rel_np == c[0]);
    assign hit_b    = rel.valid & (rel.fc_class == fc_class_e'(c));
    assign inc.hdr  = 8'(hit_a) + 8'(hit_b);
    assign inc.data = (hit_a ? bad_rel_data : 12'd0) + (hit_b ? rel.data : 12'd0);

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        alloc[c]     <= INIT[c];
        alloc_new[c] <= 1'b0;
      end
      else begin
        alloc_new[c] <= (INIT[c] != '0) & (hit_a | hit_b);
        if (INIT_HDR[c] != 8'd0) begin
          alloc[c].hdr <= alloc[c].hdr + inc.hdr;
        end
        if (INIT_DATA[c] != 12'd0) begin
          alloc[c].data <= alloc[c].data + inc.data;
        end
      end
    end
  end

`ifndef SYNTHESIS
  // tkeep: TLP_KEEP_DW0 only on a TLP's last word (dll_pkg)
  always @(posedge clk or negedge rst_n) begin : a_keep
    if (rst_n && rx_valid) begin
      assert (keep_ok(s_axis_tlp.tkeep, rx_last))
      else begin
        $error("tlp_rx: tkeep %02h, tlast %0b", s_axis_tlp.tkeep, rx_last);
      end
    end
  end

  // A TLP's commit comes before the next TLP's first word in its queue:
  // that word (q_start) takes back what is not committed. The DLL leaves 2
  // clocks between TLPs, so one is to spare. q_open: a TLP begun, its last
  // word not yet written.
  logic [1:0] q_open;
  always @(posedge clk or negedge rst_n) begin : a_commit
    if (!rst_n) begin
      q_open <= '0;
    end
    else begin
      for (int i = 0; i < 2; i++) begin
        assert (!(q_commit[i] && q_we[i] && q_start))
        else begin
          $error("tlp_rx: a commit with the next TLP's first word");
        end
        assert (!(q_commit[i] && q_open[i] && !(q_we[i] && q_word.last)))
        else begin
          $error("tlp_rx: a commit after the next TLP's first word");
        end
        if (q_we[i]) begin
          q_open[i] <= ~q_word.last;
        end
      end
    end
  end
`endif

endmodule : tlp_rx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
