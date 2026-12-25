// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_pipe: pipe_top with a SerDes that answers as told:
//     - PhyStatus out of reset, and one pulse for each request (PIPE 7.1, 8.2, 8.3.1, 8.7)
//     - receiver detection: found, nobody, the last DONE still there, no answer (#53)
//     - electrical idle before P1, none after P0; in P0 and on the way to P1 after the
//       SerDes' latency (5 clocks in, 4 out), so the words given before it go out
//     - RxValid: 8 clocks of symbol lock; an elastic buffer that is reset once, or again
//       and again (#52)
//     - every word both ways, EDB for a symbol that did not decode, RxStatus; RX as the
//       SerDes gives it, just after the rising edge, and the MAC takes it at the next
//       one: pipe_top's falling-edge flops add no latency
//     - the receiver kept listening: the EQA reset 8 us after the signal comes, once,
//       again only after 2 us of electrical idle, none with symbol lock by then; COM
//       looked for again after 4 words with errors in 16 clocks, not after fewer; the
//       CDR reset every 131 us with a signal and no symbol lock
//==========================================================================

module tb_pipe
  import pipe_pkg::*;
  import rnd_pkg::*;
;

  logic clk = 1'b0;
  always #16ns clk = ~clk;

  pipe_if pipe ();
  serdes_tx_t tx;
  serdes_rx_t rx = '0;
  logic tx_reset_done = 1'b0, present = 1'b1, aligned = 1'b0, rx_align, elec_idle = 1'b1, buf_err = 1'b0, buf_reset;
  logic done = 1'b0;
  logic eqa_reset, cdr_reset;

  pipe_top dut (
      .pipe(pipe), .clk(clk), .tx_reset_done(tx_reset_done), .tx(tx), .rx_detect_done(done), .rx_present(present),
      .rx(rx), .rx_aligned(aligned), .rx_align(rx_align), .rx_elec_idle(elec_idle), .rx_buf_err(buf_err),
      .rx_buf_reset(buf_reset), .rx_eqa_reset(eqa_reset), .rx_cdr_reset(cdr_reset)
  );

  // the EQA and CDR resets: pulses, and the length of the last
  int n_eqa = 0, n_cdr = 0, len_eqa = 0, len_cdr = 0;
  bit eqa_q = 0, cdr_q = 0;
  always @(posedge clk) begin : resets  // from reset on: the start values are random
    if (pipe.reset_n !== 1'b1) begin
      eqa_q = 1'b0;
      cdr_q = 1'b0;
    end
    else begin
      if (eqa_reset) len_eqa = eqa_q ? len_eqa + 1 : 1;
      if (eqa_reset && !eqa_q) n_eqa++;
      if (cdr_reset) len_cdr = cdr_q ? len_cdr + 1 : 1;
      if (cdr_reset && !cdr_q) n_cdr++;
      eqa_q = eqa_reset;
      cdr_q = cdr_reset;
    end
  end

  // clocks until the next EQA (or CDR) reset starts; most + 1 if none
  task automatic wait_eqa(input string what, input int least, input int most);
    int n, n0;
    n  = 0;
    n0 = n_eqa;
    while (n_eqa == n0 && n <= most) begin
      @(negedge clk);
      n++;
    end
    if (n < least || n > most) fail($sformatf("%s: EQA reset after %0d clocks, expected %0d to %0d", what, n, least, most));
  endtask

  int errors = 0;
  task automatic fail(input string what);
    $display("[%0t] ERROR: %s", $time, what);
    errors++;
    if (errors > 20) begin
      $display("TEST FAILED");
      $finish;
    end
  endtask

  task automatic is(input string what, input int got, input int want);
    if (got != want) fail($sformatf("%s: %0d, expected %0d", what, got, want));
  endtask

  // ---- The SerDes: receiver detection, and its elastic buffer's reset ----------------------
  bit mute = 0;  // it does not answer
  initial begin : detection
    forever begin
      @(posedge tx.detect_rx);
      repeat (4) @(posedge clk);
      done <= 1'b0;  // the level of the last one stays so long
      repeat (40) @(posedge clk);
      if (!mute) done <= 1'b1;
    end
  end

  bit sick = 0;  // the buffer's reset does not help
  int n_reset = 0;
  initial begin : buffer
    forever begin
      @(posedge buf_reset);
      n_reset++;
      repeat (36) @(posedge clk);
      if (!sick) buf_err <= 1'b0;
    end
  end

  // ---- The data, word by word: TX half a clock early, RX after the rising edge -------------
  int n_words = 0;
  bit up = 0;  // in P0, PhyStatus has come
  bit noisy = 1;  // errors at random, in one word of 3; else only where 'err' says
  bit err = 0;
  always @(negedge clk) begin : drive_tx
    #1ns;
    pipe.tx     = {urnd(), urnd(), 8'(urnd())};
    pipe.tx_bad = '0;
  end

  // the SerDes' RX outputs come from its rising-edge RX_CLK_I (PCLK) flops
  always @(posedge clk) begin : drive_rx
    #1ns;
    rx.data     = {urnd(), urnd()};
    rx.kcode    = 8'(urnd());
    rx.dec_err  = (noisy && urnd() % 3 == 0) ? 8'(urnd()) : {7'd0, err};
    rx.disp_err = (noisy && urnd() % 3 == 0) ? 8'(urnd()) : 8'h00;
  end

  // so many words with an error in a row
  task automatic errs(input int n);
    repeat (n) begin
      err = 1'b1;
      @(negedge clk);
    end
    err = 1'b0;
  endtask

  // RX: 1 ns before the rising edge, what the MAC takes there is the word the SerDes
  // gave after the last one. Not in reset, nor in the clock it ends: pipe_top's
  // falling-edge flops hold 0 until a falling edge has taken a word
  bit rx_on = 0;
  always @(negedge clk) begin : check_rx
    automatic pipe_data_t  want;
    automatic pipe_flags_t want_k;
    #15ns;
    want   = rx.data;
    want_k = rx.kcode | rx.dec_err;  // EDB is a K symbol
    for (int b = 0; b < 8; b++) if (rx.dec_err[b]) want[8*b+:8] = 8'hFE;
    if (rx_on && (pipe.rx.data !== want || pipe.rx.kcode !== want_k)) fail("a received word");
    if (rx_on && up) begin
      if (pipe.rx_status !== ((rx.dec_err != 0) ? DECODE_ERR : (rx.disp_err != 0) ? DISP_ERR : RX_OK)) fail("RxStatus");
      n_words++;
    end
    rx_on = pipe.reset_n;
  end

  // TX: half a clock after it is given, the word goes to the SerDes
  always @(negedge clk) begin : check_tx
    automatic pipe_sym_t was = pipe.tx;
    #500ps;
    if (pipe.reset_n && tx.sym !== was) fail("a word to send");
  end

  // ---- The MAC's side ------------------------------------------------------------------------
  int pulses = 0;
  always @(posedge clk) if (pipe.phy_status) pulses++;

  task automatic clocks(input int n);
    repeat (n) @(negedge clk);
  endtask

  task automatic wait_status(input string what, input int least, input int most);
    int n;
    n = 0;
    while (!pipe.phy_status && n <= most) begin
      @(negedge clk);
      n++;
    end
    if (n < least || n > most) fail($sformatf("%s: PhyStatus after %0d clocks, expected %0d to %0d", what, n, least, most));
  endtask

  task automatic detect(input string what, input rx_status_e want, input int least, input int most);
    pulses            = 0;
    pipe.tx_detect_rx = 1'b1;
    wait_status(what, least, most);
    is({what, ", RxStatus"}, int'(pipe.rx_status), int'(want));
    clocks(5);
    is({what, ", asked once"}, int'(tx.detect_rx), 0);
    pipe.tx_detect_rx = 1'b0;
    clocks(5);
    is({what, ", one pulse"}, pulses, 1);
  endtask

  task automatic to_p0();
    pulses            = 0;
    pipe.power_down   = P0;
    wait_status("to P0", 1, 2);
    up                = 1;
    pipe.tx_elec_idle = 1'b0;
    clocks(3);
    is("out of electrical idle with the first word, not before", int'(tx.elec_idle), 1);
    clocks(3);
    is("to P0, one pulse", pulses, 1);
    is("out of electrical idle", int'(tx.elec_idle), 0);
  endtask

  // electrical idle in P0 after the SerDes' latency: the words given before it go out
  task automatic idle_p0();
    pipe.tx_elec_idle = 1'b1;
    clocks(5);
    is("in P0, the last words out before electrical idle", int'(tx.elec_idle), 0);
    clocks(2);
    is("in P0, electrical idle", int'(tx.elec_idle), 1);
    pipe.tx_elec_idle = 1'b0;
    clocks(3);
    is("in P0, out of electrical idle with the first word, not before", int'(tx.elec_idle), 1);
    clocks(3);
    is("in P0, out of electrical idle", int'(tx.elec_idle), 0);
  endtask

  task automatic to_p1();
    pulses            = 0;
    up                = 0;
    pipe.power_down   = P1;
    pipe.tx_elec_idle = 1'b1;
    clocks(1);
    is("no PhyStatus yet", int'(pipe.phy_status), 0);
    clocks(3);
    is("to P1, the last words out first", int'(tx.elec_idle), 0);
    wait_status("to P1", 1, 4);
    is("to P1, electrical idle first", int'(tx.elec_idle), 1);
    clocks(5);
    is("to P1, one pulse", pulses, 1);
  endtask

  // until RxValid is there: so many clocks
  task automatic wait_valid(input string what, input int least, input int most);
    int n;
    n = 0;
    while (!pipe.rx_valid && n <= most) begin
      @(negedge clk);
      n++;
    end
    if (n < least || n > most) fail($sformatf("%s: RxValid after %0d clocks, expected %0d to %0d", what, n, least, most));
  endtask

  initial begin
    pipe.reset_n      = 1'b0;
    pipe.power_down   = P1;
    pipe.tx_detect_rx = 1'b0;
    pipe.tx_elec_idle = 1'b1;
    pipe.rx_polarity  = 1'b0;
    clocks(5);
    pipe.reset_n = 1'b1;
    clocks(50);
    is("PhyStatus in reset", int'(pipe.phy_status), 1);
    is("electrical idle in reset", int'(tx.elec_idle), 1);
    tx_reset_done = 1'b1;
    clocks(3);
    is("PhyStatus, the SerDes ready", int'(pipe.phy_status), 0);

    // receiver detection (PIPE 7.1, 8.7)
    detect("found", RX_DETECTED, 40, 60);
    detect("again: not the old DONE", RX_DETECTED, 40, 60);
    present = 1'b0;
    detect("nobody there", RX_OK, 40, 60);
    mute = 1'b1;  // a SerDes that does not answer (#53)
    detect("no answer: found", RX_DETECTED, 1000, 1030);
    mute    = 1'b0;
    present = 1'b1;
    detect("it answers again", RX_DETECTED, 40, 60);

    // power states
    for (int i = 0; i < 3; i++) begin
      to_p0();
      clocks(10);
      idle_p0();
      to_p1();
    end
    is("no look for COM in P1", int'(rx_align), 0);

    // symbol lock: errors only where wanted from here on
    noisy = 0;
    to_p0();
    is("looks for COM", int'(rx_align), 1);
    is("no RxValid yet", int'(pipe.rx_valid), 0);
    aligned = 1'b1;
    wait_valid("lock", 7, 9);
    is("COM found", int'(rx_align), 0);
    clocks(100);
    is("RxValid stays", int'(pipe.rx_valid), 1);
    aligned = 1'b0;
    clocks(2);
    is("lock lost", int'(pipe.rx_valid), 0);
    is("looks for COM again", int'(rx_align), 1);
    clocks(100);
    aligned = 1'b1;
    wait_valid("lock again", 7, 9);

    // the elastic buffer (#52)
    n_reset = 0;
    buf_err = 1'b1;
    clocks(2);
    is("no RxValid with a bad buffer", int'(pipe.rx_valid), 0);
    wait_valid("the buffer reset once", 45, 62);  // under the 64 clocks the LTSSM waits
    is("resets", n_reset, 1);
    clocks(200);
    is("no more", n_reset, 1);
    sick    = 1'b1;
    buf_err = 1'b1;
    clocks(500);
    is("no RxValid with a bad buffer", int'(pipe.rx_valid), 0);
    if (n_reset < 8) fail($sformatf("only %0d resets", n_reset));
    sick = 1'b0;
    wait_valid("it helps at last", 10, 120);

    // the equaliser starts again 8 us after the signal comes (electrical idle since reset),
    // without symbol lock by then
    is("no EQA reset without a signal", n_eqa, 0);
    aligned   = 1'b0;
    elec_idle = 1'b0;
    wait_eqa("the signal comes", 255, 265);
    clocks(20);
    is("EQA reset, 8 clocks", len_eqa, 8);
    aligned = 1'b1;
    clocks(1000);
    is("EQA reset once", n_eqa, 1);
    elec_idle = 1'b1;
    clocks(20);
    elec_idle = 1'b0;
    clocks(400);
    is("no EQA reset after a short idle", n_eqa, 1);
    elec_idle = 1'b1;
    aligned   = 1'b0;
    clocks(100);
    elec_idle = 1'b0;
    wait_eqa("after a long idle", 255, 265);
    clocks(20);
    aligned = 1'b1;
    // symbol lock back within the 8 us: no EQA reset, it would drop the lock
    elec_idle = 1'b1;
    aligned   = 1'b0;
    clocks(100);
    elec_idle = 1'b0;
    clocks(200);
    aligned = 1'b1;
    clocks(400);
    is("no EQA reset with symbol lock", n_eqa, 2);

    // COM looked for again after an error burst, for 1024 clocks
    is("aligned: no look for COM", int'(rx_align), 0);
    errs(3);
    clocks(40);
    is("3 errors: no look for COM", int'(rx_align), 0);
    for (int i = 0; i < 6; i++) begin
      errs(1);
      clocks(15);
    end
    is("errors apart: no look for COM", int'(rx_align), 0);
    errs(8);
    clocks(3);
    is("an error burst: looks for COM", int'(rx_align), 1);
    clocks(1000);
    is("still looks", int'(rx_align), 1);
    clocks(40);
    is("for 1024 clocks", int'(rx_align), 0);

    // a signal and no symbol lock: the CDR reset every 4096 clocks, 8 long
    aligned = 1'b0;
    clocks(4000);
    is("no CDR reset yet", n_cdr, 0);
    clocks(120);
    is("a CDR reset", n_cdr, 1);
    is("CDR reset, 8 clocks", len_cdr, 8);
    clocks(4096);
    is("and again", n_cdr, 2);
    aligned = 1'b1;
    clocks(5000);
    is("none with symbol lock", n_cdr, 2);
    elec_idle = 1'b1;
    aligned   = 1'b0;
    clocks(5000);
    is("none without a signal", n_cdr, 2);
    aligned = 1'b1;
    to_p1();
    clocks(200);
    is("words seen", int'(n_words > 500), 1);

    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_pipe

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
