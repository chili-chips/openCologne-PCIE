// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_retry: the DLL's transmit side with several TLPs in flight (#42):
//   dll_top between a TL that sends whenever it may and a link
//   partner that receives as PCIe 2.1 3.5.3.1 says (NEXT_RCV_SEQ,
//   NAK_SCHEDULED, one Ack for several TLPs).
//     0. The partner does not answer the InitFCs for a while: the DLL repeats
//        its sets back to back, with room for the SKP Ordered Sets (#5).
//     1. Clean: 128-byte TLPs back to back, each Acked ACK_RTT clocks after
//        its END. They must leave at line rate, several unacknowledged.
//     2. Random: TLPs of 2 to 35 words, the largest a 4-DW header, 256 bytes and
//        a digest (TD); some arrive corrupted, some not at
//        all; Acks late, merged or lost, Naks lost; the link retrains in
//        the middle of packets, also when the DLL asks for it.
//     3. No Ack or Nak arrives at all for a while: REPLAY_TIMER replays three
//        times, then REPLAY_NUM rolls over and the DLL asks for a retraining.
//        Once more, with one Ack in between: REPLAY_NUM starts over. Its
//        length: Table 3-4, -0%/+100%.
//     4. As 2, and the link drops now and then: both sides start over.
//   Between the Acks come old ones, which change nothing, and some for a TLP never
//   sent: a Data Link Protocol Error, and ignored (3.5.2.1). REPLAY_TIMER stands
//   still while the link retrains.
//   Each TLP must reach the partner's TL once, whole and in order; no TLP is
//   sent again once its Ack has been in the DLL for a while; a Nak brings the
//   replay at once; REPLAY_TIMER replays when nothing else does. Back in L0,
//   an UpdateFC of each class with finite credits comes at once (#32). bash run-retry.sh [--seed N] [--tlps N]
//==========================================================================

// No `timescale: 1ns/10ps from the simulator command line (run-retry.sh)

module tb_retry;
  import pipe_pkg::*;
  import dll_pkg::*;
  import mac_pkg::*;
  import rnd_pkg::*;
  import top_pkg::*;  // PCIE_MPS_BYTES

  localparam int ACK_RTT = 45;  // clean: clocks from a TLP's END to its Ack in the DLL
  // Max_Payload_Size on odd seeds: ours; else 128
  localparam dll_mps_e MPS_TOP = (PCIE_MPS_BYTES == 512) ? DLL_MPS_512 : DLL_MPS_256;

  int seed = 1;
  int n_tlps = 4000;

  logic clk = 1'b0;
  // the reset rises at 1 ns, not high from time 0: with registers at random
  // start values (INIT_SEED) an asynchronous reset needs an edge, as the
  // FPGA's power-up gives it; otherwise the first clock runs unreset
  logic reset = 1'b0;
  initial #1ns reset = 1'b1;
  always #5 clk = ~clk;

  logic linkup = 1'b0;
  logic l0 = 1'b0;
  logic skp_due = 1'b0;
  pipe_sym_t rx_sym = '0;
  // the TL's beat, set by the code below
  typedef struct packed {
    logic       valid;
    logic       last;
    logic       half;  // the last beat holds one DW
    pipe_data_t data;
  } beat_t;
  beat_t tx_tlp = '0;
  logic tx_ready;
  pipe_sym_t tx_sym;
  dl_state_e dl_state;
  logic retrain;
  dl_err_t dl_err;

  mac_if mac ();
  dll_if tl ();
  axis_if #(.USER_W(1)) tl_tx ();  // TLPs to the DLL
  axis_if #(.USER_W(1)) tl_rx ();  // ... and from it: not read here

  assign mac.rx          = rx_sym;
  assign mac.rx_err      = 1'b0;
  assign mac.link_up     = linkup;
  assign mac.ltssm_state = l0 ? L0 : RECOVERY_RCVRLOCK;
  assign mac.skp_due     = skp_due;
  assign tx_sym          = mac.tx;
  assign retrain         = mac.retrain;
  assign tl_tx.tvalid    = tx_tlp.valid;
  assign tl_tx.tlast     = tx_tlp.last;
  assign tl_tx.tkeep     = half_to_keep(tx_tlp.half);
  assign tl_tx.tdata     = tx_tlp.data;
  assign tl_tx.tuser     = '0;
  assign tl_rx.tready    = 1'b1;
  assign tl.credits      = {INIT_NPH, INIT_NPD, INIT_PH, INIT_PD};
  assign tl.credits_new  = '0;
  assign tl.mps          = seed[0] ? MPS_TOP : DLL_MPS_128;
  assign tl.ext_synch    = 1'b0;
  assign tx_ready        = tl_tx.tready;
  assign dl_state        = tl.dl_state;
  assign dl_err          = tl.dl_err;

  dll_top dut (
      .phy_clk    (clk),
      .phy_reset  (reset),
      .mac        (mac),
      .tl         (tl),
      .s_axis_tlp (tl_tx),
      .m_axis_tlp (tl_rx)
  );

  // the TLPs sent and not Acked
  seq_num_t unacked;
  assign unacked = dut.u_retry.next_seq - dut.u_retry.ackd_seq - 1'b1;

  int errors = 0;

  function automatic void fail(input string what);
    errors++;
    if (errors < 12) $display("[%0t] ERROR: %s", $time, what);
  endfunction

  // ---- CRCs, serial, bit 0 of byte 0 first ------------------------------------

  typedef logic [7:0] bytes_t[$];

  function automatic logic [31:0] lcrc_of(input bytes_t b);
    logic [31:0] c = '1;
    logic [31:0] r;
    foreach (b[i]) begin
      for (int k = 0; k < 8; k++) c = {c[30:0], 1'b0} ^ ((c[31] ^ b[i][k]) ? 32'h04C1_1DB7 : 32'h0);
    end
    c = ~c;
    for (int i = 0; i < 4; i++) begin
      for (int k = 0; k < 8; k++) r[8*i+k] = c[31-8*i-k];  // byte i on the wire in [8i+7:8i]
    end
    return r;
  endfunction

  function automatic logic [63:0] dllp_word(input logic [7:0] t, input logic [23:0] d);
    logic [7:0]  b[4];
    logic [15:0] c = '1;
    logic [15:0] r;
    b[0] = t;
    b[1] = d[23:16];
    b[2] = d[15:8];
    b[3] = d[7:0];
    foreach (b[i]) begin
      for (int k = 0; k < 8; k++) c = {c[14:0], 1'b0} ^ ((c[15] ^ b[i][k]) ? 16'h100B : 16'h0);
    end
    c = ~c;
    for (int i = 0; i < 2; i++) begin
      for (int k = 0; k < 8; k++) r[8*i+k] = c[15-8*i-k];
    end
    return {8'hFD, r, b[3], b[2], b[1], b[0], 8'h5C};
  endfunction

  // ---- What the test does -------------------------------------------------------

  typedef enum int { CLEAN, RANDOM, DROPS } phase_e;
  phase_e phase = CLEAN;
  int p_bad = 0;  // in 1000: a TLP arrives corrupted
  int p_lost = 0;  // ... not at all
  int p_dllp_lost = 0;  // ... an Ack or Nak
  bit stop = 0;  // the TL sends no more

  // ---- The TL: as tlp_tx, a TLP starts while tx_ready is high -----------------------

  typedef logic [31:0] dws_t[$];
  dws_t exp[$];  // TLPs sent and not delivered yet
  int   n_sent = 0;
  int   n_flushed = 0;

  initial begin
    @(negedge reset);
    forever begin
      @(posedge clk);
      if (!stop && tx_ready && (phase == CLEAN || urnd() % 4 != 0)) begin
        automatic dws_t d;
        automatic int   n;
        n = (phase == CLEAN) ? 35 : (urnd() % 3 == 0) ? 3 + urnd() % 2 : 4 + urnd() % 66;
        for (int i = 0; i < n; i++) d.push_back(urnd());
        d[0] = {16'hA55A, 16'(n_sent)};
        exp.push_back(d);
        n_sent++;
        for (int i = 0; i < n && dl_state == DL_ACTIVE; i += 2) begin
          tx_tlp.valid <= 1'b1;
          tx_tlp.last  <= (i + 2 >= n);
          tx_tlp.half  <= (i + 1 >= n);
          tx_tlp.data  <= {(i + 1 < n) ? d[i+1] : 32'h0, d[i]};
          @(posedge clk);
          if (phase != CLEAN && i + 2 < n && urnd() % 40 == 0) begin
            tx_tlp.valid <= 1'b0;
            @(posedge clk);
          end
        end
        tx_tlp <= '0;
        while (tx_ready) @(posedge clk);  // WAIT_LOW
        @(posedge clk);  // IDLE: the next one starts a clock after tx_ready
      end
    end
  end

  // ---- The link partner -----------------------------------------------------------

  seq_num_t next_rcv = '0;
  bit       nak_scheduled = 0;
  bytes_t   rxb;  // the TLP coming in: the bytes after STP
  bit       in_tlp = 0;
  int       ack_at = -1;  // the clock the pending Ack goes out
  longint   now = 0;

  typedef struct {
    longint     at;
    bit         nak;
    seq_num_t   seq;
  } dllp_t;
  dllp_t    q[$];  // Acks and Naks on their way to the DLL
  seq_num_t acked_dut = '1;  // the last sequence number the DLL was told
  longint   acked_when = 0;
  longint   t_first = -1, t_last = -1;
  int       n_clean = 0;
  int       n_rx = 0, n_dup = 0, n_nak = 0, n_bad = 0, n_lost = 0, n_retrain = 0, n_drop = 0, n_timeout = 0, n_roll = 0;
  longint   t_to = -1;  // the last REPLAY_TIMER expiry in L0, no Ack since
  int       n_to_len = 0;  // REPLAY_TIMER lengths measured

  // REPLAY_TIMER's limit in Symbols (Table 3-4, x1, 2.5 GT/s; -0%/+100%). A
  // clock is 8 Symbols; 3 clocks more between two: the replay restarts it
  function automatic int to_sym();
    return (tl.mps == DLL_MPS_512) ? 1677 : (tl.mps == DLL_MPS_256) ? 1248 : 711;
  endfunction
  int       max_flight = 0;
  int       n_stale = 0;
  longint   nak_when = -1;  // a Nak reached the DLL: the TLP after it must come again
  seq_num_t nak_next;
  logic     l0_was = 1'b0;
  logic     want_ack = 1'b0;  // back in L0, no DLLP yet
  logic     fc_want_p = 1'b0;  // back in L0: these UpdateFCs are due
  logic     fc_want_np = 1'b0;
  int       fc_wait = 0;
  int       n_fc = 0;  // ... and came
  logic     fc_mute = 1'b0;  // the partner sends no InitFC
  int       i_class = 0, i_sets2 = 0;  // the next InitFC; sets of InitFC2 sent
  logic     i_two = 1'b0;  // the set is of InitFC2
  int       n_init[3] = '{0, 0, 0};  // InitFC1-P, -NP, -Cpl meanwhile
  int       skp_wait = 0;  // clocks an SKP Ordered Set waits
  int       n_asked = 0;  // clocks the DLL asks for a retraining
  int       p_odd = 0;  // in 1000: an old Ack or Nak, or one for a TLP never sent
  int       n_old = 0, n_future = 0, n_proto = 0;
  int       not_l0 = 0;  // clocks outside L0
  int       since_roll = -1;  // clocks in L0 since the retraining a rollover asked for
  bit       rolled = 0;

  function automatic bit hit(input int p);
    return int'(urnd() % 1000) < p;
  endfunction

  function automatic void answer(input bit nak, input seq_num_t s, input int delay);
    dllp_t d;
    d.at  = now + delay;
    d.nak = nak;
    d.seq = s;
    if (q.size() != 0 && q[$].at >= d.at) d.at = q[$].at + 1;  // in order on the wire
    q.push_back(d);
  endfunction

  function automatic logic [7:0] tx_sym_at(input int i);  // an STP is in byte 0
    return tx_sym.data[8*i+:8];
  endfunction

  function automatic int rtt();
    return (phase == CLEAN) ? ACK_RTT : 10 + urnd() % 60;
  endfunction

  task automatic take_tlp();
    automatic seq_num_t s = {rxb[0][3:0], rxb[1]};
    automatic bytes_t   body;
    automatic logic [31:0] c;
    automatic seq_num_t behind = next_rcv - s;
    automatic int n = rxb.size();
    for (int i = 0; i < n - 4; i++) body.push_back(rxb[i]);
    c = lcrc_of(body);
    if (c !== {rxb[n-1], rxb[n-2], rxb[n-3], rxb[n-4]}) fail($sformatf("TLP %0d: LCRC %h, sent %h", s, c, {rxb[n-1], rxb[n-2], rxb[n-3], rxb[n-4]}));
    // sent again though its Ack has been in the DLL for a while
    if (seq_num_t'(acked_dut - s) < 2048 && now - acked_when > 60) begin
      n_stale++;
      fail($sformatf("TLP %0d sent again, %0d was Acked %0d clocks ago", s, acked_dut, now - acked_when));
    end
    if (hit(p_lost)) n_lost++;
    else if (hit(p_bad)) begin  // a bad LCRC: discarded, Naked once
      n_bad++;
      if (!nak_scheduled) begin
        nak_scheduled = 1;
        n_nak++;
        answer(1, next_rcv - 1'b1, rtt());
      end
    end
    else if (s == next_rcv) begin
      automatic dws_t e;
      automatic int   nd = (n - 6) / 4;
      nak_scheduled = 0;
      next_rcv      = next_rcv + 1'b1;
      n_rx++;
      if (exp.size() == 0) fail("a TLP nobody sent");
      else begin
        e = exp.pop_front();
        if (e.size() != nd) fail($sformatf("TLP %0d: %0d DWs, sent %0d", s, nd, e.size()));
        else foreach (e[i]) if (e[i] !== {rxb[2+4*i+3], rxb[2+4*i+2], rxb[2+4*i+1], rxb[2+4*i]}) begin
          fail($sformatf("TLP %0d: DW %0d differs", s, i));
          break;
        end
      end
      if (phase == CLEAN) begin
        answer(0, s, ACK_RTT);
        if (n_clean == 40) t_first = now;
        if (n_clean == 240) t_last = now;
        n_clean++;
      end
      else if (ack_at < 0) ack_at = 1 + urnd() % 40;  // one Ack for what comes in until then
    end
    else if (behind != 0 && behind <= 2048) begin  // a duplicate: Acked again
      n_dup++;
      if (ack_at < 0) ack_at = 1 + urnd() % 10;
    end
    else if (!nak_scheduled) begin  // one before it is missing
      nak_scheduled = 1;
      n_nak++;
      answer(1, next_rcv - 1'b1, rtt());
    end
  endtask

  always @(posedge clk) begin
    now++;
    rx_sym <= '0;
    if (dl_state == DL_ACTIVE) begin
      automatic int f = int'(unacked);
      if (f > max_flight) max_flight = f;
      n_timeout += int'(dl_err.replay_timeout);
      if (dut.u_retry.released || !l0) t_to = -1;
      if (dl_err.replay_timeout) begin
        if (t_to >= 0) begin
          n_to_len++;
          if (now - t_to < (to_sym() + 7) / 8 || now - t_to > 2 * to_sym() / 8 + 3)
            fail($sformatf("REPLAY_TIMER of %0d clocks, Table 3-4: %0d Symbols", now - t_to, to_sym()));
        end
        t_to = now;
      end
      n_roll    += int'(dl_err.replay_rollover);
      n_asked   += int'(retrain);
      n_proto += int'(dl_err.protocol);
      if (dl_err.bad_dllp) fail($sformatf("dl_err %b", dl_err));
      not_l0 = l0 ? 0 : not_l0 + 1;
      if (dl_err.replay_timeout && not_l0 > 4) fail("REPLAY_TIMER expires while the link retrains");
      // after the retraining the replay itself, not REPLAY_TIMER's next one
      if (dl_err.replay_rollover) rolled = 1;
      if (rolled && not_l0 > 4) begin
        rolled     = 0;
        since_roll = 0;
      end
      else if (since_roll >= 0 && l0) begin
        since_roll++;
        if ((tx_sym.kcode[0] && tx_sym.data[7:0] == 8'hFB) || unacked == 0) since_roll = -1;
        else if (since_roll > 60) begin
          fail("no replay once the link is retrained");
          since_roll = -1;
        end
      end
    end

    if (dl_state == DL_INACTIVE && !tx_sym.kcode[0]) begin
      i_class = 0;
      i_sets2 = 0;
    end

    // as the MAC: an SKP Ordered Set is due every 148 clocks (1180 Symbol Times)
    // and goes out in a word without a packet, before 1538 and a packet more
    if (l0 && !in_tlp && tx_sym.kcode == 0) begin
      skp_due  <= 1'b0;
      skp_wait = 0;
    end
    else if (l0 && now % 148 == 0) skp_due <= 1'b1;
    if (skp_due && l0) skp_wait++;
    else skp_wait = 0;
    if (skp_wait > 45) begin
      fail("no word free for an SKP Ordered Set");
      skp_wait = 0;
    end

    // back in L0: an Ack or Nak (00h, 10h) first, in case one was cut; UpdateFC-P
    // (80h) and UpdateFC-NP (90h)
    if (l0 && tx_sym.kcode[0] && tx_sym.data[7:0] == 8'h5C) begin
      if (want_ack && tx_sym.data[15:8] != 8'h00 && tx_sym.data[15:8] != 8'h10) fail("back in L0, but no Ack first");
      want_ack = 1'b0;
      if (fc_want_p && tx_sym.data[15:8] == 8'h80) begin
        fc_want_p = 1'b0;
        n_fc++;
      end
      if (fc_want_np && tx_sym.data[15:8] == 8'h90) begin
        fc_want_np = 1'b0;
        n_fc++;
      end
    end
    if (!l0 || dl_state != DL_ACTIVE) begin
      fc_want_p  = 1'b0;
      fc_want_np = 1'b0;
      want_ack   = 1'b0;
    end
    else if (!l0_was) begin
      fc_want_p  = 1'b1;
      fc_want_np = 1'b1;
      want_ack   = 1'b1;
      fc_wait    = 0;
    end
    l0_was = l0;
    if (fc_want_p || fc_want_np) fc_wait++;
    if (fc_wait > 60 && (fc_want_p || fc_want_np)) begin
      fail("no UpdateFC once back in L0");
      fc_want_p  = 1'b0;
      fc_want_np = 1'b0;
    end

    // the DLL's words; while the link retrains the MAC drops them
    if (!l0) begin
      in_tlp = 0;
      // a replay that starts as the link leaves L0 is lost; REPLAY_TIMER's turn
      if (tx_sym.kcode[0] && tx_sym.data[7:0] == 8'hFB && {tx_sym_at(1), tx_sym_at(2)} == {4'h0, nak_next}) nak_when = -1;
    end
    else if (tx_sym.kcode[0] && tx_sym.data[7:0] == 8'h5C) begin  // a DLLP
      if (in_tlp) fail("a DLLP inside a TLP");
      if (tx_sym.data !== dllp_word(tx_sym.data[15:8], {tx_sym.data[23:16], tx_sym.data[31:24], tx_sym.data[39:32]}))
        fail($sformatf("a DLLP with a bad CRC: %h", tx_sym.data));
      // InitFC1 and InitFC2 come back: the partner's credits
      if (dl_state != DL_ACTIVE && (tx_sym.data[15] | tx_sym.data[14]) && !fc_mute) rx_sym <= tx_sym;
      // InitFCs go out in whole sets, P, NP, Cpl, of one type (3.3.1), and a set of
      // InitFC2 before anything else
      if (tx_sym.data[14]) begin
        if (int'(tx_sym.data[13:12]) != i_class) fail("InitFCs out of order");
        if (i_class != 0 && tx_sym.data[15] != i_two) fail("a set of InitFC1 and InitFC2");
        i_two   = tx_sym.data[15];
        i_class = (i_class + 1) % 3;
        if (i_two && i_class == 0) i_sets2++;
      end
      else if (i_class != 0 || i_sets2 == 0) fail("a DLLP before the InitFC2s are out");
      if (fc_mute && tx_sym.data[15:12] == 4'h4) n_init[0]++;
      if (fc_mute && tx_sym.data[15:12] == 4'h5) n_init[1]++;
      if (fc_mute && tx_sym.data[15:12] == 4'h6) n_init[2]++;
    end
    else begin
      for (int i = 0; i < 8; i++) begin
        automatic logic [7:0] b = tx_sym.data[8*i+:8];
        if (tx_sym.kcode[i] && b == 8'hFB) begin
          if (in_tlp) fail("an STP inside a TLP");
          in_tlp = 1;
          rxb.delete();
          if (nak_when >= 0 && {tx_sym_at(i + 1), tx_sym_at(i + 2)} == {4'h0, nak_next}) nak_when = -1;
        end
        else if (tx_sym.kcode[i] && b == 8'hFD) begin
          if (in_tlp) take_tlp();
          in_tlp = 0;
        end
        else if (tx_sym.kcode[i]) fail($sformatf("K symbol %h", b));
        else if (in_tlp) rxb.push_back(b);
        else if (b != 8'h00) fail($sformatf("a byte %h outside a packet", b));
      end
    end

    // a largest TLP under way may go out first, and a few DLLPs
    if (!l0 || retrain || dl_state != DL_ACTIVE) nak_when = (nak_when >= 0) ? now : nak_when;
    else if (nak_when >= 0 && now - nak_when > 60) begin
      fail($sformatf("no replay of TLP %0d after its Nak", nak_next));
      nak_when = -1;
    end

    // Acks merge until ack_at runs out
    if (ack_at > 0) ack_at--;
    else if (ack_at == 0) begin
      answer(0, next_rcv - 1'b1, rtt() / 2);
      ack_at = -1;
    end
    if (l0 && q.size() != 0 && q[0].at <= now && dl_state == DL_ACTIVE) begin
      automatic dllp_t d = q.pop_front();
      if (hit(p_odd)) begin  // ahead of the real one, which is lost
        automatic bit       future = urnd() % 2;
        automatic bit       nak = urnd() % 2;
        automatic seq_num_t n;
        n = future ? dut.u_retry.next_seq + 12'd16 + seq_num_t'((urnd() % 4 == 0) ? 2030 : urnd() % 30)
                   : dut.u_retry.ackd_seq - 1'b1 - seq_num_t'(urnd() % 30);
        if (future) n_future++;
        else n_old++;
        rx_sym.data  <= dllp_word(nak ? 8'h10 : 8'h00, {8'h00, 4'h0, n});
        rx_sym.kcode <= 8'h81;
        if (nak_when >= 0) nak_when = -1;
      end
      else if (!hit(p_dllp_lost)) begin
        rx_sym.data  <= dllp_word(d.nak ? 8'h10 : 8'h00, {8'h00, 4'h0, d.seq});
        rx_sym.kcode <= 8'h81;
        if (d.nak && seq_num_t'(dut.u_retry.next_seq - 1'b1 - d.seq) - 1 < 2047) begin
          nak_when = now;
          nak_next = d.seq + 1'b1;
        end
        else if (nak_when >= 0 && seq_num_t'(d.seq - nak_next) < 2048) nak_when = -1;  // Acked meanwhile
        if (d.seq != acked_dut && seq_num_t'(d.seq - acked_dut) < 2048) begin
          acked_dut  = d.seq;
          acked_when = now;
        end
      end
    end
  end

  // ---- The link: up, retraining, down ------------------------------------------------

  task automatic link_up();
    @(posedge clk);
    linkup <= 1'b1;
    l0     <= 1'b1;
    for (int t = 0; t < 4000 && dl_state != DL_ACTIVE; t++) @(posedge clk);
    if (dl_state != DL_ACTIVE) begin
      $display("ERROR: the DLL does not reach DL_Active");
      $display("TEST FAILED");
      $finish;
    end
  endtask

  initial begin
    @(negedge reset);
    forever begin
      @(posedge clk);
      if (dl_state == DL_ACTIVE && l0 && (retrain || (phase != CLEAN && urnd() % 3000 == 0))) begin
        n_retrain++;
        repeat (urnd() % 8) @(posedge clk);
        l0 <= 1'b0;
        repeat (45 + urnd() % 150) @(posedge clk);  // longer than a largest TLP, as it is
        l0 <= 1'b1;
      end
      if (phase == DROPS && urnd() % 6000 == 0) begin
        n_drop++;
        linkup <= 1'b0;
        l0     <= 1'b0;
        repeat (3) @(posedge clk);
        for (int t = 0; t < 50 && dl_state != DL_INACTIVE; t++) @(posedge clk);
        repeat (40) @(posedge clk);
        // both sides start over; what was not delivered is lost (the TL's matter)
        n_flushed += exp.size();
        exp.delete();
        q.delete();
        next_rcv      = '0;
        nak_scheduled = 0;
        ack_at        = -1;
        acked_dut     = '1;
        nak_when      = -1;
        link_up();
      end
    end
  end

  task automatic drain(input string what);
    stop = 1;
    for (int t = 0; t < 60000 && exp.size() != 0; t++) @(posedge clk);
    if (exp.size() != 0) fail($sformatf("%s: %0d TLPs never delivered", what, exp.size()));
    // The partner may still lose Acks (p_dllp_lost) while it drains: the last TLP
    // is then Acked only after a replay ("REPLAY_TIMER - Counts time that
    // determines when a replay is required", 3.5.2.1), whose Ack may be lost too.
    // So wait for the Ack, over several replay rounds, not a fixed time
    for (int t = 0; t < 600 || ((unacked != 0 || !dut.u_retry.empty) && t < 8000); t++) @(posedge clk);
    if (dut.u_retry.next_seq != next_rcv || unacked != 0)
      fail($sformatf("%s: NEXT_TRANSMIT_SEQ %0d, %0d not Acked; the partner expects %0d", what, dut.u_retry.next_seq, unacked, next_rcv));
    if (!dut.u_retry.empty) fail($sformatf("%s: the retry buffer is not empty", what));
    stop = 0;
  endtask

  initial begin
    automatic int n0, v1;
    automatic seq_num_t v0;
    automatic int seed_;
    if ($value$plusargs("seed=%d", seed_)) seed = seed_;
    if ($value$plusargs("tlps=%d", seed_)) n_tlps = seed_;
    repeat (5) @(posedge clk);
    reset <= 1'b0;
    fc_mute = 1'b1;
    fork
      begin
        repeat (3000) @(posedge clk);
        fc_mute = 1'b0;
      end
    join_none
    link_up();
    $display("tb_retry: no answer for 3000 clocks: %0d, %0d, %0d InitFC1-P, -NP, -Cpl", n_init[0], n_init[1], n_init[2]);
    foreach (n_init[i]) if (n_init[i] < 300 || n_init[i] + 1 < n_init[0]) fail("InitFC1 not repeated back to back");
    for (int t = 0; t < 20000 && n_clean < 300; t++) @(posedge clk);
    if (n_clean < 300) fail($sformatf("clean: stuck after %0d TLPs", n_clean));
    drain("clean");
    $display("tb_retry: clean, %0d clocks a 128-byte TLP (19 on the line), up to %0d in flight", (t_last - t_first) / 200,
             max_flight);
    if ((t_last - t_first) / 200 > 21) fail("clean: not at line rate");
    if (max_flight < 3) fail("clean: no TLPs overlap");
    if (n_dup + n_nak + n_timeout != 0) fail("clean: a replay");

    // no answers at all, TLPs in flight
    phase       = RANDOM;
    p_dllp_lost = 1000;
    for (int t = 0; t < 6000 && n_roll == 0; t++) @(posedge clk);
    if (n_roll == 0 || n_timeout != 4) fail($sformatf("no answers: %0d timeouts, %0d REPLAY_NUM rollovers", n_timeout, n_roll));
    repeat (400) @(posedge clk);
    if (n_asked == 0 || retrain) fail("no answers: the DLL does not ask for a retraining");
    p_dllp_lost = 0;
    drain("no answers");

    // two replays, an Ack that frees a TLP, then four more until REPLAY_NUM rolls over
    n0          = n_timeout;
    p_dllp_lost = 1000;
    for (int t = 0; t < 6000 && n_timeout < n0 + 2; t++) @(posedge clk);
    p_dllp_lost = 0;
    v0          = dut.u_retry.ackd_seq;
    for (int t = 0; t < 2000 && dut.u_retry.ackd_seq == v0; t++) @(posedge clk);
    p_dllp_lost = 1000;
    q.delete();
    n0 = n_timeout;
    v1 = n_roll;
    for (int t = 0; t < 8000 && n_roll == v1; t++) @(posedge clk);
    if (n_timeout != n0 + 4) fail($sformatf("REPLAY_NUM rolls over after %0d timeouts since the last Ack, expected 4", n_timeout - n0));
    p_dllp_lost = 0;
    drain("an Ack in between");

    for (int k = 0; k < 2; k++) begin
      p_bad       = 30;
      p_lost      = 20;
      p_dllp_lost = 60;
      p_odd       = 20;
      phase       = (k == 0) ? RANDOM : DROPS;
      n0          = n_sent;
      for (longint t = 0; n_sent < n0 + n_tlps && t < 400 * n_tlps; t++) @(posedge clk);
      if (n_sent < n0 + n_tlps) fail($sformatf("phase %0d: stuck after %0d TLPs", k, n_sent - n0));
      p_odd = 0;
      phase = RANDOM;  // no link drop while it drains
      repeat (3000) @(posedge clk);
      drain((k == 0) ? "random" : "link drops");
    end
    if (n_rx + n_flushed != n_sent) fail($sformatf("%0d TLPs sent, %0d delivered, %0d lost in link drops", n_sent, n_rx, n_flushed));
    $display("tb_retry: seed %0d, %0d TLPs, %0d delivered, %0d lost in %0d link drops; %0d corrupted, %0d lost, %0d duplicates,",
             seed, n_sent, n_rx, n_flushed, n_drop, n_bad, n_lost, n_dup);
    $display("          %0d Naks, %0d timeouts, %0d REPLAY_NUM rollovers, %0d retrainings, up to %0d in flight", n_nak, n_timeout,
             n_roll, n_retrain, max_flight);
    if (n_proto > n_future || n_proto < n_future - n_drop) fail($sformatf("%0d Data Link Protocol Errors, %0d Acks for a TLP never sent", n_proto, n_future));
    if (n_to_len < 2) fail("REPLAY_TIMER not measured");
    if (n_timeout <= 4 || n_nak == 0 || n_dup == 0 || n_drop == 0 || n_fc == 0 || n_old == 0 || n_future == 0) fail("a case was not reached");
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_retry

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 3, 2026
// -----------------------------------------------------------------------------
