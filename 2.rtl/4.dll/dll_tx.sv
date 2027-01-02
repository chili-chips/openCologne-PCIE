// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dll_tx: what goes out next, with no gap behind the packet before.
//   Priority (PCIe 2.1, 3.5.2.1): Nak, Ack, InitFC or UpdateFC, TLP. A DLLP
//   is one word; a TLP comes from the retry buffer, a word a PCLK.
//
//   Nothing starts outside L0: in Recovery the MAC sends Ordered Sets and
//   would drop a packet (4.2.6.4). A packet cut as the LTSSM left L0 is made
//   good: a TLP is replayed; an Ack and the UpdateFCs go out at once when L0
//   is back (3.5.3.1, 2.6.1.2). When the MAC needs a word for a SKP Ordered
//   Set (4.2.7.1), nothing starts for one clock: that word goes free.
//
//   InitFC (3.3.1): P, NP, Cpl, over and over, while dl_state is FC_INIT1
//   or FC_INIT2.
//==========================================================================

module dll_tx
  import pipe_pkg::*;
  import dll_pkg::*;
(
    input  logic              clk,
    input  logic              reset,
    input  dl_state_e         dl_state,
    input  logic              l0,           // the LTSSM in L0, a PCLK late
    input  logic              skp_due,      // the MAC needs a word with no packet in it

    // from dll_rx
    input  logic              ack_due,
    input  logic              nak_due,
    input  seq_num_t          last_seq,

    // from the TL (dll_if)
    input  fc_cred_t    [1:0] credits,
    input  logic        [1:0] credits_new,

    // the retry buffer (see its ports)
    input  logic              tlp_avail,
    output logic              tlp_sending,
    input  logic              tlp_last,
    input  logic              tlp_next,
    input  pipe_sym_t         tlp_sym,
    input  pipe_flags_t       tlp_bad,

    output pipe_sym_t         tx,           // to the MAC
    output pipe_flags_t       tx_bad,       // ... its symbols to send as invalid codes
    output logic              tx_free,      // ... holds no packet
    output logic              fc_set,       // a pulse: the last InitFC of a set of three
    output logic              nak_sent      // a pulse, for the link counters
);

  // PCLK period in ns at 2.5 GT/s; an UpdateFC every 937 PCLKs, 29.98 us: the
  // 30 us of 2.6.1.2 (-0%/+50%) rounded down, as an UpdateFC may come sooner
  localparam int CYCLE_TIME = 4 * DATA_BYTES;
  localparam int FC_PERIOD  = 30000 / CYCLE_TIME;
  localparam int FC_CNT_W   = $clog2(FC_PERIOD);

  // ---- What waits ------------------------------------------------------------
  logic ack_wait, nak_wait;
  logic want_ack, want_nak;
  logic [         1:0] fc_wait;  // an UpdateFC for P, NP. Cpl is infinite: none
  logic [FC_CNT_W-1:0] fc_cnt;
  logic                fc_all;  // an UpdateFC for both, now
  logic                l0_q;
  logic                l0_back;
  logic inactive, init, active;

  assign inactive = (dl_state == DL_INACTIVE);
  assign init     = (dl_state == DL_INITFC1) | (dl_state == DL_INITFC2);
  assign active   = (dl_state == DL_ACTIVE);
  assign l0_back  = active & l0 & ~l0_q;
  assign want_ack = ack_wait | ack_due | l0_back;
  assign want_nak = nak_wait | nak_due;
  assign fc_all   = (active & (fc_cnt == '0)) | l0_back;

  // ---- What goes next ----------------------------------------------------------
  logic      at_end;  // no packet goes on past this clock
  logic      skp_gap;  // a free word for the SKP is made: packets may start again
  logic      go;  // a packet may start
  logic      dllp_wants;
  logic      dllp_go;
  logic      fc_go;  // ... an InitFC or UpdateFC
  logic      tlp_go;
  fc_class_e init_class;  // the next InitFC
  fc_class_e fc_class;

  // SKP: one word. While skp_due, nothing starts for one clock at a packet's
  // end. The word behind that packet goes out free, and the MAC takes it.
  assign at_end     = l0 & (~tlp_sending | tlp_last);
  assign go         = at_end & (~skp_due | skp_gap);
  assign dllp_wants = want_nak | want_ack | init | (|fc_wait);
  assign dllp_go    = go & dllp_wants & ~inactive;
  assign fc_go      = dllp_go & ~want_nak & ~want_ack;
  assign tlp_go     = go & ~dllp_wants & ~inactive & (tlp_sending ? tlp_next : tlp_avail);
  assign fc_set     = fc_go & init & (init_class == FC_CPL);

  always_comb begin  // if / else, not ?: on enums (Icarus 14, #18)
    if (init) begin
      fc_class = init_class;
    end
    else if (fc_wait[0]) begin
      fc_class = FC_P;
    end
    else begin
      fc_class = FC_NP;
    end
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      ack_wait   <= 1'b0;
      nak_wait   <= 1'b0;
      fc_wait    <= '0;
      fc_cnt     <= '0;
      l0_q       <= 1'b0;
      init_class <= FC_P;
      skp_gap    <= 1'b0;
    end
    else if (inactive) begin  // the link went down: nothing left to send
      ack_wait   <= 1'b0;
      nak_wait   <= 1'b0;
      fc_wait    <= '0;
      fc_cnt     <= '0;
      l0_q       <= l0;
      init_class <= FC_P;
      skp_gap    <= skp_due & (skp_gap | at_end);
    end
    else begin
      l0_q     <= l0;
      skp_gap  <= skp_due & (skp_gap | at_end);
      // a Nak acknowledges too, so it stands for an Ack that waits (3.5.2.1)
      nak_wait <= want_nak & ~dllp_go;
      ack_wait <= want_ack & ~dllp_go;
      fc_cnt   <= (active & (fc_cnt != '0)) ? fc_cnt - 1'b1 : FC_CNT_W'(FC_PERIOD - 1);
      for (int c = 0; c < 2; c++) begin
        if (credits_new[c] || fc_all) begin
          fc_wait[c] <= 1'b1;
        end
        else if (fc_go && !init && (fc_class == fc_class_e'(c))) begin
          fc_wait[c] <= 1'b0;
        end
      end
      if (fc_go && init) begin
        unique case (init_class)
          FC_P:    init_class <= FC_NP;
          FC_NP:   init_class <= FC_CPL;
          default: init_class <= FC_P;
        endcase
      end
    end
  end

  // ---- The DLLP: its fields first, the CRC a PCLK later ---------------------------
  dllp_type_byte_t dtype;
  fc_cred_t        cred;  // an Ack or Nak has its number in DataFC's place
  logic            dllp_q;
  dllp_type_byte_t dtype_q;
  fc_cred_t        cred_q;
  dllp_body_t      body;

  always_comb begin
    dtype = '0;
    cred  = (fc_class == FC_CPL) ? {INIT_CPLH, INIT_CPLD} : credits[fc_class[0]];
    if (want_nak || want_ack) begin
      dtype.packet_type       = DLLP_OTHER;
      dtype.update_type.other = DLLP_ACK;
      if (want_nak) begin
        dtype.update_type.other = DLLP_NAK;
      end
      cred = {8'd0, last_seq};
    end
    else begin
      dtype.update_type.fc = fc_class;
      unique case (dl_state)
        DL_INITFC1: dtype.packet_type = DLLP_INITFC1;
        DL_INITFC2: dtype.packet_type = DLLP_INITFC2;
        default:    dtype.packet_type = DLLP_UPDATEFC;
      endcase
    end
  end

  always_comb begin
    body              = '0;
    body.fc.hdrfc_hi  = cred_q.hdr[7:2];
    body.fc.hdrfc_lo  = cred_q.hdr[1:0];
    body.fc.datafc_hi = cred_q.data[11:8];
    body.fc.datafc_lo = cred_q.data[7:0];
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      dllp_q      <= 1'b0;
      dtype_q     <= '0;
      cred_q      <= '0;
      tlp_sending <= 1'b0;
      nak_sent    <= 1'b0;
      tx          <= '0;
      tx_bad      <= '0;
      tx_free     <= 1'b1;
    end
    else begin
      dllp_q      <= dllp_go;
      dtype_q     <= dtype;
      cred_q      <= cred;
      tlp_sending <= tlp_go | (tlp_sending & ~tlp_last & ~inactive);
      nak_sent    <= dllp_go & want_nak;

      tx          <= '0;
      tx_bad      <= '0;
      tx_free     <= ~dllp_q & ~tlp_sending;
      if (dllp_q) begin
        tx.data  <= {K_END, dllp_crc({body, dtype_q}), body, dtype_q, K_SDP};
        tx.kcode <= DLLP_K;
      end
      else if (tlp_sending) begin
        tx     <= tlp_sym;
        tx_bad <= tlp_bad;
      end
    end
  end

endmodule : dll_tx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
