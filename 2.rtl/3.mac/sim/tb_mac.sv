// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_mac: mac_rx and mac_tx, each against a model that goes through the spec
//   symbol by symbol.
//
//   RX: a random stream with no regard for words: SKP Ordered Sets of one to five
//   SKP, TS1 and TS2 of either polarity, whole or with a symbol broken, other
//   Ordered Sets (EIOS among them), scrambled data with K symbols, Idle data.
//   RxValid low now and then: that word comes with rx_err. Every word to the DLL
//   and every pulse to the LTSSM is compared, in its clock.
//
//   TX: random orders from the LTSSM, at any moment, and packets from a DLL that
//   keeps the rule of skp_due. What goes out is taken apart: whole TSs with the
//   right numbers, only Ordered Sets where only they may go (4.2.7.1), the
//   packets word by word, and SKP Ordered Sets as often as they must be.
//==========================================================================

module tb_mac
  import pipe_pkg::*;
  import mac_pkg::*;
  import rnd_pkg::*;
;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #16ns clk = ~clk;

  int errors = 0;
  int seed;
  int words;

  task automatic fail(input string what);
    $display("[%0t] ERROR: %s", $time, what);
    errors++;
    if (errors > 20) begin
      $display("TEST FAILED");
      $finish;
    end
  endtask

  function automatic int rnd(input int n);  // 0 to n - 1
    return int'(urnd_range(n - 1));
  endfunction

  // The scrambler, bit by bit (4.2.3)
  function automatic logic [23:0] scr_byte(input logic [15:0] s);  // {the LFSR a symbol on, the key}
    logic [7:0] key;
    for (int i = 0; i < 8; i++) begin
      key[i] = s[15];
      s      = {s[14:0], 1'b0} ^ (s[15] ? 16'h0039 : 16'h0000);
    end
    return {s, key};
  endfunction

  typedef logic [8:0] sym_t;  // K, data
  function automatic sym_t kk(input logic [7:0] d);
    return {1'b1, d};
  endfunction
  localparam sym_t COM = {1'b1, K_COM}, SKP = {1'b1, K_SKP}, PAD = {1'b1, K_PAD};

  //------------------------------------------------------------------------
  // RX
  //------------------------------------------------------------------------
  pipe_sym_t rx_in = '0;
  rx_status_e rx_status = RX_OK;
  logic descramble = 1'b1, pkt_en = 1'b1, rx_valid = 1'b1;
  pipe_sym_t rx;
  logic rx_err, idle, skp;
  rx_os_t os;

  mac_rx u_rx (
      .clk(clk), .rst_n(rst_n), .pipe_rx(rx_in), .rx_status(rx_status), .rx_valid(rx_valid), .descramble(descramble),
      .pkt_en(pkt_en), .rx(rx), .rx_err(rx_err), .os(os), .idle(idle), .skp(skp)
  );

  sym_t        line [$];  // the symbols to come
  logic [15:0] g_lfsr = 16'hFFFF;  // the sender's

  function automatic void put(input sym_t s, input logic scramble);
    logic [23:0] n;
    n = scr_byte(g_lfsr);
    if (scramble && !s[8]) s[7:0] ^= n[7:0];
    line.push_back(s);
    if (s == COM) g_lfsr = 16'hFFFF;
    else if (s != SKP) g_lfsr = n[23:8];
  endfunction

  task automatic item();
    int   n, bad;
    sym_t ts [16];
    unique case (rnd(10))
      0, 1: begin
        put(COM, 1'b0);
        n = 1 + rnd(5);
        repeat (n) put(SKP, 1'b0);
      end
      2, 3, 4: begin
        logic [7:0] id;
        id = (rnd(2) == 0) ? 8'h4A : 8'h45;
        if (rnd(6) == 0) id = ~id;
        ts[0] = COM;
        ts[1] = (rnd(3) == 0) ? PAD : {1'b0, 8'(urnd())};
        ts[2] = (rnd(3) == 0) ? PAD : {1'b0, 8'(urnd())};
        for (int i = 3; i < 6; i++) ts[i] = {1'b0, 8'(urnd())};
        for (int i = 6; i < 16; i++) ts[i] = {1'b0, id};
        if (rnd(5) == 0) begin
          bad     = 6 + rnd(10);
          ts[bad] = (rnd(2) == 0) ? {1'b0, 8'h4A} : {1'b0, ts[bad][7:0] ^ (8'd1 << rnd(8))};
        end
        n = (rnd(4) == 0) ? 1 + rnd(4) : 1;
        repeat (n) for (int i = 0; i < 16; i++) put(ts[i], 1'b0);
      end
      5: begin
        sym_t k;
        k = (rnd(2) == 0) ? kk(K_IDL) : kk(K_FTS);
        put(COM, 1'b0);
        repeat (3) put(k, 1'b0);
      end
      6: begin
        n = 1 + rnd(30);
        repeat (n) put(9'd0, 1'b1);
      end
      default: begin
        n = 1 + rnd(60);
        repeat (n) begin
          if (rnd(12) == 0) begin
            unique case (rnd(5))
              0: put(kk(K_STP), 1'b0);
              1: put(kk(K_SDP), 1'b0);
              2: put(kk(K_END), 1'b0);
              3: put(kk(K_EDB), 1'b0);
              default: put(PAD, 1'b0);
            endcase
          end
          else put((rnd(4) == 0) ? 9'd0 : {1'b0, 8'(urnd())}, 1'b1);
        end
      end
    endcase
  endtask

  // What must come, for each word sent; from its symbols, those after it too
  typedef struct {
    pipe_sym_t w;
    logic      err, idle, skp;
    rx_os_t    os;
  } exp_t;
  exp_t exps [$];
  logic [15:0] r_lfsr = 16'hFFFF;
  logic with_key = 1'b1;  // the word is scrambled
  logic with_pkt = 1'b1;
  int run = 0;  // of Idle data
  int n_ts = 0, n_os = 0, n_eios = 0, n_skp = 0, n_idle = 0;

  initial begin : rx_drive
    exp_t e;
    wait (rst_n);
    // a SKP Ordered Set first, as a link sends Ordered Sets before scrambled data:
    // the receiver's LFSR is in step from the first COM on (4.2.1.3)
    put(COM, 1'b0);
    put(SKP, 1'b0);
    forever begin
      @(negedge clk);
      while (line.size() < 8 + 24) item();
      e = '{default: '0};
      descramble = with_key;  // for the word before: it is descrambled now
      if (rnd(500) == 0) with_key = ~with_key;
      pkt_en = with_pkt;
      if (rnd(100) == 0) with_pkt = ~with_pkt;
      rx_status = RX_OK;
      if (rnd(20) == 0) rx_status = (rnd(2) == 0) ? DECODE_ERR : DISP_ERR;
      rx_valid = (rnd(40) != 0);  // no symbol lock, or an elastic buffer error
      e.err = (rx_status != RX_OK) | ~rx_valid;
      begin  // the Ordered Set that starts with the last COM of the word
        int p;
        p = -1;
        for (int b = 0; b < 8; b++) if (line[b] == COM) p = b;
        if (p >= 0) begin
          if (line[p+1] == SKP) e.skp = 1'b1;
          else begin
            logic [7:0] id;
            logic       all;
            id  = line[p+6][7:0];
            all = 1'b1;
            for (int i = 7; i < 16; i++) all &= (line[p+i][7:0] == id);
            e.os.valid   = 1'b1;
            e.os.eios    = (line[p+1] == kk(K_IDL));
            e.os.ts1     = all && id == 8'h4A;
            e.os.ts2     = all && id == 8'h45;
            e.os.inv     = all && (id == 8'hB5 || id == 8'hBA);
            e.os.link    = line[p+1][7:0];
            e.os.lane    = line[p+2][7:0];
            e.os.dis_scr = line[p+5][3];
          end
        end
      end
      for (int b = 0; b < 8; b++) begin
        sym_t        s;
        logic [23:0] n;
        s = line.pop_front();
        rx_in.data[8*b+:8] = s[7:0];
        rx_in.kcode[b]     = s[8];
        n = scr_byte(r_lfsr);
        if (s == COM) r_lfsr = 16'hFFFF;
        else if (s != SKP) r_lfsr = n[23:8];
        if (!s[8] && with_key) s[7:0] ^= n[7:0];
        e.w.data[8*b+:8] = s[7:0];
        e.w.kcode[b]     = s[8] & with_pkt;
        run    = (s == 9'd0) ? run + 1 : 0;
        e.idle = e.idle | (run >= 8);
      end
      e.err = e.err & with_pkt;
      exps.push_back(e);
    end
  end

  // a word is taken in at the clock edge after it is driven; rx follows one
  // clock on, idle and skp two, an Ordered Set four
  exp_t hx [6];
  int   n_rx = 0;
  initial begin : rx_check
    wait (rst_n);
    forever begin
      @(negedge clk);
      #1ns;
      for (int i = 5; i > 0; i--) hx[i] = hx[i-1];
      if (exps.size() > 0) hx[0] = exps.pop_front();
      n_rx++;
      if (n_rx > 10) begin
        if (rx !== hx[2].w) fail($sformatf("rx %h K %b, expected %h K %b", rx.data, rx.kcode, hx[2].w.data, hx[2].w.kcode));
        if (rx_err !== hx[2].err) fail("rx_err");
        if (idle !== hx[3].idle) fail($sformatf("idle %b", idle));
        if (skp !== hx[3].skp) fail($sformatf("skp %b", skp));
        if (os.valid !== hx[4].os.valid || (os.valid && {os.ts1, os.ts2, os.inv} !== {hx[4].os.ts1, hx[4].os.ts2, hx[4].os.inv}))
          fail($sformatf("os %b ts1 %b ts2 %b inv %b, expected %b %b %b %b", os.valid, os.ts1, os.ts2, os.inv,
                         hx[4].os.valid, hx[4].os.ts1, hx[4].os.ts2, hx[4].os.inv));
        if (os.valid && os.eios !== hx[4].os.eios) fail($sformatf("os eios %b", os.eios));
        if (os.valid && (os.ts1 || os.ts2) && {os.link, os.lane, os.dis_scr} !== {hx[4].os.link, hx[4].os.lane, hx[4].os.dis_scr})
          fail($sformatf("os link %h lane %h dis_scr %b, expected %h %h %b", os.link, os.lane, os.dis_scr,
                         hx[4].os.link, hx[4].os.lane, hx[4].os.dis_scr));
        n_os += int'(os.valid);
        n_ts += int'(os.ts1 | os.ts2 | os.inv);
        n_eios += int'(os.eios);
        n_skp += int'(skp);
        n_idle += int'(idle);
      end
    end
  end

  //------------------------------------------------------------------------
  // TX
  //------------------------------------------------------------------------
  tx_sel_e sel = TX_IDLE;
  ts_num_t num = {1'b0, 1'b0, 1'b1, 1'b1, K_PAD, K_PAD};  // no Hot Reset, Disable Link
  logic dis_scr = 1'b0;
  pipe_sym_t tx = '0, pipe_tx;
  logic tx_free = 1'b1, sent, eios_sent, skp_due;

  mac_tx u_tx (
      .clk(clk), .rst_n(rst_n), .sel(sel), .num(num), .dis_scr(dis_scr), .tx(tx), .tx_free(tx_free), .tx_bad('0),
      .pipe_tx(pipe_tx), .pipe_tx_bad(  /*LINT:OK*/), .sent(sent), .eios_sent(eios_sent), .skp_due(skp_due)
  );

  always @(posedge clk) if (rst_n && eios_sent) fail("an EIOS, none asked for");

  pipe_sym_t pkts [$];  // packet words on their way
  int   left = 0;  // words of the packet under way
  int   stay = 20;

  initial begin : tx_drive
    wait (rst_n);
    forever begin
      @(negedge clk);
      if (--stay <= 0) begin
        tx_sel_e was;
        was = sel;
        sel = tx_sel_e'(rnd(4));
        stay = (rnd(4) == 0) ? 1 + rnd(4) : 1 + rnd(600);
        if (sel != was) begin
          num.link_pad = (rnd(2) == 0);
          num.lane_pad = (rnd(2) == 0);
          num.link     = num.link_pad ? K_PAD : 8'(urnd());
          num.lane     = num.lane_pad ? K_PAD : 8'(urnd());
        end
        if ((sel == TX_TS2) && rnd(8) == 0) dis_scr = ~dis_scr;  // a COM follows
      end
      // the DLL: a packet starts only when no SKP is due, and in L0
      if (left == 0 && sel == TX_DATA && !skp_due && rnd(4) != 0) left = 1 + rnd(35);
      tx      = '0;
      tx_free = 1'b1;
      if (left > 0) begin
        tx_free  = 1'b0;
        tx.data  = {urnd(), urnd()};
        tx.kcode = (rnd(3) == 0) ? 8'(urnd()) : 8'h00;
        for (int b = 0; b < 8; b++) if (tx.kcode[b]) tx.data[8*b+:8] = K_STP;
        left--;
      end
    end
  end

  localparam logic [31:0] SKP_OS = {K_SKP, K_SKP, K_SKP, K_COM};
  logic [15:0] t_lfsr = 16'hFFFF;
  logic in_ts = 1'b0, ts2, t_sync = 1'b0;
  int since_skp = 0, skps = 0, tss = 0, n_pkt = 0;

  always @(posedge clk) begin : tx_check
    if (rst_n) begin
      tx_sel_e   s;
      pipe_sym_t w, t, p;
      logic      f, d, k0, want_sent;
      ts_num_t   n;
      s = sel; t = tx; f = tx_free; d = dis_scr; n = num;  // what it has before this edge
      #1ns;
      w = pipe_tx;
      // the word, descrambled, unless it is a TS's
      p  = w;
      k0 = w.kcode[0] && w.data[7:0] == K_COM;
      for (int b = 0; b < 8; b++) begin
        logic [23:0] x;
        x = scr_byte(t_lfsr);
        if (!w.kcode[b] && !d) p.data[8*b+:8] ^= x[7:0];
        if (w.kcode[b] && w.data[8*b+:8] == K_COM) t_lfsr = 16'hFFFF;
        else if (!(w.kcode[b] && w.data[8*b+:8] == K_SKP)) t_lfsr = x[23:8];
      end
      t_sync = t_sync | k0;
      want_sent = 1'b0;
      since_skp++;
      if (since_skp == 148 + 35 + 4) fail("no SKP Ordered Set");
      if (in_ts) begin  // the second word, whatever the LTSSM wants now
        if (w !== {{8{ts2 ? 8'h45 : 8'h4A}}, 8'h00}) fail($sformatf("TS word 2: %h", w));
        in_ts     = 1'b0;
        want_sent = 1'b1;
        tss++;
      end
      else if (k0 && w.data[15:8] == K_SKP && w.kcode[1]) begin
        skps++;
        if (since_skp < 148 - 35 - 4) fail($sformatf("the next SKP Ordered Set after %0d words", since_skp));
        since_skp = 0;
        if (s == TX_DATA) begin
          if (!f) fail("a SKP Ordered Set in place of a packet's word");
          if (w.data[31:0] !== SKP_OS || w.kcode !== 8'h0F || p.data[63:32] !== 32'd0) fail($sformatf("SKP and Idle data: %h", p));
        end
        else if (w !== {SKP_OS, SKP_OS, 8'hFF}) fail($sformatf("two SKP Ordered Sets: %h", w));
      end
      else if (s == TX_TS1 || s == TX_TS2) begin
        ts2 = (s == TX_TS2);
        if (w.kcode !== {5'd0, n.lane_pad, n.link_pad, 1'b1} || w.data !== {{2{ts2 ? 8'h45 : 8'h4A}}, 4'd0, d, 3'd0, 8'h02, 8'h00, n.lane, n.link, K_COM})
          fail($sformatf("TS word 1: %h", w));
        in_ts = 1'b1;
      end
      else if (s == TX_DATA) begin
        if (t_sync && p !== t) fail($sformatf("data %h, expected %h", p, t));
        n_pkt += int'(!f);
      end
      else begin
        if (t_sync && p !== '0) fail($sformatf("Idle data: %h", p));
        want_sent = 1'b1;
      end
      if (sent !== want_sent) fail($sformatf("sent %b", sent));
    end
  end

  initial begin
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("words=%d", words)) words = 300_000;
    repeat (4) @(negedge clk);
    rst_n = 1'b1;
    repeat (words) @(posedge clk);
    $display("tb_mac: seed %0d, %0d words; RX: %0d Ordered Sets, %0d of them TSs, %0d EIOS, %0d SKP, %0d Idle; TX: %0d TSs, %0d packet words, %0d SKP",
             seed, words, n_os, n_ts, n_eios, n_skp, n_idle, tss, n_pkt, skps);
    if (n_ts < words / 100 || n_eios < words / 1000 || n_idle < words / 100 || n_pkt < words / 100) fail("too little of it was tried");
    if (errors == 0) $display("TEST PASSED");
    else $display("TEST FAILED");
    $finish;
  end

endmodule : tb_mac

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
