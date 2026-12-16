// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   retry_buffer: the TLPs sent, each kept until the host's Ack, and all that
//   decides when they go out again (PCIe 2.1, 3.5.2.1). One block RAM with
//   SLOTS places of SLOT_WORDS words each, used in turn.
//
//   - Store: a TLP comes from the TL word by word. STP and its sequence number
//     go ahead, the LCRC and END behind, so the RAM holds the bytes as they go
//     out. A word's last and half marks (where END is) use the RAM's spare bits.
//   - Send: from the RAM, a word a PCLK, the next TLP right behind if it is
//     stored and dll_tx has nothing else to send.
//   - Ack, Nak: ackd_seq is the last TLP Acked; its slot and those before it are
//     free. A Nak asks for a replay too.
//   - Replay: sending goes back to the TLP behind ackd_seq, once the one under
//     way is out. An Ack that overtakes a replay moves it on the same way: a TLP
//     already Acked is not sent again.
//   - REPLAY_TIMER, REPLAY_NUM: no Ack in time is a replay too; the fourth in a
//     row with nothing Acked first asks the LTSSM to retrain.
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
    input  logic        mps_256,          // Max_Payload_Size 256, not 128

    input  tlp_beat_t   tlp,              // from the TL
    output logic        tlp_ready,

    input  fc_dllp_t    rx_dllp,          // Acks and Naks among them

    // dll_tx
    output logic        tlp_avail,        // a TLP can start
    input  logic        tlp_sending,      // it goes out: tlp_sym is a word a PCLK
    output logic        tlp_last,         // ... its last word
    output logic        tlp_next,         // ... and another one can follow right behind
    output pipe_sym_t   tlp_sym,
    output pipe_flags_t tlp_bad,          // ... a symbol of it to send as an invalid code

    // error injection (top_pkg PLUS_ERR_INJ): the host's control word, and a
    // pulse as a TLP goes out corrupted
    input  err_inj_t    inj,
    output logic        inj_made,

    output logic        retrain,          // to the LTSSM, until it leaves L0

    // pulses, for the error log and the link counters
    output logic        replay_timeout,
    output logic        replay_rollover,
    output logic        protocol_err,     // an Ack or Nak for a TLP never sent
    output logic        nak_rcvd
);

  localparam int ADDR_W     = RETRY_ADDR_WIDTH;
  localparam int DEPTH      = 1 << ADDR_W;
  // A largest TLP: STP and sequence number, a 4-DW header, PCIE_MPS_BYTES, the LCRC and END
  localparam int SLOT_WORDS = (3 + 16 + PCIE_MPS_BYTES + 5 + 7) / 8;
  localparam int SLOTS      = DEPTH / SLOT_WORDS;
  localparam int SLOT_W     = $clog2(SLOTS);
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
  seq_num_t        store_seq;  // the TLP to store, or being stored
  slot_t           store_slot;
  addr_t           wp;  // the next word to write
  logic            in_tlp;
  logic            tlp_begin;
  logic            tlp_beat;
  logic            tlp_end;
  logic            half;  // only the low half of the last word is TLP
  logic            half_q;
  logic            tail0;  // the PCLK after the last word
  logic            tail1;  // the one after that, for a half word end
  logic            tail_end;  // the TLP's last word is written now
  logic     [23:0] carry;
  logic     [55:0] tail_bytes;  // the TLP bytes of the word the LCRC starts in

  assign tlp_begin = tlp.valid & tlp.first & ~in_tlp;
  assign tlp_beat  = tlp_begin | (tlp.valid & in_tlp);
  assign tlp_end   = tlp_beat & tlp.last;
  assign half      = tlp.last & tlp.half;
  assign tail_end  = half_q ? tail1 : tail0;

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

  // A word a PCLK into the RAM. STP and the sequence number come first, so a
  // TLP word straddles two RAM words: its last 3 bytes wait in carry for the
  // next one. The words with the LCRC go in once crc has the last TLP word
  logic  we;
  word_t wdata;
  always_comb begin
    we    = 1'b0;
    wdata = '0;
    if (tlp_beat) begin
      we         = ~half;  // half a word waits in tail_bytes for the LCRC
      wdata.data = {tlp.data[39:0], tlp_begin ? prefix : carry};
    end
    else if (tail0 && half_q) begin
      we         = 1'b1;
      wdata.data = {lcrc[7:0], tail_bytes};
    end
    else if (tail0) begin
      we         = 1'b1;
      wdata.last = 1'b1;
      wdata.data = {K_END, lcrc, tail_bytes[23:0]};
    end
    else if (tail1) begin
      we         = 1'b1;
      wdata.last = 1'b1;
      wdata.half = 1'b1;
      wdata.data = {32'b0, K_END, lcrc[31:8]};
    end
  end

  always_ff @(posedge clk) begin
    if (tlp_beat) begin
      carry      <= tlp.data[63:40];
      tail_bytes <= half ? {tlp.data[31:0], carry} : {32'b0, tlp.data[63:40]};
    end
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      in_tlp     <= 1'b0;
      half_q     <= 1'b0;
      tail0      <= 1'b0;
      tail1      <= 1'b0;
      crc        <= lcrc_seed('0);
      store_seq  <= '0;
      store_slot <= '0;
      wp         <= '0;
    end
    else begin
      tail0 <= tlp_end;
      tail1 <= tail0 & half_q;
      if (tlp_beat) begin
        in_tlp <= ~tlp.last;
        half_q <= half;
        crc    <= lcrc_next(crc, tlp.data, half);
      end
      if (tail_end) begin
        store_seq  <= store_seq + 1'b1;
        crc        <= lcrc_seed(store_seq + 1'b1);
        store_slot <= slot_add(store_slot, slot_t'(1));
        wp         <= slot_addr(slot_add(store_slot, slot_t'(1)));
      end
      else if (we) begin
        wp <= wp + 1'b1;
      end
      if (inactive) begin
        in_tlp     <= 1'b0;
        tail0      <= 1'b0;
        tail1      <= 1'b0;
        store_seq  <= '0;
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
  logic room;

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
      room         <= 1'b0;
    end
    else begin
      if (released) begin
        ackd_seq <= rx_dllp.cred.data;
        rel_slot <= slot_add(rel_slot, slot_t'(ahead));
      end
      // ((NEXT_TRANSMIT_SEQ - 1) - AckNak_Seq_Num) mod 4096 > 2048: a Data Link
      // Protocol Error (3.5.2.1, Figure 3-16). One before ackd_seq is old: no error
      protocol_err <= acknak & active & left[11] & (left[10:0] != '0);
      nak_rcvd     <= acknak & nak & active;
      // a count a PCLK old, so one more TLP can come in: the last slot
      room         <= (store_seq - rel_seq) < seq_num_t'(SLOTS - 1);
      tlp_ready    <= room & active & ~(tlp_beat ? ~tlp.last : in_tlp);
      if (inactive) begin
        ackd_seq <= '1;
        rel_slot <= '0;
      end
    end
  end

  // ---- When to replay ------------------------------------------------------------------
  // REPLAY_TIMER, Table 3-4, x1, 2.5 GT/s, from a TLP's last Symbol: 711 Symbol
  // Times at Max_Payload_Size 128, 1248 at 256, -0%/+100%. We take nearly twice
  // that, so that a host with slow Acks (a Raspberry Pi CM5: about 1000) causes no
  // replays. It runs while a TLP sent is not Acked, in L0 only, and starts over with
  // a replay and with an Ack that frees a TLP
  localparam int TIMER_128 = 1400 / DATA_BYTES;
  localparam int TIMER_256 = 2480 / DATA_BYTES;
  localparam int TIMER_W   = $clog2(TIMER_256 + 1);
  logic [TIMER_W-1:0] timer;
  logic               timer_end;
  logic [        1:0] replay_num;  // REPLAY_NUM: replays with nothing Acked in between
  logic               wait_l0;  // a replay waits for L0
  logic               replay;  // a pulse: go back to the oldest TLP kept

  assign timer_end = (timer == (mps_256 ? TIMER_W'(TIMER_256 - 1) : TIMER_W'(TIMER_128 - 1)));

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

      // The fourth replay in a row first asks the LTSSM to retrain, held until it
      // has left L0. One asked outside L0, the host retraining, waits the same way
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

  assign tlp_avail = fetched & ~replay & ~replay_wait & ~overtaken & (tx_seq != store_seq);
  assign tlp_last  = rdata.last;
  assign tlp_next  = ~replay & ~replay_wait & ~overtaken & ((tx_seq + 1'b1) != store_seq);

  // GateMate block RAM has no read-first mode: a read that meets a write of the
  // same word reads X here, as it does in the RAM. They meet only where the
  // word read is not used yet (a_buffer_rw)
  word_t buffer[DEPTH];
  always_ff @(posedge clk) begin
    if (we) begin
      buffer[wp] <= wdata;
    end
    rdata <= (we & (wp == raddr)) ? 'x : buffer[raddr];
  end

  // ---- Error injection (PLUS_ERR_INJ) ----------------------------------------------------
  // One new TLP in inj.every corrupted on its first transmission: the RAM keeps
  // it whole, so its replay is good. The corrupted symbol is an LCRC byte of
  // the last word (the low one in it: byte 3, or byte 0 when END is in the
  // middle), so the TLP's header and data still arrive as sent. INJ_LCRC flips
  // its bit 0; INJ_CODE has the PHY send it as an invalid code (tlp_bad). Not
  // another until the host has Acked it: each one corrupted is then one Nak,
  // whatever N, as TLPs sent behind it before the Nak are dropped unNaked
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
      // the LCRC byte: byte 0 when END is in the middle (half), else byte 3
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

  // K flags: STP in byte 0 of the first word, END in the last byte of the last
  // word, or in the middle of it when its upper half is empty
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
  assign empty = (store_seq == rel_seq) & ~in_tlp & ~tail0 & ~tail1;

  logic rw_met;  // rdata came from a read that met a write
  always @(posedge clk or posedge reset) begin : a_buffer_rw
    rw_met <= ~reset & we & (wp == raddr);
    assert (!(!reset && !inactive && rw_met && tlp_sending))
    else begin
      $error("retry_buffer: word %0d is sent, but was read as it was written", rp);
    end
  end

  always @(posedge clk or posedge reset) begin : a_store
    if (!reset && !inactive) begin
      assert (!(tlp_begin && (tail0 || tail1)))
      else begin
        $error("retry_buffer: a TLP begins before the LCRC of the one before is stored");
      end
      assert (!(tlp_begin && (seq_num_t'(store_seq - rel_seq) >= seq_num_t'(SLOTS))))
      else begin
        $error("retry_buffer: TLP %0d has no slot", store_seq);
      end
      assert (!(we && (wp >= slot_addr(store_slot) + addr_t'(SLOT_WORDS))))
      else begin
        $error("retry_buffer: TLP %0d is too long for its slot", store_seq);
      end
      assert (!(tlp_avail && empty))
      else begin
        $error("retry_buffer: TLP %0d can start, but every TLP is Acked", tx_seq);
      end
      assert (!(tlp_sending && at_first && (tx_seq == store_seq)))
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
