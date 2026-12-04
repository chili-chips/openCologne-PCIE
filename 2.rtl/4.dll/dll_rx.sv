// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dll_rx: the receive side of the DLL. Packets come aligned (rx_framer).
//
//   DLLPs: the CRC is checked (PCIe 2.1, 3.5.2.2), the fields go to the TL
//   (credits) and to the retry buffer (Ack, Nak).
//
//   TLPs (3.5.3.1), in three steps, a word a PCLK:
//     1. the LCRC takes the word in
//     2. at END: what it differs from a good one
//     3. the word goes into the ring; at END, the one decision about the TLP:
//        accept, Ack a duplicate, Nak, or drop it quietly (nullified)
//   The next TLP reaches step 3 a PCLK later at the soonest, so it finds the
//   decision taken: TLPs may follow each other with no gap.
//
//   The ring is one block RAM. A TLP is written behind the good ones, and
//   counts (good_end) only once it is accepted; a bad one is overwritten by the
//   next. So what lies before good_end goes to the TL, word by word, with no
//   more bookkeeping: the last word of each TLP is marked in the RAM.
//==========================================================================

module dll_rx
  import pipe_pkg::*;
  import dll_pkg::*;
  import top_pkg::*;
(
    input  logic      clk,
    input  logic      reset,

    input  pipe_sym_t rx,              // from the MAC
    input  logic      rx_err,
    input  logic      link_active,     // TLPs are taken (DL_Init: FC_INIT2 too, 3.3.1)
    input  logic      link_inactive,   // the sequence numbers start over

    output tlp_beat_t rx_tlp,          // to the TL
    output fc_dllp_t  rx_dllp,         // a good DLLP: to the TL, and for Ack and Nak
    output logic      tlp_seen,        // a TLP starts: FC_INIT2 may end (3.3.1)

    output logic      ack_due,         // a pulse: Ack or Nak last_seq
    output logic      nak_due,
    output seq_num_t  last_seq,        // the last TLP accepted: NEXT_RCV_SEQ - 1

    // pulses, for the error log and the link counters
    output logic      receiver_error,  // an 8b/10b error in a TLP or DLLP
    output logic      bad_tlp,
    output logic      bad_dllp,
    output logic      dup_tlp
);

  rx_word_t w1;  // the word in step 1

  rx_framer u_framer (
      .clk    (clk),
      .reset  (reset),
      .rx     (rx),
      .rx_err (rx_err),
      .word   (w1)
  );

  // ---- DLLPs -------------------------------------------------------------------
  dllp_wire_t dllp;
  logic  dllp_good;
  assign dllp      = w1.bytes[63:0];
  assign dllp_good = (dllp_crc({dllp.body, dllp.dtype}) == dllp.crc) & ~w1.err;

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      rx_dllp  <= '0;
      bad_dllp <= 1'b0;
      tlp_seen <= 1'b0;
    end
    else begin
      tlp_seen      <= w1.stp;
      rx_dllp.valid <= w1.sdp & dllp_good;
      bad_dllp      <= w1.sdp & ~dllp_good & ~w1.err;  // a Receiver Error is logged as one
      if (w1.sdp) begin  // an Ack or Nak has its number in DataFC's place
        rx_dllp.packet_type <= dllp.dtype.packet_type;
        rx_dllp.update_type <= dllp.dtype.update_type.fc;
        rx_dllp.cred.hdr    <= {dllp.body.fc.hdrfc_hi, dllp.body.fc.hdrfc_lo};
        rx_dllp.cred.data   <= {dllp.body.fc.datafc_hi, dllp.body.fc.datafc_lo};
      end
    end
  end

  // ---- TLPs, step 1: which words are a TLP's, and their part of the LCRC -------
  localparam int CNT_W = 6;  // words of a TLP: 2^CNT_W are too many

  logic             open;  // a TLP is under way
  logic             tlp1;  // the word is a TLP's
  logic             end1;  // ... its last
  logic             cut1;  // a TLP was under way, and ends without END
  logic [CNT_W-1:0] cnt;

  assign tlp1 = link_active & (w1.stp | (open & ~w1.sdp & ~(&cnt)));
  assign end1 = tlp1 & (w1.end_7 | w1.end_11);
  assign cut1 = open & link_active & (w1.stp | w1.sdp | (&cnt));

  // The LCRC is taken over whole words, always, so it needs one XOR tree: the
  // bytes it does not cover, STP and END, count as 0. Then a good TLP leaves a
  // constant behind (lcrc_expect in dll_pkg), for each of END's two places
  lcrc_t      crc2;  // with the word in step 2
  pipe_data_t crc_bytes;
  always_comb begin
    crc_bytes = w1.bytes[63:0];
    if (w1.stp) begin
      crc_bytes[7:0] = 8'h00;
    end
    if (w1.end_7) begin
      crc_bytes[63:56] = 8'h00;
    end
  end

  // ---- Step 2: at END, the LCRC ----------------------------------------------------
  logic tlp2, stp2, end2, end2_7, edb2, err2, cut2;
  pipe_data_t data2;  // the word's share of the TLP: bytes 3 to 10
  seq_num_t   seq2;
  lcrc_t      expect2;
  logic       err_before;  // a Receiver Error in an earlier word of the TLP

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      open    <= 1'b0;
      cnt     <= '0;
      tlp2    <= 1'b0;
      stp2    <= 1'b0;
      end2    <= 1'b0;
      end2_7  <= 1'b0;
      edb2    <= 1'b0;
      err2    <= 1'b0;
      cut2    <= 1'b0;
      crc2    <= '0;
      expect2 <= '0;
    end
    else begin
      open    <= tlp1 & ~end1;
      cnt     <= w1.stp ? '0 : cnt + 1'b1;
      tlp2    <= tlp1;
      stp2    <= w1.stp;
      end2    <= end1;
      end2_7  <= w1.end_7;
      edb2    <= w1.edb;
      err2    <= w1.err;
      cut2    <= cut1;
      crc2    <= lcrc_next(w1.stp ? LCRC_STP : crc2, crc_bytes, 1'b0);
      expect2 <= lcrc_expect(w1.end_7, w1.edb, w1.bytes[87:64]);
    end
  end

  always_ff @(posedge clk) begin
    data2 <= w1.bytes[87:24];
    seq2  <= {w1.bytes[11:8], w1.bytes[23:16]};
  end

  // ---- Step 3: the ring, and the decision at END -----------------------------------
  localparam int ADDR_W = RX_BUF_ADDR_WIDTH;
  localparam int ROOM   = 1 << CNT_W;         // words free for a TLP to come in
  typedef logic [ADDR_W-1:0] addr_t;

  logic tlp3, stp3, end3, end3_7, edb3, err3, cut3;
  logic       cut_err3;  // cut3, and the TLP cut had a Receiver Error
  pipe_data_t data3;
  seq_num_t   seq3;
  lcrc_t      diff3;  // 0: the LCRC is the right one, or with EDB the inverted one

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      tlp3       <= 1'b0;
      stp3       <= 1'b0;
      end3       <= 1'b0;
      end3_7     <= 1'b0;
      edb3       <= 1'b0;
      err3       <= 1'b0;
      cut3       <= 1'b0;
      cut_err3   <= 1'b0;
      seq3       <= '0;
      err_before <= 1'b0;
      diff3      <= '0;
    end
    else begin
      tlp3       <= tlp2;
      stp3       <= stp2;
      end3       <= end2;
      end3_7     <= end2_7;
      edb3       <= edb2;
      err3       <= err2 | (err_before & ~stp2);
      err_before <= err2 | (err_before & ~stp2);
      cut3       <= cut2;
      // err2 too: the last bytes of the TLP cut may share a word with the next packet
      cut_err3   <= cut2 & (err_before | err2);
      if (stp2) begin
        seq3 <= seq2;
      end
      diff3 <= crc2 ^ expect2;
    end
  end

  always_ff @(posedge clk) begin
    data3 <= data2;
  end

  addr_t    good_end;  // behind the last good TLP
  addr_t    wr_ptr;  // the next word of the TLP coming in
  addr_t    wr_addr;
  addr_t    wr_next;
  addr_t    rd_ptr;
  logic     we;
  logic     last3;  // data3 is the TLP's last word
  logic     room;  // for this TLP, from its first word on
  logic     room_q;
  seq_num_t behind;  // last_seq - the TLP's number: 4095 the next one, 0 to 2047 a duplicate
  logic bad3, good3, is_next, is_dup;
  logic accept;
  logic nak_held;  // NAK_SCHEDULED (3.5.3.1): one Nak until a good TLP

  assign room    = stp3 ? ((rd_ptr - good_end - 1'b1) >= addr_t'(ROOM)) : room_q;
  assign wr_addr = stp3 ? good_end                                      : wr_ptr;
  assign we      = tlp3 & room & ~(end3 & end3_7);  // END in byte 7: no TLP bytes in this word
  assign wr_next = we ? wr_addr + 1'b1 : wr_addr;
  assign last3   = (end3 & ~end3_7) | (end2 & end2_7);

  assign behind  = last_seq - seq3;
  assign is_next = (behind == '1);
  assign is_dup  = ~behind[11];
  assign bad3    = end3 & ((diff3 != '0) | err3);
  assign good3   = end3 & ~bad3 & ~edb3;  // EDB and the inverted LCRC: nullified, no Ack, no Nak
  assign accept  = good3 & is_next & room;

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      good_end       <= '0;
      wr_ptr         <= '0;
      room_q         <= 1'b0;
      last_seq       <= '1;
      nak_held       <= 1'b0;
      ack_due        <= 1'b0;
      nak_due        <= 1'b0;
      dup_tlp        <= 1'b0;
      bad_tlp        <= 1'b0;
      receiver_error <= 1'b0;
    end
    else begin
      wr_ptr         <= wr_next;
      room_q         <= room;
      ack_due        <= 1'b0;
      nak_due        <= 1'b0;
      dup_tlp        <= 1'b0;
      bad_tlp        <= 1'b0;
      receiver_error <= (end3 & err3) | cut_err3 | (w1.sdp & w1.err);
      if (accept) begin
        good_end <= wr_next;
        last_seq <= last_seq + 1'b1;
        nak_held <= 1'b0;
        ack_due  <= 1'b1;
      end
      else if (good3 && is_dup) begin
        ack_due <= 1'b1;
        dup_tlp <= 1'b1;
      end
      else if (bad3 || good3 || cut3) begin  // bad, out of sequence, no room, or END lost
        nak_held <= 1'b1;
        nak_due  <= ~nak_held;
        // a Receiver Error is logged as one, also when its symbol, EDB in the middle
        // of the TLP, made the MAC end the packet there; out of sequence with its Nak only
        bad_tlp  <= (cut3 & ~cut_err3) | (bad3 & ~err3) | (good3 & ~is_next & ~nak_held);
      end
      if (link_inactive) begin
        last_seq <= '1;
        nak_held <= 1'b0;
      end
    end
  end

  // ---- The ring, and out of it to the TL ------------------------------------------
  typedef struct packed {
    logic       last;  // [64]
    pipe_data_t data;  // [63:0]
  } ring_t;

  ring_t ring     [1 << ADDR_W];
  ring_t rd_word;
  logic  rd_valid;
  logic  rd_first;
  logic  rd_go;

  assign rd_go = (rd_ptr != good_end);

  // GateMate block RAM has no read-first mode: a read that meets a write of the
  // same word reads X here, as it does in the RAM. They never meet in what is
  // used: the reader stays before good_end, the writer behind it
  always_ff @(posedge clk) begin
    if (we) begin
      ring[wr_addr] <= {last3, data3};
    end
    rd_word <= (we & (wr_addr == rd_ptr)) ? 'x : ring[rd_ptr];
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      rd_ptr   <= '0;
      rd_valid <= 1'b0;
      rd_first <= 1'b1;
    end
    else begin
      rd_valid <= rd_go;
      if (rd_go) begin
        rd_ptr <= rd_ptr + 1'b1;
      end
      if (rd_valid) begin
        rd_first <= rd_word.last;
      end
    end
  end

  always_comb begin
    rx_tlp.valid = rd_valid;
    rx_tlp.first = rd_first;
    rx_tlp.last  = rd_word.last;
    rx_tlp.half  = 1'b0;
    rx_tlp.data  = rd_word.data;
  end

`ifndef SYNTHESIS
  logic  no_room;  // ep_sva's RXBUSY reads it
  assign no_room = tlp3 & stp3 & ~room;

  always @(posedge clk) begin : a_ring
    if (no_room) begin
      $error("dll_rx: no room for TLP %0d", seq3);
    end
    if (we && (wr_addr == rd_ptr) && rd_go) begin
      $error("dll_rx: a write meets the read of word %0d", rd_ptr);
    end
  end
`endif

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
