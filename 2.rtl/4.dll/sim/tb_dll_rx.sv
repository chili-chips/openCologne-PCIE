// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dll_rx: dll_rx and rx_framer with a random stream of packets, as the MAC
//   hands them over: TLPs of 2 to 68 DWs (and a few up to 1029, Acked whole) and DLLPs, at any byte, back to back or
//   with gaps. What goes wrong on a line goes wrong here:
//     - a bad LCRC; a nullified TLP (EDB, inverted LCRC), EDB with any other
//     - a Receiver Error in a word, which may hold the end of one packet and the
//       start of the next: both are dropped
//     - a TLP without END, cut by the next packet, by nothing for long, or by
//       the end of packets (pkt_en, Recovery)
//     - a symbol that does not decode: the PHY makes it EDB, at any place of a TLP
//     - duplicates, good and bad, and TLPs out of sequence, as in a replay
//     - DLLPs with a bad CRC, or EDB in place of END
//   Between the packets: Idle data, SKP Ordered Sets, TSs, any data, and Receiver
//   Errors, which are nobody's.
//   A model of PCIe 2.1, 3.5.3.1 says what must come out: each TLP, word by
//   word, each Ack and Nak with its number, each DLLP, each error.
//   bash run-dll-rx.sh [--seed N] [--packets N]
//==========================================================================

// No `timescale: 1ns/10ps from the simulator command line (run-dll-rx.sh)

module tb_dll_rx;
  import pipe_pkg::*;
  import dll_pkg::*;
  import rnd_pkg::*;

  int seed = 1;
  int n_pkts = 100000;

  logic clk = 1'b0;
  logic reset = 1'b1;
  always #5 clk = ~clk;

  pipe_sym_t rx = '0;
  logic rx_err = 1'b0;
  logic link_active = 1'b0, link_inactive = 1'b1;
  logic pkt_en = 1'b1;  // the MAC passes packets
  axis_if #(.USER_W(1)) rx_tlp ();  // to the TL: tuser ok
  assign rx_tlp.tready = 1'b1;
  fc_dllp_t  rx_dllp;
  logic      ack_due, nak_due, receiver_error, bad_tlp, bad_dllp, dup_tlp, tlp_seen;
  seq_num_t  last_seq;

  dll_rx dut (
      .clk(clk), .reset(reset), .rx(rx), .rx_err(rx_err), .link_active(link_active), .link_inactive(link_inactive),
      .pkt_en(pkt_en),
      .m_axis_tlp(rx_tlp), .rx_dllp(rx_dllp), .tlp_seen(tlp_seen), .ack_due(ack_due), .nak_due(nak_due), .last_seq(last_seq),
      .receiver_error(receiver_error), .bad_tlp(bad_tlp), .bad_dllp(bad_dllp), .dup_tlp(dup_tlp)
  );

  int errors = 0;
  function automatic void fail(input string what);
    errors++;
    if (errors < 12) $display("[%0t] ERROR: %s", $time, what);
  endfunction

  // ---- CRCs, serial, bit 0 of byte 0 first: not the DUT's ------------------------------
  typedef logic [7:0] bytes_t[$];

  function automatic logic [31:0] lcrc_of(input bytes_t b);
    logic [31:0] c = '1;
    logic [31:0] r;
    foreach (b[i]) for (int k = 0; k < 8; k++) c = {c[30:0], 1'b0} ^ ((c[31] ^ b[i][k]) ? 32'h04C1_1DB7 : 32'h0);
    for (int i = 0; i < 32; i++) r[i] = ~c[31-i];
    return r;
  endfunction

  function automatic logic [15:0] crc16_of(input bytes_t b);
    logic [15:0] c = '1;
    logic [15:0] r;
    foreach (b[i]) for (int k = 0; k < 8; k++) c = {c[14:0], 1'b0} ^ ((c[15] ^ b[i][k]) ? 16'h100B : 16'h0);
    for (int i = 0; i < 16; i++) r[i] = ~c[15-i];
    return r;
  endfunction

  // ---- What must come out --------------------------------------------------------------
  typedef struct {
    logic [31:0] dw[$];
  } tlp_t;
  typedef struct {
    bit       nak;
    seq_num_t seq;
  } acknak_t;
  tlp_t        want_tlp[$];
  acknak_t     want_ack[$];
  logic [23:0] want_dllp[$];  // packet_type, update_type, credits
  int          want_bad = 0, want_dup = 0, want_bad_dllp = 0, want_rcv = 0, maybe_rcv = 0;
  int          got_seen = 0, n_stp = 1;  // TLPs that start: FC_INIT2 may end with one
  int          got_bad = 0, got_dup = 0, got_bad_dllp = 0, got_rcv = 0, n_tlps = 0;

  int          no_pkt_words = 0;  // words to the TL with pkt_en low for longer than the pipeline
  int          no_pkt_for = 0;
  logic [31:0] got[$];  // the TLP coming in
  bit sop = 1;  // the next word is a TLP's first: the one after tlast, as the TL takes it
  bit got_last = 0, got_half = 0;  // half: the last word holds one DW (the TL checks Length to the DW)
  always @(posedge clk) begin
    if (!reset) begin
      if (link_inactive) sop = 1;
      no_pkt_for = pkt_en ? 0 : no_pkt_for + 1;
      if (rx_tlp.tvalid && no_pkt_for > 4) no_pkt_words++;
      if (rx_tlp.tvalid) begin
        if (sop) got.delete();
        got.push_back(rx_tlp.tdata[31:0]);
        got.push_back(rx_tlp.tdata[63:32]);
        got_last = rx_tlp.tlast;
        got_half = keep_to_half(rx_tlp.tkeep);
        if (!keep_ok(rx_tlp.tkeep, rx_tlp.tlast)) fail($sformatf("tkeep %02h, tlast %0d", rx_tlp.tkeep, rx_tlp.tlast));
        sop = rx_tlp.tlast;
      end
      if (rx_tlp.tuser[0]) begin
        if (want_tlp.size() == 0) fail("a TLP nobody sent");
        else begin
          automatic tlp_t w = want_tlp.pop_front();
          automatic int   n = w.dw.size();
          if (!got_last || got.size() != (n + 1) / 2 * 2) fail($sformatf("%0d DWs and last %0d, %0d sent", got.size(), got_last, n));
          else if (got_half != n[0]) fail($sformatf("half %0d, %0d DWs sent", got_half, n));
          else for (int i = 0; i < n; i++) if (got[i] !== w.dw[i]) fail($sformatf("DW %0d of %0d: %h, sent %h", i, n, got[i], w.dw[i]));
          n_tlps++;
        end
        got.delete();  // an ok for nothing would show
        got_last = 0;
        got_half = 0;
      end
      if (ack_due && nak_due) fail("an Ack and a Nak");
      if (ack_due || nak_due) begin
        if (want_ack.size() == 0) fail($sformatf("%s %0d for nothing", nak_due ? "Nak" : "Ack", last_seq));
        else begin
          automatic acknak_t a = want_ack.pop_front();
          if (a.nak != nak_due || a.seq != last_seq)
            fail($sformatf("%s %0d, expected %s %0d", nak_due ? "Nak" : "Ack", last_seq, a.nak ? "Nak" : "Ack", a.seq));
        end
      end
      if (rx_dllp.valid) begin
        if (want_dllp.size() == 0) fail("a DLLP nobody sent");
        else if (want_dllp.pop_front() != {rx_dllp.packet_type, rx_dllp.update_type, rx_dllp.cred}) fail("a DLLP differs");
      end
      got_bad += int'(bad_tlp);
      got_dup += int'(dup_tlp);
      got_seen += int'(tlp_seen);
      got_bad_dllp += int'(bad_dllp);
      got_rcv += int'(receiver_error);
    end
  end

  // ---- The line -----------------------------------------------------------------------------
  // a byte of the line, and of which packet
  logic [7:0] line_b[$];
  bit         line_k[$];
  int         line_p[$];  // 0: between packets
  bit         err_word[$];

  task automatic put(input logic [7:0] b, input bit k, input int p);
    line_b.push_back(b);
    line_k.push_back(k);
    line_p.push_back(p);
  endtask

  // the line so far goes out; a part of a word stays for the next time
  task automatic play(input bit all);
    while (line_b.size() >= 8 || (all && line_b.size() != 0)) begin
      rx     <= '0;
      rx_err <= 1'b0;
      for (int i = 0; i < 8; i++) begin
        if (line_b.size() != 0) begin
          rx.data[8*i+:8] <= line_b.pop_front();
          rx.kcode[i]     <= line_k.pop_front();
          void'(line_p.pop_front());
        end
      end
      if (err_word.size() != 0) rx_err <= err_word.pop_front();
      @(posedge clk);
    end
    if (all) begin
      rx     <= '0;
      rx_err <= 1'b0;
    end
  endtask

  // ---- The packets, and the model of 3.5.3.1 ------------------------------------------------
  typedef enum int {
    GOOD, BAD_LCRC, NULLIFIED, EDB_ONLY, NO_END, DUP, DUP_BAD, AHEAD, RCV_ERR, CODE_ERR
  } kind_e;
  int       n_kind[10] = '{default: 0};
  seq_num_t m_last = '1;
  bit       m_held = 0;
  int       pid = 0;
  int       err_next = 0;  // packets ago a TLP had a Receiver Error: 3 less this

  function automatic void m_nak();
    acknak_t a;
    if (!m_held) begin
      a.nak = 1;
      a.seq = m_last;
      want_ack.push_back(a);
    end
    m_held = 1;
  endfunction

  // Receiver Errors: which of the packet's words, if any; true if one is in it
  function automatic bit mark_err(input int from, input bit want);
    int w0 = from / 8, w1 = (line_b.size() - 1) / 8;
    bit hit = 0;
    while (err_word.size() <= w1) err_word.push_back(1'b0);
    if (want) begin  // not in a word the packet before ends in: that one is judged already
      int f = (from + 7) / 8;
      err_word[f+urnd()%(w1-f+1)] = 1'b1;
    end
    for (int w = w0; w <= w1; w++) hit |= err_word[w];
    return hit;
  endfunction

  task automatic send_tlp(input kind_e kind, input int nd);
    bytes_t      b;
    tlp_t        t;
    logic [31:0] c;
    seq_num_t    s;
    acknak_t     a;
    int          from = line_b.size();
    bit          err;
    s = m_last + 1'b1;
    if (kind == DUP || kind == DUP_BAD) s = m_last - seq_num_t'((urnd() % 4 == 0) ? 2047 : urnd() % 20);
    if (kind == AHEAD) s = m_last + 12'd2 + seq_num_t'((urnd() % 4 == 0) ? 2046 : urnd() % 20);
    n_kind[kind]++;
    n_stp++;
    pid++;
    b.push_back({4'(urnd()), s[11:8]});  // the LCRC covers the reserved bits too
    b.push_back(s[7:0]);
    for (int i = 0; i < nd; i++) begin
      t.dw.push_back(urnd());
      for (int k = 0; k < 4; k++) b.push_back(t.dw[i][8*k+:8]);
    end
    c = lcrc_of(b);
    if (kind == BAD_LCRC || kind == DUP_BAD) c = c ^ (32'h1 << (urnd() % 32));
    if (kind == NULLIFIED) c = ~c;
    if (kind == EDB_ONLY && urnd() % 2 == 0) c = ~c ^ (32'h1 << (urnd() % 32));
    put(8'hFB, 1, pid);
    foreach (b[i]) put(b[i], 0, pid);
    for (int k = 0; k < 4; k++) put(c[8*k+:8], 0, pid);
    if (kind == NO_END) put(8'h55, 0, pid);
    else put((kind == NULLIFIED || kind == EDB_ONLY) ? 8'hFE : 8'hFD, 1, pid);
    if (kind == CODE_ERR) begin  // after STP, in a word of its own (as in mark_err)
      int f = (from % 8 == 0) ? from + 1 : (from + 7) / 8 * 8;
      int at = f + urnd() % (line_b.size() - f);
      line_b[at] = 8'hFE;
      line_k[at] = 1;
      void'(mark_err(from, 0));
      err_word[at/8] = 1'b1;
    end
    err = mark_err(from, kind == RCV_ERR);

    if (kind == NO_END && !err) begin
      want_bad++;
      m_nak();
    end
    else if (err) begin
      want_rcv++;
      m_nak();
    end
    else if (kind == NULLIFIED) ;
    else if (kind == EDB_ONLY || kind == BAD_LCRC || kind == DUP_BAD) begin
      want_bad++;
      m_nak();
    end
    else if (kind == DUP) begin
      want_dup++;
      a.nak = 0;
      a.seq = m_last;
      want_ack.push_back(a);
    end
    else if (kind == AHEAD) begin
      if (!m_held) want_bad++;
      m_nak();
    end
    else begin
      m_last = s;
      m_held = 0;
      a.nak  = 0;
      a.seq  = s;
      want_ack.push_back(a);
      want_tlp.push_back(t);
    end
    if (err) err_next = 3;
  endtask

  task automatic send_dllp(input bit bad, input bit rcv, input bit no_end = 0);
    bytes_t      b;
    logic [15:0] c;
    int          from = line_b.size();
    bit          err;
    pid++;
    for (int i = 0; i < 4; i++) b.push_back(8'(urnd()));
    c = crc16_of(b);
    if (bad) c = c ^ (16'h1 << (urnd() % 16));
    put(8'h5C, 1, pid);
    foreach (b[i]) put(b[i], 0, pid);
    for (int k = 0; k < 2; k++) put(c[8*k+:8], 0, pid);
    put(no_end ? 8'hFE : 8'hFD, 1, pid);  // no END: EDB in its place
    err = mark_err(from, rcv);
    if (err) begin
      want_rcv++;
      if (err_next != 0) maybe_rcv++;  // the pulse may meet the one of a TLP just before
    end
    else if (bad || no_end) want_bad_dllp++;
    // only a Type byte of VC0 or a PM DLLP's (0010_0xxx) comes out: a reserved
    // one, or one of another VC, is discarded, no error (3.5.2.2, nit 6)
    else if (!b[0][3] && (b[0][2:0] == 3'd0 || b[0][7:4] == 4'b0010))
      want_dllp.push_back({b[0][7:4], b[1][5:0], b[2][7:6], b[2][3:0], b[3]});
    if (err_next != 0) err_next--;
  endtask

  function automatic int gap();
    case (urnd() % 4)
      0:       return 0;
      1:       return 0;
      2:       return urnd() % 8;
      default: return urnd() % 40;
    endcase
  endfunction

  task automatic between(input int n);
    int from = line_b.size();
    int w;
    while (n > 0) begin
      int kind = urnd() % 5;
      if (kind == 0 && n >= 4) begin
        put(8'hBC, 1, 0);  // COM
        repeat (3) put(8'h1C, 1, 0);  // SKP
        n -= 4;
      end
      else if (kind == 1 && n >= 16) begin
        put(8'hBC, 1, 0);
        repeat (2) put(8'hF7, 1, 0);  // PAD
        repeat (13) put(8'h4A, 0, 0);
        n -= 16;
      end
      else if (kind == 2) begin
        put(8'(urnd()), 0, 0);
        n--;
      end
      else begin
        put(8'h00, 0, 0);
        n--;
      end
    end
    // a Receiver Error in a word with no packet in it
    w = (from + 7) / 8;
    if ((w + 1) * 8 <= line_b.size() && urnd() % 3 == 0) begin
      while (err_word.size() <= w) err_word.push_back(1'b0);
      err_word[w] = 1'b1;
    end
  endtask

  function automatic int dws();
    case (urnd() % 4)
      0:       return 68;  // the largest: 4-DW header, 256 bytes
      1:       return 3 + urnd() % 2;
      2:       return 2 + urnd() % 10;
      default: return 2 + urnd() % 67;
    endcase
  endfunction

  bit was_cut = 0;
  task automatic one();
    int    r;
    kind_e k;
    r = urnd() % 100;
    if (r < 30) send_dllp(urnd() % 8 == 0, !was_cut && urnd() % 10 == 0);
    else begin
      r = urnd() % 100;
      k = (r < 70) ? GOOD : (r < 74) ? BAD_LCRC : (r < 78) ? NULLIFIED : (r < 81) ? EDB_ONLY : (r < 84) ? NO_END
        : (r < 89) ? DUP : (r < 91) ? DUP_BAD : (r < 94) ? AHEAD : (r < 97) ? RCV_ERR : CODE_ERR;
      if (was_cut && (k == RCV_ERR || k == CODE_ERR)) k = GOOD;  // whose error it is depends on where the cut falls
      send_tlp(k, dws());
      was_cut = (k == NO_END);
      if (was_cut) begin
        repeat ((urnd() % 8 == 0) ? 700 : 0) put(8'h00, 0, 0);  // nothing for long
        return;
      end
    end
    was_cut = 0;
    between(gap());
  endtask

  task automatic settle(input string what);
    play(1);
    repeat (200) @(posedge clk);
    if (want_tlp.size() != 0) fail($sformatf("%s: %0d TLPs never came", what, want_tlp.size()));
    if (want_ack.size() != 0) fail($sformatf("%s: %0d Acks and Naks never came", what, want_ack.size()));
    if (want_dllp.size() != 0) fail($sformatf("%s: %0d DLLPs never came", what, want_dllp.size()));
    if (got_bad != want_bad) fail($sformatf("%s: %0d Bad TLPs, expected %0d", what, got_bad, want_bad));
    if (got_seen != n_stp) fail($sformatf("%s: %0d TLPs seen to start, %0d sent", what, got_seen, n_stp));
    if (got_dup != want_dup) fail($sformatf("%s: %0d duplicates, expected %0d", what, got_dup, want_dup));
    if (got_bad_dllp != want_bad_dllp) fail($sformatf("%s: %0d Bad DLLPs, expected %0d", what, got_bad_dllp, want_bad_dllp));
    if (got_rcv > want_rcv || got_rcv < want_rcv - maybe_rcv)
      fail($sformatf("%s: %0d Receiver Errors, expected %0d", what, got_rcv, want_rcv));
    if (last_seq != m_last) fail($sformatf("%s: last_seq %0d, expected %0d", what, last_seq, m_last));
  endtask

  initial begin
    automatic int v;
    if ($value$plusargs("seed=%d", v)) seed = v;
    if ($value$plusargs("packets=%d", v)) n_pkts = v;
    repeat (5) @(posedge clk);
    reset <= 1'b0;
    link_inactive <= 1'b0;
    @(posedge clk);

    // the link not up yet: DLLPs only
    repeat (20) begin
      send_dllp(0, 0);
      play(0);
    end
    begin  // a TLP now is nobody's
      automatic bytes_t b;
      put(8'hFB, 1, 1);
      repeat (30) put(8'h11, 0, 1);
      put(8'hFD, 1, 1);
    end
    while (err_word.size() < (line_b.size() + 7) / 8) err_word.push_back(1'b0);
    settle("FC_INIT1");
    link_active <= 1'b1;
    @(posedge clk);

    // the largest TLP, then the smallest back to back while it goes to the TL
    send_tlp(GOOD, 68);
    repeat (60) send_tlp(GOOD, 3);
    settle("back to back");

    // longer than any TLP we take, up to the largest of the spec (4-DW header,
    // 1024 DWs, digest): with a good LCRC Acked and handed on whole, the TL
    // finds it Malformed (3.5.3.1, 2.2.2); a bad LCRC: Nak, as any
    send_tlp(GOOD, 130);
    send_tlp(GOOD, 1029);
    send_tlp(BAD_LCRC, 300);
    send_tlp(GOOD, 3);
    settle("long TLPs");

    // A TLP under way when the MAC stops passing packets (Recovery.RcvrCfg):
    // cut there, a Bad TLP and a Nak. The TS data after it never reach the TL
    send_tlp(NO_END, 20);
    play(1);
    pkt_en <= 1'b0;
    repeat (40) put(8'h4A, 0, 0);
    play(1);
    repeat (4) @(posedge clk);
    pkt_en <= 1'b1;
    send_tlp(GOOD, 3);
    settle("cut by the end of packets");
    if (no_pkt_words != 0) fail($sformatf("%0d words to the TL while no packets may come", no_pkt_words));

    // DLLPs with EDB in place of END: dropped, each a Bad DLLP
    repeat (8) begin
      send_dllp(0, 0, 1);
      between(gap());
    end
    send_tlp(GOOD, 3);
    settle("DLLPs without END");

    for (int i = 0; i < n_pkts; i++) begin
      one();
      if (line_b.size() > 2000) play(0);
      // now and then the link goes down: the numbers start over
      if (i % 4000 == 3999) begin
        settle("random");
        link_active   <= 1'b0;
        link_inactive <= 1'b1;
        repeat (4) @(posedge clk);
        link_active   <= 1'b1;
        link_inactive <= 1'b0;
        m_last = '1;
        m_held = 0;
        @(posedge clk);
      end
    end
    send_tlp(GOOD, 4);
    settle("end");
    foreach (n_kind[k]) if (n_pkts >= 1000 && n_kind[k] == 0) fail($sformatf("no TLP of kind %0d", k));
    $display("tb_dll_rx: seed %0d, %0d packets, %0d TLPs to the TL; %0d Bad TLPs, %0d duplicates, %0d Bad DLLPs, %0d Receiver Errors",
             seed, pid, n_tlps, got_bad, got_dup, got_bad_dllp, got_rcv);
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_dll_rx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
