// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
//                   Copyright (C) 2026 Chili.CHIPS
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1. Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
//
// 3. Neither the name of the copyright holder nor the names of its
// contributors may be used to endorse or promote products derived
// from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
// IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
// TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
// PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//
//              https://opensource.org/license/bsd-3-clause
//==========================================================================

module virtual_channel
  import pipe_pkg::*;
  import dll_pkg::*;
#(
    localparam int PATTERN_WIDTH = DLLP_W
) (
    input  logic            clk,
    input  logic            reset,
    input  logic            linkup,
    input  logic            l0,                      // the LTSSM in L0 (not retraining)
    input  logic      [2:0] virtual_channel_number,
    // Credits data from Transaction Layer
    input  fc_dllp_t        tx_dllp,
    // Received data from Physical Layer
    input  pipe_sym_t       rx_sym,
    input  logic            rx_err,                  // ... a Receiver Error in the word (the MAC)
    // TLP data from Transaction Layer
    input  tlp_beat_t       tx_tlp,
    output logic            tx_tlp_ready,            // the retry buffer has room for a TLP
    // Transmitted data to Physical Layer
    output pipe_sym_t       tx_sym,
    // Extracted credits data
    output fc_dllp_t        rx_dllp,
    // Received TLP data to Transaction Layer
    output tlp_beat_t       rx_tlp,
    output dl_state_e       o_fsm_state,
    input  logic            skp_due,                 // the MAC needs a word without a packet
    input  logic            mps_256,                 // Max_Payload_Size 256, not 128
    output logic            retrain,                 // to the LTSSM: REPLAY_NUM rolled over
    output dl_err_t         dl_err,                  // to the TL: the errors detected
    output dl_ev_t          dl_ev                    // to the link counters
);
  // FSM
  logic      initfc1_en;
  logic      initfc2_en;
  dl_state_e fsm_state;
  logic  link_active;
  assign link_active   = (fsm_state == DL_ACTIVE);
  assign o_fsm_state   = fsm_state;
  logic  link_inactive;
  assign link_inactive = (fsm_state == DL_INACTIVE);
  logic  tlp_rx_enable;
  assign tlp_rx_enable = (fsm_state == DL_ACTIVE) | (fsm_state == DL_INITFC2);
  // Tx side
  pipe_sym_t                      tx_sym_c;

  logic                           dllp_initfc1_sent;
  logic                           dllp_initfc2_sent;

  // Rx side
  logic       [PATTERN_WIDTH-1:0] data_dllp;
  dllp_sub_t                      update_type;
  dllp_type_e                     packet_type;
  fc_hdr_t                        hdrfc;
  fc_data_t                       datafc;
  logic                           crc_valid;
  logic                           sdp_detected;

  pipe_data_t                     rx_data_tl;
  logic                           rx_valid_tl;
  logic                           rx_first_tl;
  logic                           rx_last_tl;

  pipe_data_t                     data_tl;
  logic                           stp_detected;
  logic                           end_detected;
  tlp_seq_t                       sequence_number;
  logic       [             31:0] lcrc;
  logic                           tlp_valid;
  logic                           tlp_half;

  logic                           nak_trigger;
  seq_num_t                       nak_seq_num;
  logic                           ack_trigger;
  seq_num_t                       ack_seq_num;

  logic       [              2:0] initfc1_received_flag;
  logic                           initfc1_seq_received;
  logic       [              2:0] initfc2_received_flag;
  logic                           initfc2_seq_received;

  logic                           ack_received_flag;
  logic                           nak_received_flag;
  seq_num_t                       acknak_seq_num;
  logic       [             11:0] ackd_seq;
  logic                           tlp_released_flag;
  logic                           tlp_retransmit_flag;
  seq_num_t                       next_seq_num;  // NEXT_TRANSMIT_SEQ, from the TX side
  seq_num_t                       ack_ahead;  // the Ack's distance from ACKD_SEQ
  seq_num_t                       unacked;  // TLPs sent and not Acked
  logic                           acknak_valid;  // the Ack/Nak names a TLP sent
  logic                           acks_tlp;  // it acknowledges the TLP: release
  logic                           nak_replay;  // a Nak that asks for a replay
  logic                           tlp_can_take;  // the retry buffer has room
  logic       [             10:0] replay_timer;  // REPLAY_TIMER, in PCLKs
  logic                           replay_timeout;  // it expired: replay
  logic       [              1:0] replay_num;  // REPLAY_NUM
  logic                           retrain_wait;  // a replay waits for the retraining
  logic                           replay_go;  // start the replay now
  logic                           replay_rollover;  // REPLAY_NUM rolls over from 3 to 0
  seq_num_t                       sent_ahead;  // the Ack/Nak's distance from the last TLP sent
  logic                           protocol_err;  // it names a TLP never sent
  logic                           bad_tlp;
  logic                           bad_dllp;
  logic                           dup_tlp;  // a duplicate TLP received
  logic                           nak_sent;  // a Nak went out

  // Parameters
  // Define cycle time based on data width
  localparam int CYCLE_TIME         = 4 * DATA_BYTES;  // PCLK period in ns at 2.5 GT/s
  // REPLAY_TIMER limit (PCIe 2.1, Table 3-4), x1, 2.5 GT/s, from a TLP's last
  // Symbol: 711 Symbol Times at Max_Payload_Size 128, 1248 at 256, tolerance
  // -0% / +100%. We count nearly twice that, so that a host with slow Acks (a
  // Raspberry Pi CM5: about 1000) causes no replays
  localparam int REPLAY_SYMBOLS_128 = 1400;
  localparam int REPLAY_SYMBOLS_256 = 2480;
  logic [10:0] replay_limit;  // in PCLKs; the host sets it once, at configuration
  assign replay_limit = mps_256
                      ? 11'(REPLAY_SYMBOLS_256 / DATA_BYTES - 1)
                      : 11'(REPLAY_SYMBOLS_128 / DATA_BYTES - 1);
  // 30 us in PCLK cycles
  localparam logic [13:0] UPDATEFC_CYCLE_CNT = 14'(30000 / CYCLE_TIME - 1);
  logic      updatefc_counter_flag;
  logic      initfc1;
  logic      initfc2;
  dl_state_e fsm_state_d;
  logic  fsm_state_changed;
  assign fsm_state_changed = (fsm_state != fsm_state_d);

  logic  nullified;  // the TLP that ends now ended with EDB
  logic  receiver_error;  // the TLP that ends now, or the DLLP, had a Receiver Error
  logic  end_lost;
  assign end_lost = 1'b0;  // no source yet; packet_handler also ends a TLP at MAX_TLP_WORDS

  packet_handler u_dllp_assembly (
      .clk      (clk),
      .reset    (reset),
      .rx_sym   (rx_sym),
      .rx_err   (rx_err),
      .end_lost (end_lost), // tlp_rx_buffer for one TLP is full but no END is detected

      .sdp_detected    (sdp_detected),
      .stp_detected    (stp_detected),
      .end_detected    (end_detected),
      .nullified       (nullified),
      .receiver_error  (receiver_error),
      .data_dllp       (data_dllp),
      .data_tl         (data_tl),
      .sequence_number (sequence_number),
      .lcrc            (lcrc),
      .tlp_valid       (tlp_valid),
      .tlp_half        (tlp_half)
  );

  virtual_channel_rx u_vc_rx (
      .clk           (clk),
      .reset         (reset),
      .link_active   (tlp_rx_enable),
      .link_inactive (link_inactive),

      .dllp_data    (data_dllp),
      .sdp_detected (sdp_detected),

      .tlp_data        (data_tl),
      .stp_detected    (stp_detected),
      .end_detected    (end_detected),
      .nullified       (nullified),
      .receiver_error  (receiver_error),
      .sequence_number (sequence_number),
      .lcrc            (lcrc),
      .tlp_valid       (tlp_valid),
      .tlp_half        (tlp_half),

      .update_type (update_type),
      .packet_type (packet_type),
      .hdrfc       (hdrfc),
      .datafc      (datafc),
      .crc_valid   (crc_valid),

      .rx_tlp_data  (rx_data_tl),
      .rx_tlp_valid (rx_valid_tl),
      .rx_tlp_first (rx_first_tl),
      .rx_tlp_last  (rx_last_tl),

      .nak_trigger (nak_trigger),
      .nak_seq_num (nak_seq_num),
      .ack_trigger (ack_trigger),
      .ack_seq_num (ack_seq_num),

      .dup_tlp  (dup_tlp),
      .bad_tlp  (bad_tlp),
      .bad_dllp (bad_dllp)
  );

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      rx_tlp <= '0;
    end
    else begin
      rx_tlp.data  <= rx_data_tl;
      rx_tlp.first <= rx_first_tl;
      rx_tlp.last  <= rx_last_tl;
      rx_tlp.valid <= rx_valid_tl;
      rx_tlp.half  <= 1'b0;
    end
  end

  // Received DLLP data is sent to TLP
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      rx_dllp <= '0;  // not valid, DLLP_OTHER, FC_P, no credits
    end
    else begin
      rx_dllp.valid <= 1'b0;
      if (crc_valid) begin
        rx_dllp.update_type <= update_type.fc;
        rx_dllp.packet_type <= packet_type;
        rx_dllp.valid       <= crc_valid;
        rx_dllp.cred.hdr    <= hdrfc;
        rx_dllp.cred.data   <= datafc;
      end
    end
  end

  // Init sequence handling
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      initfc1_received_flag <= 3'b000;
      initfc2_received_flag <= 3'b000;
    end
    else if (fsm_state == DL_INACTIVE) begin
      initfc1_received_flag <= 3'b000;
      initfc2_received_flag <= 3'b000;
    end
    else if (crc_valid) begin
      if (initfc1_en) begin
        // FC_INIT1 also takes InitFC2: the partner may be a step ahead
        if (packet_type == DLLP_INITFC1 || packet_type == DLLP_INITFC2) begin
          unique case (update_type.fc)
            FC_P:    initfc1_received_flag[0] <= 1'b1;
            FC_NP:   initfc1_received_flag[1] <= 1'b1;
            FC_CPL:  initfc1_received_flag[2] <= 1'b1;
            default: ;
          endcase
        end
      end
      else if (initfc2_en) begin
        if (packet_type == DLLP_INITFC2) begin
          unique case (update_type.fc)
            FC_P:    initfc2_received_flag[0] <= 1'b1;
            FC_NP:   initfc2_received_flag[1] <= 1'b1;
            FC_CPL:  initfc2_received_flag[2] <= 1'b1;
            default: ;
          endcase
        end
      end
    end
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      initfc1_seq_received <= 1'b0;
      initfc2_seq_received <= 1'b0;
    end
    else if (fsm_state == DL_INACTIVE) begin
      initfc1_seq_received <= 1'b0;
      initfc2_seq_received <= 1'b0;
    end
    else begin
      if (&initfc1_received_flag) begin
        initfc1_seq_received <= 1'b1;
      end
      if (&initfc2_received_flag
          || (initfc2_en && (stp_detected || (crc_valid && packet_type == DLLP_UPDATEFC)))) begin
        initfc2_seq_received <= 1'b1;
      end
    end
  end

  // InitFC1 and InitFC2: a set on entering the state, then each one starts the
  // next (3.3.1: repeated frequently while nothing else waits, #5). A few words
  // stay free between two sets, for the MAC's SKP Ordered Sets
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      fsm_state_d <= DL_INACTIVE;
      initfc1     <= 1'b0;
      initfc2     <= 1'b0;
    end
    else begin
      fsm_state_d <= fsm_state;
      initfc1     <= initfc1_en & (fsm_state_changed | dllp_initfc1_sent);
      initfc2     <= initfc2_en & (fsm_state_changed | dllp_initfc2_sent);
    end
  end

  // Ack and Nak handling
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      ack_received_flag <= 1'b0;
      nak_received_flag <= 1'b0;
      acknak_seq_num    <= 12'b0;
    end
    else if (crc_valid) begin
      ack_received_flag <= 1'b0;
      nak_received_flag <= 1'b0;
      if (packet_type == DLLP_OTHER && update_type.other == DLLP_ACK) begin
        ack_received_flag <= 1'b1;
        acknak_seq_num    <= datafc;
      end
      else if (packet_type == DLLP_OTHER && update_type.other == DLLP_NAK) begin
        nak_received_flag <= 1'b1;
        acknak_seq_num    <= datafc;
      end
    end
    else begin
      ack_received_flag <= 1'b0;
      nak_received_flag <= 1'b0;
      acknak_seq_num    <= 12'b0;
    end
  end

  // The Ack/Nak against the TLPs sent: AckNak_Seq_Num from ACKD_SEQ (the last
  // Acked) to NEXT_TRANSMIT_SEQ - 1 (the last sent) names a TLP sent
  assign ack_ahead = acknak_seq_num - ackd_seq;
  assign unacked = next_seq_num - ackd_seq - 1'b1;
  assign acknak_valid = (ack_ahead <= unacked);
  // An Ack or a Nak that names a TLP after ACKD_SEQ acknowledges it (3.5.2.1:
  // a Nak does too, for the TLPs up to its number): release it
  assign acks_tlp = (ack_received_flag | nak_received_flag) & (ack_ahead != 12'b0) & acknak_valid;
  // A Nak also asks to replay the TLPs sent after the one it names
  assign nak_replay = nak_received_flag & acknak_valid & (ack_ahead != unacked);
  // An Ack or a Nak ahead of the last TLP sent, ((NEXT_TRANSMIT_SEQ - 1) -
  // AckNak_Seq_Num) mod 4096 > 2048: a Data Link Protocol Error (3.5.2.1,
  // Figure 3-16). One before ACKD_SEQ is an old one: discarded, no error
  assign sent_ahead = ack_ahead - unacked;
  assign protocol_err = (ack_received_flag | nak_received_flag)
                      & link_active
                      & (sent_ahead != 12'b0)
                      & (sent_ahead < SEQ_HALF);

  // Release and retransmit handling. An Ack for a TLP never sent is a Data
  // Link Protocol Error (3.5.2.1) and changes nothing; a replay asked in the
  // same clock is not lost to it
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      ackd_seq            <= 12'hFFF;
      tlp_released_flag   <= 1'b0;
      tlp_retransmit_flag <= 1'b0;
    end
    else if (link_inactive) begin
      ackd_seq            <= 12'hFFF;
      tlp_released_flag   <= 1'b0;
      tlp_retransmit_flag <= 1'b0;
    end
    else begin
      if (acks_tlp) begin
        ackd_seq <= acknak_seq_num;  // the retry buffer releases up to it
      end
      tlp_released_flag   <= acks_tlp;
      tlp_retransmit_flag <= replay_go;
    end
  end

  // REPLAY_TIMER (PCIe 2.1, 3.5.2.1): runs while a TLP sent is not Acked, from
  // the last word of the first one. It restarts on a replay and on an Ack that
  // releases a TLP, and holds its value while the LTSSM retrains (not in L0).
  // On expiry, a replay
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      replay_timer   <= '0;
      replay_timeout <= 1'b0;
    end
    else begin
      replay_timeout <= 1'b0;
      if (!link_active || (unacked == 12'b0) || tlp_released_flag || tlp_retransmit_flag) begin
        replay_timer <= '0;
      end
      else if (l0) begin
        if (replay_timer == replay_limit) begin
          replay_timer   <= '0;
          replay_timeout <= 1'b1;
        end
        else begin
          replay_timer <= replay_timer + 1'b1;
        end
      end
    end
  end

  // REPLAY_NUM (3.5.2.1): every replay, by Nak or by REPLAY_TIMER, counts;
  // an Ack or Nak that releases a TLP clears it, before its own replay counts.
  // When it rolls over from 3 to 0,
  // the replay waits: retrain asks the LTSSM for Recovery, held until the
  // LTSSM leaves L0, and the replay starts once it is back in L0. A replay
  // asked while the link is not in L0 (the partner retraining) waits for L0
  // the same way, with no retrain of our own
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      replay_num      <= '0;
      retrain         <= 1'b0;
      retrain_wait    <= 1'b0;
      replay_go       <= 1'b0;
      replay_rollover <= 1'b0;
    end
    else if (link_inactive) begin
      replay_num      <= '0;
      retrain         <= 1'b0;
      retrain_wait    <= 1'b0;
      replay_go       <= 1'b0;
      replay_rollover <= 1'b0;
    end
    else begin
      replay_go       <= 1'b0;
      replay_rollover <= 1'b0;
      if (!l0) begin
        retrain <= 1'b0;  // the LTSSM has left L0
      end
      if (acks_tlp) begin
        replay_num <= '0;
      end
      if (acks_tlp && (ack_ahead == unacked)) begin  // all Acked: nothing left to replay
        retrain      <= 1'b0;
        retrain_wait <= 1'b0;
      end
      else if (retrain_wait) begin
        if (l0 && !retrain) begin  // retrained: L0 again
          retrain_wait <= 1'b0;
          replay_go    <= 1'b1;
        end
      end
      else if (nak_replay || replay_timeout) begin
        replay_num      <= acks_tlp ? 2'd1 : replay_num + 1'b1;
        replay_rollover <= (replay_num == 2'd3) & ~acks_tlp;
        if (!l0) begin  // the partner retrains: replay once back in L0
          retrain_wait <= 1'b1;
        end
        else if ((replay_num == 2'd3) && !acks_tlp) begin
          retrain      <= 1'b1;
          retrain_wait <= 1'b1;
        end
        else begin
          replay_go <= 1'b1;
        end
      end
    end
  end

  // The errors to the TL (PCIe 2.1, 6.2.5): Receiver Error, Bad TLP and Bad
  // DLLP as the packet ends, the replay ones as they happen
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      dl_err <= '0;
    end
    else begin
      dl_err.receiver        <= receiver_error;
      dl_err.bad_tlp         <= bad_tlp;
      dl_err.bad_dllp        <= bad_dllp;
      dl_err.replay_rollover <= replay_rollover;
      dl_err.replay_timeout  <= replay_timeout;
      dl_err.protocol        <= protocol_err;
    end
  end

  // Naks and duplicates, for the link counters
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      dl_ev <= '0;
    end
    else begin
      dl_ev.nak_rcvd <= nak_received_flag & link_active;
      dl_ev.nak_sent <= nak_sent;
      dl_ev.dup_tlp  <= dup_tlp;
    end
  end

  logic  updatefc_clear;  // the UpdateFC timer runs only while the link is active
  logic  updatefc_req;
  assign updatefc_clear = ~link_active;
  // Back in L0, at once: one under way as the LTSSM left it was cut, and the
  // next by the timer could be 60 us after the last good one (2.6.1.2: 45, #32)
  logic  l0_q;
  assign updatefc_req   = (updatefc_counter_flag | (l0 & ~l0_q)) & link_active;

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      l0_q <= 1'b0;
    end
    else begin
      l0_q <= l0;
    end
  end

  dll_clk_counter #(
      .BIT_WIDTH (14)  // Width of Count Register
  ) u_updatefc_counter (
      .i_clk     (clk),
      .i_reset   (reset),
      .i_clear   (updatefc_clear),
      .max_count (UPDATEFC_CYCLE_CNT),
      .o_flag    (updatefc_counter_flag)
  );

  virtual_channel_tx u_vc_tx (
      .clk           (clk),
      .reset         (reset),
      .link_inactive (link_inactive),
      .l0            (l0),

      .virtual_channel (virtual_channel_number),
      .tl_dllp         (tx_dllp),
      .updatefc_req    (updatefc_req),

      .initfc1_en    (initfc1_en),
      .initfc2_en    (initfc2_en),
      .initfc1_req   (initfc1),
      .initfc2_req   (initfc2),
      //.tlp_en(tlp_en),
      .tlp_valid     (tx_tlp.valid),
      .tlp_first     (tx_tlp.first),
      .tlp_last      (tx_tlp.last),
      .tlp_last_half (tx_tlp.half),
      .tlp_data      (tx_tlp.data),

      .ackd_seq        (ackd_seq),
      .skp_due         (skp_due),
      .retransmit_flag (tlp_retransmit_flag),

      .nak_trigger         (nak_trigger),
      .ack_trigger         (ack_trigger),
      .nak_sequence_number (nak_seq_num),
      .ack_sequence_number (ack_seq_num),

      .dllp_initfc1_sent (dllp_initfc1_sent),
      .dllp_initfc2_sent (dllp_initfc2_sent),

      .nak_sent     (nak_sent),
      .next_seq_num (next_seq_num),
      .tlp_can_take (tlp_can_take),
      //.dllp_sent(dllp_sent),
      //.tlp_sent(tlp_sent),
      .tx_sym       (tx_sym_c)
  );

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      tx_tlp_ready <= 1'b0;
    end
    else begin
      // the retry buffer has room, no TLP comes in, and the FSM is in active state
      tx_tlp_ready <= tlp_can_take & (fsm_state == DL_ACTIVE);
    end
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      tx_sym <= '0;
    end
    else begin
      tx_sym <= tx_sym_c;
    end
  end

  dll_fsm u_init_fsm (
      .reset             (reset),
      .i_clk             (clk),
      .i_link_up         (linkup),
      .i_initfc1_rx_done (initfc1_seq_received),
      .i_initfc1_tx_done (dllp_initfc1_sent),
      .i_initfc2_rx_done (initfc2_seq_received),
      .i_initfc2_tx_done (dllp_initfc2_sent),

      .o_initfc1_en (initfc1_en),
      .o_initfc2_en (initfc2_en),
      .o_fsm_state  (fsm_state)
  );

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Jan 10, 2026
// -----------------------------------------------------------------------------
