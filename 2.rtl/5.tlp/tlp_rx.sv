// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tlp_rx: the receive side of the TL, up to the queues. The DLL hands the words
//   over as they come, and says at the end whether the TLP is good. Here the header
//   is decoded, the TLP checked (Malformed, Receiver Overflow), its credits counted,
//   and it is decided what is to be done with it. It also keeps the credits given
//   to the host.
//==========================================================================

module tlp_rx
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;  // pio_hit_t
  import dll_pkg::*;
(
    input  logic           clk,
    input  logic           rst_n,

    input  tlp_rx_t        rx,             // from the DLL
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

  hdr_dw01_t   h;  // rx.data as a TLP's first word
  ctx_t        h_ctx;
  tlp_dw_cnt_t mps_dw;
  logic cfg_io, cfg_io_bad, too_long, tc0_msg, bad_msg;

  assign h              = wire_byte_swap(rx.data);
  assign h_ctx.kind     = tlp_kind(h.dw0);
  assign h_ctx.fc_class = tlp_class(h_ctx.kind);
  assign h_ctx.four_dw  = tlp_4dw(h.dw0);
  assign h_ctx.poisoned = h.dw0.ep & tlp_has_data(h.dw0);
  assign h_ctx.words    = tlp_words(h.dw0);
  assign h_ctx.half     = tlp_last_half(h.dw0);
  assign h_ctx.credits  = tlp_data_credits(h.dw0);

  always_comb begin
    mps_dw = 11'd1024;
    unique0 case (cfg.dev_control.max_payload)
      SZ_128B:  mps_dw = 11'd32;
      SZ_256B:  mps_dw = 11'd64;
      SZ_512B:  mps_dw = 11'd128;
      SZ_1024B: mps_dw = 11'd256;
      SZ_2048B: mps_dw = 11'd512;
    endcase
  end

  // Malformed by the header alone (2.2.7, 2.2.8.6, 2.2.2): a Configuration or I/O
  // request with a TC, Attributes, a Length or Last BEs it may not have; a
  // payload over Max_Payload_Size; a Message that must use TC0 with another TC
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
  // Messages on TC0 only, required, the Receiver checks (Malformed): INTx
  // 2.2.8.1, Power Management 2.2.8.2, Error Signaling 2.2.8.3, Unlock
  // 2.2.8.4, Set_Slot_Power_Limit 2.2.8.5. Vendor-defined ones may use any TC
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
  // A TLP's first word waits for the second: what is to be done with the TLP goes
  // into the queue with it, in the RAM's spare bits, so the reader starts from
  // the answer. From there on, flops feed the RAM
  hdr_dw01_t w0;  // the word on hold
  logic w0_v, w0_first, w0_last;
  logic      push;  // it goes on: the next word is here, or there is none
  hdr_dw23_t next;  // rx.data as a TLP's second word
  logic bar0, bar1, bar2, dma_csr;

  assign next = wire_byte_swap(rx.data);
  assign push = w0_v & (rx.valid | w0_last);

  localparam logic [31:0] BAR0_MASK = ~((32'd1 << BAR0_SIZE_BITS) - 32'd1);
  localparam logic [31:0] BAR1_MASK = ~((32'd1 << BAR1_SIZE_BITS) - 32'd1);
  localparam logic [31:0] BAR2_MASK = ~((32'd1 << BAR2_SIZE_BITS) - 32'd1);

  // ubase: the BAR's Address[63:32], 0 for a 32-bit BAR. A 4-DW request hits
  // with Address[63:32] equal to it; a 3-DW one only while it is 0: an address
  // below 4 GB comes in 3 DWs (PCIe 2.1, 2.2.4.1, a must for the Requester; a
  // 4-DW one with Address[63:32] 0 is unspecified, we take it)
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

  // The host sends no request to a BAR before its write of the BAR, or of Command,
  // has completed, so these are settled
  assign bar0 = cfg.memory_enable & bar_hit(next, ctx.four_dw, '0, cfg.bar0_base, BAR0_MASK);
  // BAR1 and BAR2, a hw_pio each (PLUS_BAR1_PIO, PLUS_BAR2_BURSTPIO): MemRd and
  // MemWr only, all a hw_pio serves
  assign bar1 = cfg.memory_enable
              & PLUS_BAR1_PIO
              & bar_hit(next, ctx.four_dw, '0, cfg.bar1_base, BAR1_MASK)
              & ((ctx.kind == K_MRD) | (ctx.kind == K_MWR));
  assign bar2 = cfg.memory_enable
              & PLUS_BAR2_BURSTPIO
              & bar_hit(next, ctx.four_dw, cfg.bar2_ubase, cfg.bar2_base, BAR2_MASK)
              & ((ctx.kind == K_MRD) | (ctx.kind == K_MWR));
  // With PLUS_DMA, BAR0 0x8000-0xFFFF holds LitePCIe's registers (8.dma,
  // dma_csr): a 3-DW MRd or MWr there, address bit 15. A 4-DW one goes to the
  // firmware, as before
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
      w0_last   <= 1'b0;
      q_we      <= '0;
      q_start   <= 1'b0;
    end
    else begin
      if (rx.valid) begin
        // stops at the top: a TLP of any length (the DLL takes them all) is no
        // shorter than it is
        seen      <= rx.first ? 11'd1 : seen + 11'(seen != '1);
        seen_half <= rx.half;
        if (rx.first) begin
          ctx <= h_ctx;
        end
        w0_first <= rx.first;
        w0_last  <= rx.last;
      end
      w0_v    <= rx.valid | (w0_v & ~push);
      q_we    <= {push & is_np, push & ~is_np};
      q_start <= w0_first;
    end
  end

  always_ff @(posedge clk) begin
    if (rx.valid) begin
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
    q_word.credits <= ctx.credits[4:0];
  end

  // ---- The verdict, a clock after the DLL's ------------------------------------------------
  // A TLP the DLL does not find good is never committed: the next one overwrites it.
  // Credits count for every good one of a known kind (2.6.1.2)
  logic           ok;
  fc_cred_t [1:0] recv;  // credits received, P and NP
  fc_cred_t recv_new, left;
  logic known, malformed, overflow, counted, good;

  // a TLP of an undefined Type is Malformed, and it is not known which buffer
  // it would free: discarded "without updating Receiver Flow Control
  // information" (Base 2.1, 2.3; required), so neither counted nor released
  assign known = (ctx.kind != K_UNKNOWN);
  assign recv_new.hdr = recv[is_np].hdr + 8'd1;
  assign recv_new.data = recv[is_np].data + ctx.credits;
  assign left.hdr = alloc[is_np].hdr - recv_new.hdr;
  assign left.data = alloc[is_np].data - recv_new.data;
  // past the credits given: the distance wraps past half the counter
  assign overflow      = known
                       & (ctx.fc_class != FC_CPL)
                       & ((left.hdr >= FC_HDR_HALF) | (left.data >= FC_DATA_HALF));
  // Malformed (2.3, 6.2.3.4): Length must be the payload, to the DW, and TD 1 needs the
  // 1-DW digest (2.2.2, 2.2.3): the DWs on the wire, words and the last one's half, against
  // the header's. Dropped, a Fatal error (2.3, 6.2.7)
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
      ok <= rx.ok;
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
  // CREDITS_ALLOCATED: the initial ones, and those of each TLP that has left the
  // queues (rel) or was malformed (bad_rel). 0 is infinite: it never moves (2.6.1)
  localparam fc_cred_t [1:0] INIT      = {INIT_NPH, INIT_NPD, INIT_PH, INIT_PD};
  // its parts, as no member of a parameter can be read on Icarus 14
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

endmodule : tlp_rx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
