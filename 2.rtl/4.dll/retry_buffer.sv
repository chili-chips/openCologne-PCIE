// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   retry_buffer: keeps each TLP sent until the host Acks it, and decides
//   when TLPs go out again (PCIe 2.1, 3.5.2.1; README, Retry Buffer). One
//   block RAM holds SLOTS slots of SLOT_WORDS words, used in turn.
//
//   Store: the RAM holds a TLP's bytes as they go out, STP and sequence
//   number ahead, LCRC and END behind; last and half (where END is) use
//   its spare bits. The next TLP may begin 2 PCLKs after a TLP's last
//   word, one PCLK free between them.
//
//   Send: a word a PCLK; the next TLP follows right behind.
//
//   Replay, on a Nak or REPLAY_TIMER: once the TLP under way is out, back to
//   the TLP behind ackd_seq. An Ack that overtakes a replay moves it on, so
//   a TLP already Acked is not sent again. The fourth in a row with nothing
//   Acked first asks the LTSSM to retrain.
//==========================================================================

module retry_buffer
  import pipe_pkg::*;
  import dll_pkg::*;
  import top_pkg::*;
(
    input  logic        clk,
    input  logic        reset,
    input  dl_state_e   dl_state,
    input  logic        l0,               // the LTSSM in L0, a PCLK late
    input  dll_mps_e    mps,              // Max_Payload_Size in use

    axis_if.slave       s_axis_tlp,       // from the TL: tready gates a TLP's first beat (dll_top)

    input  fc_dllp_t    rx_dllp,          // Acks and Naks among them

    // dll_tx
    output logic        tlp_avail,        // a TLP can start
    input  logic        tlp_sending,      // it goes out: tlp_sym is a word a PCLK
    output logic        tlp_last,         // ... its last word
    output logic        tlp_next,         // ... and another one can follow right behind
    output pipe_sym_t   tlp_sym,
    output pipe_flags_t tlp_bad,          // ... a symbol of it to send as an invalid code

    // error injection (PLUS_ERR_INJ, dll_if)
    input  err_inj_t    inj,
    output logic        inj_made,

    output logic        retrain,          // to the LTSSM, until it leaves L0

    // pulses, for the error log and the link counters (dll_pkg)
    output logic        replay_timeout,
    output logic        replay_rollover,
    output logic        protocol_err,
    output logic        nak_rcvd
);

  localparam int ADDR_W     = RETRY_ADDR_WIDTH;
  localparam int DEPTH      = 1 << ADDR_W;
  // A largest TLP: STP and sequence number, a 4-DW header, PCIE_MPS_BYTES, the
  // digest (TD, ECRC), the LCRC and END
  localparam int SLOT_WORDS = (3 + 16 + PCIE_MPS_BYTES + 4 + 5 + 7) / 8;
  localparam int SLOTS      = DEPTH / SLOT_WORDS;
  localparam int SLOT_W     = $clog2(SLOTS);

  // a slow host's Acks need as many TLPs in flight (top_pkg)
  if (SLOTS < RETRY_MIN_TLPS) begin : g_slots_check
    $fatal(
        1,
        "retry_buffer: %0d TLPs of %0d bytes, %0d needed: raise RETRY_ADDR_WIDTH",
        SLOTS,
        PCIE_MPS_BYTES,
        RETRY_MIN_TLPS
    );
  end

  typedef logic [ADDR_W-1:0] addr_t;

  typedef logic [SLOT_W-1:0] slot_t;

  typedef struct packed {
    logic       last;  // [65]   the TLP's last word
    logic       half;  // [64]   ... END in its low half
    pipe_data_t data;  // [63:0]
  } word_t;

  // A slot's first word, and the slot n (up to SLOTS - 1) behind another
  function automatic addr_t slot_addr(input slot_t s);
    return addr_t'(int'(s) * SLOT_WORDS);
  endfunction

  function automatic slot_t slot_add(input slot_t s, input slot_t n);
    logic [SLOT_W:0] t;
    t = {1'b0, s} + {1'b0, n};
    return (t >= (SLOT_W + 1)'(SLOTS)) ? slot_t'(t - (SLOT_W + 1)'(SLOTS)) : slot_t'(t);
  endfunction

  logic  inactive, active;
  assign inactive = (dl_state == DL_INACTIVE);
  assign active   = (dl_state == DL_ACTIVE);

  // ---- Store -----------------------------------------------------------------
  seq_num_t          store_seq;  // the next TLP to begin
  seq_num_t          done_seq;  // the next TLP not yet whole in the RAM
  slot_t             store_slot;
  addr_t             wp;  // the next word to write
  logic              in_tlp;  // from a TLP's first beat to its tlast
  logic              tlp_ready;  // a TLP may begin: there is a slot, and none comes in
  pipe_data_t        tlp_data;
  logic              tlp_begin;
  logic              tlp_beat;
  logic              tlp_end;
  logic              half;  // only the low half of the last word is TLP
  logic              half_q;
  logic              tail0;  // the PCLK after the last word: the LCRC goes in
  logic       [23:0] carry;
  logic       [55:0] tail_bytes;  // the TLP bytes of the word the LCRC starts in

  // Every beat is taken, not only with tready (the contract: dll_top). A
  // TLP's first beat is the one after tlast: in_tlp low. Of tkeep, the RAM keeps one bit (dll_pkg).
  assign tlp_beat          = s_axis_tlp.tvalid;
  assign tlp_begin         = tlp_beat & ~in_tlp;
  assign tlp_end           = tlp_beat & s_axis_tlp.tlast;
  assign half              = s_axis_tlp.tlast & keep_to_half(s_axis_tlp.tkeep);
  assign tlp_data          = s_axis_tlp.tdata;
  assign s_axis_tlp.tready = tlp_ready;

  logic  unused_user;  // no tuser from the TL
  assign unused_user = ^s_axis_tlp.tuser;

  // STP and the sequence number, ahead of the TLP; the LCRC covers the number
  tlp_prefix_t prefix;
  always_comb begin
    prefix        = '0;
    prefix.stp    = K_STP;
    prefix.seq_hi = store_seq[11:8];
    prefix.seq_lo = store_seq[7:0];
  end

  // The LCRC of the words so far; before a TLP, the state after its number
  lcrc_t        crc;
  logic [31:0] lcrc;  // on the wire, byte 0 in [7:0]
  assign       lcrc = lcrc_on_wire(crc);

  // A word a PCLK goes into the RAM. Behind STP and the number, a TLP word
  // straddles two RAM words: its last 3 bytes wait in carry for the next.
  // The words with the LCRC go in once crc has the last TLP word.
  logic  m_we;  // this clock's word
  word_t m_data;
  word_t end_word;  // the last word, with END in its middle (half)
  always_comb begin
    m_we   = 1'b0;
    m_data = '0;
    if (tlp_beat) begin
      m_we        = ~half;  // half a word waits in tail_bytes for the LCRC
      m_data.data = {tlp_data[39:0], tlp_begin ? prefix : carry};
    end
    else if (tail0 && half_q) begin
      m_we        = 1'b1;
      m_data.data = {lcrc[7:0], tail_bytes};
    end
    else if (tail0) begin
      m_we        = 1'b1;
      m_data.last = 1'b1;
      m_data.data = {K_END, lcrc, tail_bytes[23:0]};
    end
    end_word      = '0;
    end_word.last = 1'b1;
    end_word.half = 1'b1;
    end_word.data = {32'b0, K_END, lcrc[31:8]};
  end

  // A half end needs a second word. It waits one PCLK in pend, so the next
  // TLP may begin then. That TLP's words then wait there one PCLK each,
  // until one of its clocks writes none. GateMate has no LUT RAM: flops.
  logic  pend_vld;
  logic  pend_last;  // pend is a TLP's last word
  addr_t pend_addr;
  word_t pend;
  logic  m_last;  // m_data is a TLP's last word
  assign m_last = ~tlp_beat & tail0 & ~half_q;
  logic  we;
  addr_t waddr;
  word_t wdata;
  assign we    = pend_vld | m_we;
  assign waddr = pend_vld ? pend_addr : wp;
  assign wdata = pend_vld ? pend      : m_data;

  always_ff @(posedge clk) begin
    if (tlp_beat) begin
      carry      <= tlp_data[63:40];
      tail_bytes <= half ? {tlp_data[31:0], carry} : {32'b0, tlp_data[63:40]};
    end
    if (tail0 && half_q) begin
      pend <= end_word;
    end
    else if (m_we) begin
      pend <= m_data;
    end
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      in_tlp     <= 1'b0;
      half_q     <= 1'b0;
      tail0      <= 1'b0;
      pend_vld   <= 1'b0;
      pend_last  <= 1'b0;
      pend_addr  <= '0;
      crc        <= lcrc_seed('0);
      store_seq  <= '0;
      done_seq   <= '0;
      store_slot <= '0;
      wp         <= '0;
    end
    else begin
      tail0    <= tlp_end;
      pend_vld <= (tail0 & half_q) | (pend_vld & m_we);
      if (tail0 && half_q) begin
        pend_last <= 1'b1;
        pend_addr <= wp + 1'b1;
      end
      else if (m_we) begin
        pend_last <= m_last;
        pend_addr <= wp;
      end
      if (tlp_begin) begin
        store_seq <= store_seq + 1'b1;
      end
      if (pend_vld ? pend_last : (m_we & m_last)) begin  // the last word goes in
        done_seq <= done_seq + 1'b1;
      end
      if (tlp_beat) begin
        in_tlp <= ~s_axis_tlp.tlast;
        half_q <= half;
        crc    <= lcrc_next(crc, tlp_data, half);
      end
      if (tail0) begin  // store_seq is the next TLP's already
        crc        <= lcrc_seed(store_seq);
        store_slot <= slot_add(store_slot, slot_t'(1));
        wp         <= slot_addr(slot_add(store_slot, slot_t'(1)));
      end
      else if (m_we) begin
        wp <= wp + 1'b1;
      end
      if (inactive) begin
        in_tlp     <= 1'b0;
        tail0      <= 1'b0;
        pend_vld   <= 1'b0;
        store_seq  <= '0;
        done_seq   <= '0;
        store_slot <= '0;
        wp         <= '0;
        crc        <= lcrc_seed('0);
      end
    end
  end

  // ---- Acks and Naks ----------------------------------------------------------------
  seq_num_t ackd_seq;  // the last TLP Acked
  seq_num_t rel_seq;  // the one behind it: the oldest kept
  slot_t    rel_slot;
  seq_num_t next_seq;  // NEXT_TRANSMIT_SEQ: the first TLP never sent
  seq_num_t ahead;  // the Ack's number, from ackd_seq
  seq_num_t left;  // the TLPs sent behind the one it names
  logic acknak, nak;
  logic names_sent;  // it names a TLP sent, from ackd_seq on
  logic released;  // it frees a TLP
  logic all_acked;  // no TLP sent waits for its Ack
  logic nak_replay;  // a Nak, and there is something to replay

  assign acknak     = rx_dllp.valid & (rx_dllp.packet_type == DLLP_OTHER) & ~rx_dllp.update_type[1];
  assign nak        = rx_dllp.update_type[0];  // DLLP_ACK, DLLP_NAK
  assign rel_seq    = ackd_seq + 1'b1;
  assign ahead      = rx_dllp.cred.data - ackd_seq;
  assign left       = next_seq + ~rx_dllp.cred.data;  // next_seq - 1 - number
  assign names_sent = ~ahead[11] & ~left[11];
  assign released   = acknak & names_sent & (ahead != '0);
  assign nak_replay = acknak & nak & names_sent & (left != '0);
  assign all_acked  = (rel_seq == next_seq);

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      ackd_seq     <= '1;
      rel_slot     <= '0;
      protocol_err <= 1'b0;
      nak_rcvd     <= 1'b0;
      tlp_ready    <= 1'b0;
    end
    else begin
      if (released) begin
        ackd_seq <= rx_dllp.cred.data;
        rel_slot <= slot_add(rel_slot, slot_t'(ahead));
      end
      // ((NEXT_TRANSMIT_SEQ - 1) - AckNak_Seq_Num) mod 4096 > 2048 is a Data Link
      // Protocol Error (3.5.2.1, Figure 3-16). One before ackd_seq is old, not an error.
      protocol_err <= acknak & active & left[11] & (left[10:0] != '0);
      nak_rcvd <= acknak & nak & active;
      // store_seq counts the TLPs begun, so room for one more is a slot free
      tlp_ready    <= active
                   & ~(tlp_beat ? ~s_axis_tlp.tlast : in_tlp)
                   & ((store_seq - rel_seq) < seq_num_t'(SLOTS));
      if (inactive) begin
        ackd_seq <= '1;
        rel_slot <= '0;
      end
    end
  end

  // ---- When to replay ------------------------------------------------------------------
  // REPLAY_TIMER (Table 3-4, x1, 2.5 GT/s) counts from a TLP's last Symbol.
  // It is 711 Symbol Times at Max_Payload_Size 128, 1248 at 256, 1677 at
  // 512, -0%/+100%. We take nearly twice that, so a host with slow Acks (a
  // Raspberry Pi CM5: about 1000) causes no replays. It runs in L0 only,
  // while a TLP sent is not Acked; a replay or an Ack that frees a TLP
  // restarts it.
  localparam int TIMER_128 = 1400 / DATA_BYTES;
  localparam int TIMER_256 = 2480 / DATA_BYTES;
  localparam int TIMER_512 = 3340 / DATA_BYTES;
  localparam int TIMER_W   = $clog2(TIMER_512 + 1);
  logic [TIMER_W-1:0] timer;
  logic [TIMER_W-1:0] timer_last;  // its last count at this Max_Payload_Size
  logic               timer_end;
  logic [        1:0] replay_num;  // REPLAY_NUM: replays with nothing Acked in between
  logic               wait_l0;  // a replay waits for L0
  logic               replay;  // a pulse: go back to the oldest TLP kept

  always_comb begin
    unique case (mps)
      DLL_MPS_256: timer_last = TIMER_W'(TIMER_256 - 1);
      DLL_MPS_512: timer_last = TIMER_W'(TIMER_512 - 1);
      default:     timer_last = TIMER_W'(TIMER_128 - 1);
    endcase
  end

  assign timer_end = (timer == timer_last);

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      timer           <= '0;
      replay_timeout  <= 1'b0;
      replay_num      <= '0;
      replay_rollover <= 1'b0;
      retrain         <= 1'b0;
      wait_l0         <= 1'b0;
      replay          <= 1'b0;
    end
    else begin
      replay_timeout  <= 1'b0;
      replay_rollover <= 1'b0;
      replay          <= 1'b0;

      if (!active || all_acked || released || replay) begin
        timer <= '0;
      end
      else if (l0) begin
        timer          <= timer_end ? '0 : timer + 1'b1;
        replay_timeout <= timer_end;
      end

      // retrain is held until the LTSSM has left L0; the replay waits for L0,
      // as does one asked outside L0 (the host retraining).
      if (!l0) begin
        retrain <= 1'b0;
      end
      if (released) begin
        replay_num <= '0;
      end
      if (released && (left == '0)) begin  // all Acked: nothing left to replay
        retrain <= 1'b0;
        wait_l0 <= 1'b0;
      end
      else if (wait_l0) begin
        if (l0 && !retrain) begin
          wait_l0 <= 1'b0;
          replay  <= 1'b1;
        end
      end
      else if (nak_replay || replay_timeout) begin
        replay_num      <= released ? 2'd1 : replay_num + 1'b1;
        replay_rollover <= (replay_num == 2'd3) & ~released;
        retrain         <= (replay_num == 2'd3) & ~released & l0;
        wait_l0         <= ((replay_num == 2'd3) & ~released) | ~l0;
        replay          <= ~((replay_num == 2'd3) & ~released) & l0;
      end
      if (inactive) begin
        replay_num <= '0;
        retrain    <= 1'b0;
        wait_l0    <= 1'b0;
        replay     <= 1'b0;
      end
    end
  end

  // ---- Send -----------------------------------------------------------------------------
  // checkrtl: data, the RAM's read register (no reset); read while sending
  (* checkrtl_data *)
  word_t    rdata;  // the word at rp
  addr_t    raddr;
  addr_t    rp;
  addr_t    rp_next;  // the first word of the slot behind this one
  seq_num_t tx_seq;  // the TLP at rp, or the next to send
  slot_t    tx_slot;
  logic     at_first;  // rp is at its first word
  logic     fetched;  // rdata is the word at rp
  logic     replay_wait;  // go back once the TLP under way is out
  logic     overtaken;  // TLP tx_seq is Acked already: a replay an Ack overtook
  logic     go_back;
  seq_num_t passed;  // rel_seq - tx_seq

  assign passed    = rel_seq - tx_seq;
  assign overtaken = (passed != '0) & ~passed[11];
  assign go_back   = ~tlp_sending & (replay_wait | overtaken);
  assign raddr     = ~tlp_sending ? rp : rdata.last ? rp_next : rp + 1'b1;

  assign tlp_avail = fetched & ~replay & ~replay_wait & ~overtaken & (tx_seq != done_seq);
  assign tlp_last  = rdata.last;
  assign tlp_next  = ~replay & ~replay_wait & ~overtaken & ((tx_seq + 1'b1) != done_seq);

  // GateMate block RAM has no read-first mode. A read that meets a write of
  // the same word reads X here, as in the RAM. They meet only where the word
  // read is not used yet (a_buffer_rw).
  word_t buffer[DEPTH];
  always_ff @(posedge clk) begin
    if (we) begin
      buffer[waddr] <= wdata;
    end
    rdata <= (we & (waddr == raddr)) ? 'x : buffer[raddr];
  end

  // ---- Error injection (PLUS_ERR_INJ) ----------------------------------------------------
  // One new TLP in inj.every is corrupted on its first transmission. The RAM
  // keeps it whole, so its replay is good.
  // The corrupted symbol is the lowest LCRC byte in the last word: byte 3, or
  // byte 0 when END is in the middle (half), so header and data arrive as
  // sent. INJ_LCRC flips its bit 0; INJ_CODE sends it as an invalid code.
  // The next one waits until the host has Acked it: each one corrupted is one
  // Nak, whatever N, as TLPs sent behind it before the Nak are dropped unNaked.
  pipe_data_t inj_flip;  // XORed into the word sent

  if (PLUS_ERR_INJ) begin : g_inj
    logic      [15:0] inj_cnt;  // new TLPs still to pass before the next one corrupted
    logic             inj_wait;  // one corrupted, not yet Acked
    seq_num_t         inj_seq;  // ... its number
    logic             inj_tlp;  // the TLP going out is corrupted
    inj_mode_e        inj_mode;  // ... so
    logic             new_tlp;  // a TLP never sent starts out now
    logic             pick;  // ... corrupt it
    logic             inj_word;  // the word with the LCRC byte goes out now
    seq_num_t         acked_to;  // the Ack's number, from inj_seq

    assign new_tlp = tlp_sending & at_first & (tx_seq == next_seq);
    assign pick     = new_tlp
                    & (inj_cnt == '0)
                    & ~inj_wait
                    & ((inj.mode == INJ_LCRC) | (inj.mode == INJ_CODE));
    assign inj_word = tlp_sending & inj_tlp & rdata.last;
    assign acked_to = rx_dllp.cred.data - inj_seq;

    always_ff @(posedge clk or posedge reset) begin
      if (reset) begin
        inj_cnt  <= '0;
        inj_wait <= 1'b0;
        inj_seq  <= '0;
        inj_tlp  <= 1'b0;
        inj_mode <= INJ_OFF;
        inj_made <= 1'b0;
      end
      else begin
        inj_made <= inj_word;
        if (pick) begin
          inj_cnt  <= (inj.every == '0) ? '0 : inj.every - 1'b1;
          inj_wait <= 1'b1;
          inj_seq  <= tx_seq;
          inj_tlp  <= 1'b1;
          inj_mode <= inj.mode;
        end
        else if (new_tlp && (inj_cnt != '0)) begin
          inj_cnt <= inj_cnt - 1'b1;
        end
        // out, or cut short (a Recovery): its replay goes out good
        if (inj_word || go_back) begin
          inj_tlp <= 1'b0;
        end
        // Acked, by an Ack or a Nak, up to it or beyond
        if (released && !acked_to[11]) begin
          inj_wait <= 1'b0;
        end
        if (inactive) begin
          inj_wait <= 1'b0;
          inj_tlp  <= 1'b0;
        end
      end
    end

    logic  unused;  // the reserved bits; of the Ack's distance, only its sign
    assign unused = ^{inj.rsvd, acked_to[10:0]};

    always_comb begin
      inj_flip = '0;
      tlp_bad  = '0;
      if (inj_word && (inj_mode == INJ_LCRC)) begin
        inj_flip[0]  = rdata.half;
        inj_flip[24] = ~rdata.half;
      end
      if (inj_word && (inj_mode == INJ_CODE)) begin
        tlp_bad[0] = rdata.half;
        tlp_bad[3] = ~rdata.half;
      end
    end
  end
  else begin : g_no_inj
    assign inj_flip = '0;
    assign tlp_bad  = '0;
    assign inj_made = 1'b0;

    logic  unused;
    assign unused = ^inj;
  end

  // K flags: STP in byte 0 of the first word. END in the last byte of the
  // last word, or in its middle when its upper half is empty.
  always_comb begin
    tlp_sym.data     = rdata.data ^ inj_flip;
    tlp_sym.kcode    = '0;
    tlp_sym.kcode[0] = at_first;
    tlp_sym.kcode[3] = rdata.last & rdata.half;
    tlp_sym.kcode[7] = rdata.last & ~rdata.half;
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      rp          <= '0;
      rp_next     <= '0;
      tx_seq      <= '0;
      tx_slot     <= '0;
      next_seq    <= '0;
      at_first    <= 1'b1;
      fetched     <= 1'b0;
      replay_wait <= 1'b0;
    end
    else begin
      fetched <= 1'b1;
      rp_next <= slot_addr(slot_add(tx_slot, slot_t'(1)));
      if (replay) begin
        replay_wait <= 1'b1;
      end
      if (tlp_sending) begin
        rp       <= raddr;
        at_first <= rdata.last;
        if (rdata.last) begin
          tx_seq  <= tx_seq + 1'b1;
          tx_slot <= slot_add(tx_slot, slot_t'(1));
          if (tx_seq == next_seq) begin  // sent for the first time
            next_seq <= next_seq + 1'b1;
          end
        end
      end
      else if (go_back) begin
        rp          <= slot_addr(rel_slot);
        tx_seq      <= rel_seq;
        tx_slot     <= rel_slot;
        fetched     <= 1'b0;
        replay_wait <= replay;
      end
      if (inactive) begin  // the ring and the numbers start over (3.5.2.1, #32)
        rp          <= '0;
        tx_seq      <= '0;
        tx_slot     <= '0;
        next_seq    <= '0;
        at_first    <= 1'b1;
        fetched     <= 1'b0;
        replay_wait <= 1'b0;
      end
    end
  end

`ifndef SYNTHESIS
  logic  empty;  // every TLP stored is Acked (the benches read it)
  assign empty = (store_seq == rel_seq);

  logic rw_met;  // rdata came from a read that met a write
  always @(posedge clk or posedge reset) begin : a_buffer_rw
    rw_met <= ~reset & we & (waddr == raddr);
    assert (!(!reset && !inactive && rw_met && tlp_sending))
    else begin
      $error("retry_buffer: word %0d is sent, but was read as it was written", rp);
    end
  end

  // The slot of the word written: a word waiting in pend keeps the slot it
  // was made in, as store_slot moves on before pend is written
  addr_t pend_base, w_base;
  always @(posedge clk) begin
    if ((tail0 && half_q) || m_we) begin
      pend_base <= slot_addr(store_slot);
    end
  end
  assign w_base = pend_vld ? pend_base : slot_addr(store_slot);

  always @(posedge clk or posedge reset) begin : a_store
    if (!reset && !inactive) begin
      // tkeep: TLP_KEEP_DW0 only on a TLP's last beat (dll_pkg)
      assert (!tlp_beat || keep_ok(s_axis_tlp.tkeep, s_axis_tlp.tlast))
      else begin
        $error("retry_buffer: tkeep %02h, tlast %0b", s_axis_tlp.tkeep, s_axis_tlp.tlast);
      end
      assert (!(tlp_begin && s_axis_tlp.tlast))
      else begin
        $error("retry_buffer: a TLP of one beat: first and last");
      end
      assert (!(tlp_begin && !tlp_ready))
      else begin
        $error("retry_buffer: a TLP begins while tready is low");
      end
      assert (!(tlp_begin && tail0))
      else begin
        $error("retry_buffer: a TLP begins before the LCRC of the one before is stored");
      end
      assert (!(tail0 && half_q && pend_vld))
      else begin
        $error("retry_buffer: a half end while a word still waits");
      end
      assert ((pend_vld ? pend_last : (m_we & m_last)) == (we & wdata.last))
      else begin
        $error("retry_buffer: a TLP's last word not counted as written");
      end
      assert (!(tlp_begin && ((store_seq - rel_seq) >= seq_num_t'(SLOTS))))
      else begin
        $error("retry_buffer: TLP %0d has no slot", store_seq);
      end
      assert (!(we && ((int'(waddr) < int'(w_base)) || (int'(waddr) >= int'(w_base) + SLOT_WORDS))))
      else begin
        $error("retry_buffer: word %0d is outside its slot at %0d", waddr, w_base);
      end
      assert (!(tlp_avail && empty))
      else begin
        $error("retry_buffer: TLP %0d can start, but every TLP is Acked", tx_seq);
      end
      assert (!(tlp_sending && at_first && (tx_seq == done_seq)))
      else begin
        $error("retry_buffer: TLP %0d is sent before it is stored", tx_seq);
      end
    end
  end
`endif

endmodule : retry_buffer

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     3.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
