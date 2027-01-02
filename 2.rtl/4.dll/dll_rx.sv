// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dll_rx: the receive side of the DLL. Packets come aligned (rx_framer).
//
//   DLLPs: CRC and END checked (PCIe 2.1, 3.5.2.2, 4.2.2); the fields go
//   to the TL (credits) and the retry buffer (Ack, Nak).
//
//   TLPs (3.5.3.1): three steps, a word a PCLK (see below). At END comes the
//   one decision: accept, Ack a duplicate, Nak, or drop it quietly
//   (nullified). The next TLP reaches step 3 a PCLK later at the soonest,
//   with the decision taken, so TLPs may follow with no gap. The TL gets
//   every word as it comes and keeps only good TLPs: no buffer here.
//==========================================================================

module dll_rx
  import pipe_pkg::*;
  import dll_pkg::*;
(
    input  logic      clk,
    input  logic      reset,

    input  pipe_sym_t rx,              // from the MAC
    input  logic      rx_err,
    input  logic      link_active,     // TLPs are taken (FC_INIT2 too, 3.3.1)
    input  logic      link_inactive,   // the sequence numbers start over
    input  logic      pkt_en,          // the MAC passes packets (mac_pkg pkt_state)

    axis_if.master    m_axis_tlp,      // to the TL: tuser ok (dll_top)
    output fc_dllp_t  rx_dllp,         // a good DLLP: to the TL, and for Ack and Nak
    output logic      tlp_seen,        // a TLP starts: FC_INIT2 may end (3.3.1)

    output logic      ack_due,         // a pulse: Ack or Nak last_seq
    output logic      nak_due,
    output seq_num_t  last_seq,        // the last TLP accepted: NEXT_RCV_SEQ - 1

    // pulses, for the error log and the link counters (dll_pkg)
    output logic      receiver_error,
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
  logic  dllp_ours;
  logic  dllp_pm;  // a PM DLLP: its low bits are its kind
  assign dllp = w1.bytes[63:0];
  // The Type byte is one we support (Table 3-1): VC0's InitFC and UpdateFC,
  // Ack and Nak with their low bits 0, a PM DLLP (0010_0xxx), the vendor's.
  // Required: any other, reserved or of another VC, is "discarded without
  // further action". It is not an error (3.5.2.2).
  assign dllp_pm   = (dllp.dtype.packet_type       == DLLP_OTHER)
                   & (dllp.dtype.update_type.other == DLLP_PM);
  assign dllp_ours = ~dllp.dtype.rsvd0 & ((dllp.dtype.vc == 3'd0) | dllp_pm);
  // Its END, not EDB, in byte 7 (framing, 4.2.2): a DLLP without it is dropped
  assign dllp_good = (dllp_crc({dllp.body, dllp.dtype}) == dllp.crc) & ~w1.err & w1.end_7 & ~w1.edb;

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      rx_dllp  <= '0;
      bad_dllp <= 1'b0;
      tlp_seen <= 1'b0;
    end
    else begin
      tlp_seen      <= w1.stp;
      rx_dllp.valid <= w1.sdp & dllp_good & dllp_ours;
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
  // A TLP of any length is taken: the DLL checks only LCRC and sequence
  // number, and Acks a good one (required). One too long for its header or
  // Max_Payload_Size is Malformed, for the TL to drop (2.2.2, 2.3; tlp_rx).
  // A TLP without END ends at the next STP or SDP, as a Bad TLP. So does
  // one under way when the MAC stops passing packets (Recovery.RcvrCfg):
  // what comes then are TS, not its bytes.
  logic open;  // a TLP is under way
  logic tlp1;  // the word is a TLP's
  logic end1;  // ... its last
  logic cut1;  // a TLP was under way, and ends without END

  assign tlp1 = link_active & pkt_en & (w1.stp | (open & ~w1.sdp));
  assign end1 = tlp1 & (w1.end_7 | w1.end_11);
  assign cut1 = open & link_active & (w1.stp | w1.sdp | ~pkt_en);

  // The LCRC always takes whole words, so it needs one XOR tree. STP and END
  // count as 0 (lcrc_expect in dll_pkg).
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

  // ---- Step 3: the word to the TL, and the decision at END -------------------------
  logic tlp3, end3, end3_7, edb3, err3, cut3;
  logic       cut_err3;  // cut3, and the TLP cut had a Receiver Error
  pipe_data_t data3;
  seq_num_t   seq3;
  lcrc_t      diff3;  // 0: the LCRC is the right one, or with EDB the inverted one

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      tlp3       <= 1'b0;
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

  seq_num_t behind;  // last_seq - the TLP's number: 4095 the next one, 0 to 2047 a duplicate
  logic bad3, good3, is_next, is_dup;
  logic accept;
  logic nak_held;  // NAK_SCHEDULED (3.5.3.1): one Nak until a good TLP

  assign behind = last_seq - seq3;
  assign is_next = (behind == '1);
  assign is_dup = ~behind[11];
  assign bad3 = end3 & ((diff3 != '0) | err3);
  assign good3 = end3 & ~bad3 & ~edb3;  // EDB and the inverted LCRC: nullified, no Ack, no Nak
  assign accept = good3 & is_next;

  // END in byte 7: no TLP bytes in this word, the last ones came a clock before.
  // A TLP cut short (no END) ends at the word before the STP, the SDP or the
  // end of packets (cut2). It gets its tlast too, so the TL starts the next
  // one afresh. It never gets ok.
  assign m_axis_tlp.tvalid = tlp3 & ~(end3 & end3_7);
  assign m_axis_tlp.tlast = (end3 & ~end3_7) | (end2 & end2_7) | cut2;
  // END in byte 11 (3 of the next word): a TLP of an odd number of DWs. Its
  // last word holds one DW and the LCRC.
  assign m_axis_tlp.tkeep = half_to_keep(end3 & ~end3_7);
  assign m_axis_tlp.tuser = accept;
  assign m_axis_tlp.tdata = data3;

  // The TL takes every word: no back-pressure (dll_top)
  logic  unused_ready;
  assign unused_ready = m_axis_tlp.tready;

`ifndef SYNTHESIS
  // The TL takes a TLP's first word as the one after tlast. Check that it is
  // the STP word, and that STP comes only there. A TLP cut by a link down
  // has no tlast: the TL resets then (dl_up), and so does in_tlp here.
  logic stp3, in_tlp;
  always @(posedge clk or posedge reset) begin : a_sop
    if (reset) begin
      stp3   <= 1'b0;
      in_tlp <= 1'b0;
    end
    else begin
      stp3 <= stp2;
      if (link_inactive) begin
        in_tlp <= 1'b0;
      end
      else if (m_axis_tlp.tvalid) begin
        in_tlp <= ~m_axis_tlp.tlast;
        assert (stp3 == ~in_tlp)
        else begin
          $error("dll_rx: %s", stp3 ? "STP before the TLP's tlast" : "a first word without STP");
        end
      end
    end
  end
`endif

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      last_seq       <= '1;
      nak_held       <= 1'b0;
      ack_due        <= 1'b0;
      nak_due        <= 1'b0;
      dup_tlp        <= 1'b0;
      bad_tlp        <= 1'b0;
      receiver_error <= 1'b0;
    end
    else begin
      ack_due        <= 1'b0;
      nak_due        <= 1'b0;
      dup_tlp        <= 1'b0;
      bad_tlp        <= 1'b0;
      receiver_error <= (end3 & err3) | cut_err3 | (w1.sdp & w1.err);
      if (accept) begin
        last_seq <= last_seq + 1'b1;
        nak_held <= 1'b0;
        ack_due  <= 1'b1;
      end
      else if (good3 && is_dup) begin
        ack_due <= 1'b1;
        dup_tlp <= 1'b1;
      end
      else if (bad3 || good3 || cut3) begin  // bad, out of sequence, or END lost
        nak_held <= 1'b1;
        nak_due  <= ~nak_held;
        // A Receiver Error is logged as one, also when END is lost behind it.
        // Out of sequence is logged with its Nak only.
        bad_tlp  <= (cut3 & ~cut_err3) | (bad3 & ~err3) | (good3 & ~is_next & ~nak_held);
      end
      if (link_inactive) begin
        last_seq <= '1;
        nak_held <= 1'b0;
      end
    end
  end

endmodule : dll_rx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
