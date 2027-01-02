// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_ltssm: the LTSSM on its own, each rule of PCIe 2.1, 4.2.6 it follows, with
//   one Ordered Set less and one clock less than it takes, and then with enough:
//     1. what waits for the PHY's PhyStatus (#12), its answers late or none
//     2. Polling and Configuration: the counts in a row, received and sent, the
//        numbers, the Ordered Sets that start a count over, the ways back
//     3. every state's timeout, to the clock
//     4. Disable Scrambling (#10), polarity, LinkUp
//     5. L0 to Recovery: the host's TSs, the DLL's order, RxValid low for 2 us, no SKP
//        Ordered Set for 128 us (#48)
//     6. Recovery, and where its timeouts go (#34, #46)
//     7. Extended Synch: 1024 TS1 sent in Recovery.RcvrLock
//     8. Disabled: two TS1 with Disable Link, from Configuration and Recovery.Idle;
//        16 to 32 TS1, an EIOS, idle; Detect on idle exit after the host's EIOS,
//        or 2 ms after entry without one; TS1 first also with the Idle data sent
//     9. Hot Reset: TS1 while the host's come, 2 ms, an EIOS, Detect; TS1 first
//        also when it starts on Recovery.Idle's timeout
//==========================================================================

module tb_ltssm
  import pipe_pkg::*;
  import mac_pkg::*;
;

  localparam int DETECT_US = 100;  // 12 ms in the design

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #16ns clk = ~clk;

  logic phy_status = 1'b1, elec_idle = 1'b1, rx_valid = 1'b1;
  rx_status_e   rx_status = RX_OK;
  power_state_e power;
  logic tx_det, tx_idle, polarity;
  rx_os_t os = '0;
  logic idle = 1'b0, skp = 1'b0, pkt_en, dis_scr, sent = 1'b0, eios_sent = 1'b0, retrain = 1'b0, ext_synch = 1'b0, link_up;
  tx_sel_e      sel;
  ts_num_t      num;
  ltssm_state_e st;
  int errors = 0;

  ltssm #(
      .DETECT_TIMEOUT_US (DETECT_US)
  ) dut (
      .clk(clk), .rst_n(rst_n), .phy_status(phy_status), .rx_status(rx_status), .rx_elec_idle(elec_idle),
      .rx_valid(rx_valid), .power_down(power), .tx_detect_rx(tx_det), .tx_elec_idle(tx_idle), .rx_polarity(polarity),
      .os(os), .idle(idle), .skp(skp), .pkt_en(pkt_en), .tx_sel(sel), .tx_num(num), .dis_scr(dis_scr), .sent(sent),
      .eios_sent(eios_sent), .retrain(retrain), .ext_synch(ext_synch), .state(st), .link_up(link_up)
  );

  // mac_tx: an EIOS word a clock
  always @(posedge clk) eios_sent <= (sel == TX_EIOS);

  // mac_tx: a TS takes two clocks, a word of Idle data one
  logic half = 1'b0, sending = 1'b1;
  int   n_sent = 0;  // since the test set it to 0
  int   n_ts1 = 0;  // ... the TS1 of them on the line, out of electrical idle
  always @(posedge clk) begin
    half <= ((sel == TX_TS1) || (sel == TX_TS2)) & ~half;
    sent <= sending & (half | (sel == TX_IDLE));
    if (sent) n_sent++;
    if (sending && half && (sel == TX_TS1) && !tx_idle) n_ts1++;
  end

  // PIPE 7.1, 8.7: TxDetectRx is low in the clock before the power state changes,
  // and high only in P1
  logic         det_q = 1'b0;
  power_state_e power_q = P1;
  always @(posedge clk) begin
    det_q   <= tx_det;
    power_q <= power;
    if (rst_n && ((power != power_q) && det_q || (power == P0) && tx_det)) begin
      $display("ERROR: PowerDown changes with TxDetectRx high in the clock before, or detection in P0");
      errors++;
    end
  end

  task automatic fail(input string what);
    $display("[%0t] ERROR: %s", $time, what);
    errors++;
    if (errors > 20) begin
      $display("TEST FAILED");
      $finish;
    end
  endtask

  task automatic is_st(input string what, input ltssm_state_e want);
    if (st != want) fail($sformatf("%s: %s, expected %s", what, st.name(), want.name()));
  endtask

  task automatic is_1(input string what, input logic got, input logic want);
    if (got !== want) fail($sformatf("%s: %b, expected %b", what, got, want));
  endtask

  task automatic is_num(input string what, input logic [7:0] link, input logic [7:0] lane);
    if (num !== {link == K_PAD, lane == K_PAD, link, lane})
      fail($sformatf("%s: we send link %h lane %h, expected %h %h", what, num.link, num.lane, link, lane));
  endtask

  task automatic clocks(input int n);
    repeat (n) @(negedge clk);
  endtask

  // An Ordered Set from the host: TS1 (1), TS2 (2), inverted (-1), another (0).
  // dis: Disable Scrambling, dl: Disable Link, hr: Hot Reset
  function automatic rx_os_t ts_os(input int ts, input logic [7:0] link, input logic [7:0] lane, input logic dis = 1'b0,
                                   input logic dl = 1'b0, input logic hr = 1'b0);
    rx_os_t o;
    o          = '{default: '0};
    o.valid    = 1'b1;
    o.ts1      = (ts == 1);
    o.ts2      = (ts == 2);
    o.inv      = (ts == -1);
    o.dis_link = dl;
    o.hot_reset = hr;
    o.dis_scr  = dis;
    o.link     = link;
    o.lane     = lane;
    return o;
  endfunction

  // n Ordered Sets from the host, one every two clocks
  task automatic put(input int n, input int ts, input logic [7:0] link, input logic [7:0] lane, input logic dis = 1'b0,
                     input logic dl = 1'b0, input logic hr = 1'b0);
    repeat (n) begin
      os = ts_os(ts, link, lane, dis, dl, hr);
      @(negedge clk);
      os.valid = 1'b0;
      os.ts1   = 1'b0;
      os.ts2   = 1'b0;
      os.inv   = 1'b0;
      @(negedge clk);
    end
  endtask

  task automatic pulse_phy(input rx_status_e s);
    phy_status = 1'b1;
    rx_status  = s;
    @(negedge clk);
    phy_status = 1'b0;
    rx_status  = RX_OK;
  endtask

  // until the state is there: how many clocks
  task automatic wait_st(input string what, input ltssm_state_e want, input int least, input int most);
    int n;
    n = 0;
    while (st != want && n <= most) begin
      @(negedge clk);
      n++;
    end
    is_st(what, want);
    if (n < least) fail($sformatf("%s: after %0d clocks, at least %0d expected", what, n, least));
  endtask

  // a state's timeout, from the first clock in it on (which the caller has just seen)
  task automatic out(input string what, input ltssm_state_e want, input int us);
    ltssm_state_e was;
    int n;
    was = st;
    n   = 0;
    while (st == was && n < us * 1000 / 32 + 10) begin
      @(negedge clk);
      n++;
    end
    is_st({what, ", timeout"}, want);
    if (n < us * 1000 / 32 || n > us * 1000 / 32 + 3) fail($sformatf("%s: timeout after %0d clocks of %0d", what, n, us * 1000 / 32));
  endtask

  //---- up to a state, the shortest way ----
  task automatic to_poll();
    elec_idle = 1'b0;
    if (power != P1 || st != DETECT_QUIET) fail("to_poll: not in Detect");
    pulse_phy(RX_OK);  // in P1, if it was not
    wait_st("detection", DETECT_ACTIVE, 0, 100);
    clocks(3);
    pulse_phy(RX_DETECTED);
    clocks(3);
    pulse_phy(RX_OK);
    wait_st("P0", POLLING_ACTIVE, 0, 3);
  endtask

  task automatic to_config();
    to_poll();
    clocks(2060);
    put(8, 1, K_PAD, K_PAD);
    wait_st("to Polling.Configuration", POLLING_CONFIG, 0, 2);
    clocks(2);
    put(8, 2, K_PAD, K_PAD);
    wait_st("to Configuration", CONFIG_LINKWIDTH_START, 0, 60);
  endtask

  task automatic to_complete(input logic [7:0] link, input logic [7:0] lane);
    clocks(2);
    put(2, 1, link, K_PAD);
    wait_st("to Linkwidth.Accept", CONFIG_LINKWIDTH_ACCEPT, 0, 2);
    clocks(2);
    put(2, 1, link, lane);
    wait_st("to Lanenum.Accept", CONFIG_LANENUM_ACCEPT, 0, 2);
    clocks(2);
    put(2, 2, link, lane);
    wait_st("to Complete", CONFIG_COMPLETE, 0, 2);
  endtask

  task automatic go_idle();
    @(negedge clk);
    idle = 1'b1;
    @(negedge clk);
    idle = 1'b0;
  endtask

  task automatic host_eios();
    os       = '0;
    os.eios  = 1'b1;
    os.valid = 1'b1;
    @(negedge clk);
    os = '0;
  endtask

  // until we send this: at most so many clocks
  task automatic wait_sel(input string what, input tx_sel_e want, input int most);
    int n;
    n = 0;
    while (sel != want && n <= most) begin
      @(negedge clk);
      n++;
    end
    if (sel != want) fail($sformatf("%s: we send %s, expected %s", what, sel.name(), want.name()));
  endtask

  task automatic to_l0(input logic [7:0] link = 8'h12, input logic [7:0] lane = 8'h00);
    to_config();
    to_complete(link, lane);
    clocks(2);
    put(8, 2, link, lane);
    wait_st("to Configuration.Idle", CONFIG_IDLE, 0, 60);
    clocks(2);
    go_idle();
    wait_st("to L0", L0, 2, 8);
    clocks(2);
  endtask

  task automatic to_rlock();
    clocks(1);
    retrain = 1'b1;
    clocks(1);
    is_st("retrain", RECOVERY_RCVRLOCK);
    retrain = 1'b0;
  endtask

  // from Detect to Recovery.Idle, through L0 and a new Configuration
  task automatic to_ridle();
    reset();
    to_l0();
    to_rlock();
    clocks(2);
    put(8, 1, 8'h12, 8'h00);
    clocks(60);
    put(8, 2, 8'h12, 8'h00);
    wait_st("to Recovery.Idle", RECOVERY_IDLE, 0, 60);
    clocks(2);
  endtask

  // back to Detect, for the next test
  task automatic reset();
    rst_n      = 1'b0;
    phy_status = 1'b1;
    os         = '0;
    sending    = 1'b1;
    clocks(3);
    rst_n = 1'b1;
    clocks(3);
    phy_status = 1'b0;
    clocks(1);
  endtask

  initial begin
    //---- 1. the PHY ----
    clocks(4);
    rst_n     = 1'b1;
    elec_idle = 1'b0;
    clocks(300);
    is_st("PhyStatus high from reset on", DETECT_QUIET);
    phy_status = 1'b0;
    wait_st("the PHY ready", DETECT_ACTIVE, 1, 3);
    is_1("detection asked", tx_det, 1'b1);
    is_1("electrical idle", tx_idle, 1'b1);
    out("a PHY that never answers", DETECT_QUIET, DETECT_US);
    is_1("no detection", tx_det, 1'b0);
    wait_st("asked again, after 2 us", DETECT_ACTIVE, 63, 66);
    rx_status = RX_DETECTED;
    clocks(3);
    is_st("RxStatus alone", DETECT_ACTIVE);
    pulse_phy(RX_OK);
    is_st("not found", DETECT_QUIET);
    elec_idle = 1'b1;
    out("Detect.Quiet, the line idle", DETECT_ACTIVE, DETECT_US);
    clocks(3);
    pulse_phy(RX_DETECTED);
    is_st("found", POLLING_P0);
    is_1("power, a clock later", power == P0, 1'b0);
    clocks(1);
    is_1("power", power == P0, 1'b1);
    clocks(100);
    is_st("not in P0 yet", POLLING_P0);
    is_1("electrical idle", tx_idle, 1'b1);
    pulse_phy(RX_OK);
    clocks(1);
    is_st("in P0", POLLING_ACTIVE);
    is_1("out of electrical idle", tx_idle, 1'b0);
    out("Polling.Active", DETECT_QUIET, 24_000);
    clocks(200);
    is_st("not in P1 yet", DETECT_QUIET);
    elec_idle = 1'b0;
    clocks(5);
    is_st("not in P1 yet", DETECT_QUIET);
    pulse_phy(RX_OK);  // RxStatus 000 with it: no detection's result
    wait_st("in P1", DETECT_ACTIVE, 0, 2);
    clocks(3);
    pulse_phy(RX_DETECTED);
    out("the PHY never in P0", DETECT_QUIET, 2_000);

    //---- 2. Polling ----
    reset();
    to_poll();
    clocks(1);
    n_sent = 0;
    is_1("TS1", sel == TX_TS1, 1'b1);
    is_num("Polling", K_PAD, K_PAD);
    put(20, 1, K_PAD, K_PAD);
    while (n_sent < 1023) clocks(1);
    clocks(1);
    is_st("1023 TS1 sent", POLLING_ACTIVE);
    wait_st("1024", POLLING_CONFIG, 0, 4);
    is_1("TS2", sel == TX_TS2, 1'b1);
    is_num("Polling.Configuration", K_PAD, K_PAD);
    clocks(40);
    n_sent = 0;
    put(7, 2, K_PAD, K_PAD);
    put(1, 1, K_PAD, K_PAD);  // another kind: from the start
    put(7, 2, K_PAD, K_PAD);
    put(1, 2, 8'h01, K_PAD);  // a number in it
    put(7, 2, K_PAD, K_PAD);
    put(1, 0, K_PAD, K_PAD);  // none at all
    put(7, 2, K_PAD, K_PAD);
    rx_valid = 1'b0;  // no symbol lock
    clocks(1);
    rx_valid = 1'b1;
    put(7, 2, K_PAD, K_PAD);
    clocks(60);
    is_st("never eight in a row", POLLING_CONFIG);
    put(1, 2, K_PAD, K_PAD);
    is_st("eight TS2", CONFIG_LINKWIDTH_START);

    reset();  // 16 TS2 sent after the first one came
    to_poll();
    clocks(2);
    put(7, 1, K_PAD, K_PAD);
    put(1, 2, K_PAD, K_PAD);  // TS1 and TS2 both count here
    clocks(2060);
    is_st("Polling.Active, TS1 and TS2", POLLING_CONFIG);
    clocks(100);
    sending = 1'b0;
    clocks(4);
    put(8, 2, K_PAD, K_PAD);
    n_sent  = 0;
    sending = 1'b1;
    while (n_sent < 16) clocks(1);
    clocks(1);
    is_st("16 TS2 sent", POLLING_CONFIG);
    wait_st("17", CONFIG_LINKWIDTH_START, 0, 4);

    //---- Configuration ----
    is_1("TS1", sel == TX_TS1, 1'b1);
    is_num("Linkwidth.Start", K_PAD, K_PAD);
    clocks(2);
    put(5, 1, K_PAD, K_PAD);
    put(5, 1, 8'h33, 8'h00);  // a host in Recovery sends both
    put(1, 1, 8'h33, K_PAD);
    put(1, 1, 8'h34, K_PAD);  // another number
    put(1, 2, 8'h34, K_PAD);  // TS2
    put(1, 1, 8'h34, K_PAD);
    is_st("no two alike in a row", CONFIG_LINKWIDTH_START);
    put(1, 1, 8'h34, K_PAD);
    is_st("two", CONFIG_LINKWIDTH_ACCEPT);
    is_num("Linkwidth.Accept", 8'h34, K_PAD);
    clocks(2);
    put(1, 1, 8'h34, 8'h05);
    put(1, 1, 8'h35, 8'h05);
    put(1, 1, 8'h34, 8'h05);
    put(1, 1, 8'h34, K_PAD);
    put(1, 1, K_PAD, K_PAD);
    put(1, 1, 8'h34, 8'h05);
    put(1, 1, K_PAD, K_PAD);
    put(1, 1, 8'h34, 8'h05);
    is_st("no two in a row", CONFIG_LINKWIDTH_ACCEPT);
    put(1, 1, 8'h34, 8'h06);  // "any non-PAD Lane number"
    is_st("two", CONFIG_LANENUM_ACCEPT);
    is_num("Lanenum.Accept", 8'h34, 8'h06);
    is_1("TS1", sel == TX_TS1, 1'b1);
    clocks(2);
    put(9, 1, 8'h34, 8'h06);
    put(1, 2, 8'h34, 8'h06);
    put(1, 2, 8'h34, 8'h07);
    put(1, 2, 8'h34, 8'h06);
    is_st("no two TS2 alike", CONFIG_LANENUM_ACCEPT);
    put(1, 2, 8'h34, 8'h06);
    is_st("two TS2", CONFIG_COMPLETE);
    is_1("TS2", sel == TX_TS2, 1'b1);
    is_num("Complete", 8'h34, 8'h06);
    clocks(60);
    put(7, 2, 8'h34, 8'h06);
    put(1, 2, 8'h34, K_PAD);
    put(7, 2, 8'h34, 8'h06);
    clocks(60);
    is_st("seven TS2", CONFIG_COMPLETE);
    put(1, 2, 8'h34, 8'h06);
    is_st("eight", CONFIG_IDLE);
    is_1("Idle data", sel == TX_IDLE, 1'b1);
    is_1("LinkUp, the first time", link_up, 1'b0);
    is_1("packets may come", pkt_en, 1'b1);
    clocks(50);
    is_st("no Idle data yet", CONFIG_IDLE);
    sending = 1'b0;
    clocks(2);
    idle = 1'b1;
    clocks(1);
    idle   = 1'b0;
    n_sent = 0;
    clocks(5);
    sending = 1'b1;
    while (n_sent < 2) clocks(1);
    clocks(1);
    is_st("16 symbols sent", CONFIG_IDLE);
    wait_st("and one word more", L0, 0, 2);
    is_1("the DLL's words", sel == TX_DATA, 1'b1);
    clocks(1);
    is_1("LinkUp", link_up, 1'b1);

    //---- the ways back from Configuration ----
    reset();
    to_config();
    clocks(2);
    put(2, 1, 8'h01, K_PAD);
    clocks(2);
    put(1, 1, K_PAD, K_PAD);
    is_st("one TS1 with PAD, PAD", CONFIG_LINKWIDTH_ACCEPT);
    put(1, 1, K_PAD, K_PAD);
    is_st("two", DETECT_QUIET);
    reset();
    to_config();
    clocks(2);
    put(2, 1, 8'h01, K_PAD);
    clocks(2);
    put(2, 1, 8'h01, 8'h00);
    clocks(2);
    put(1, 1, K_PAD, K_PAD);
    put(1, 2, K_PAD, K_PAD);
    put(1, 1, K_PAD, K_PAD);
    is_st("no two TS1 with PAD, PAD", CONFIG_LANENUM_ACCEPT);
    put(1, 1, K_PAD, K_PAD);
    is_st("two", DETECT_QUIET);

    //---- 3. timeouts ----
    reset();
    to_poll();
    clocks(2060);
    put(8, 1, K_PAD, K_PAD);
    reset();
    to_poll();
    put(9, 1, K_PAD, K_PAD);
    wait_st("to Polling.Configuration", POLLING_CONFIG, 0, 2100);
    out("Polling.Configuration", DETECT_QUIET, 48_000);
    reset();
    to_config();
    out("Linkwidth.Start", DETECT_QUIET, 24_000);
    reset();
    to_config();
    clocks(2);
    put(1, 1, 8'h01, K_PAD);
    os = ts_os(1, 8'h01, K_PAD);
    clocks(1);
    os = '0;
    wait_st("to Linkwidth.Accept", CONFIG_LINKWIDTH_ACCEPT, 0, 2);
    out("Linkwidth.Accept", DETECT_QUIET, 2_000);
    reset();
    to_config();
    clocks(2);
    put(2, 1, 8'h01, K_PAD);
    clocks(2);
    put(1, 1, 8'h01, 8'h00);
    os = ts_os(1, 8'h01, 8'h00);
    clocks(1);
    os = '0;
    wait_st("to Lanenum.Accept", CONFIG_LANENUM_ACCEPT, 0, 2);
    out("Lanenum.Accept", DETECT_QUIET, 2_000);
    reset();
    to_config();
    to_complete(8'h01, 8'h00);
    clocks(62_500 - 10);
    is_st("Complete", CONFIG_COMPLETE);
    clocks(15);
    is_st("Complete, timeout", DETECT_QUIET);

    //---- 4. Disable Scrambling, polarity ----
    reset();
    to_config();
    is_1("scrambling on", dis_scr, 1'b0);
    to_complete(8'h01, 8'h00);
    clocks(2);
    put(1, 2, 8'h01, 8'h00, 1'b1);
    put(1, 2, 8'h01, 8'h00, 1'b0);
    put(1, 2, 8'h01, 8'h00, 1'b1);
    is_1("no two in a row", dis_scr, 1'b0);
    put(1, 2, 8'h01, 8'h00, 1'b1);
    is_1("two in a row", dis_scr, 1'b1);
    put(6, 2, 8'h01, 8'h00, 1'b0);
    wait_st("to Configuration.Idle", CONFIG_IDLE, 0, 60);
    clocks(2);
    go_idle();
    wait_st("to L0", L0, 0, 8);
    is_1("held", dis_scr, 1'b1);
    to_rlock();
    clocks(2);
    put(8, 1, 8'h01, 8'h00);
    wait_st("to RcvrCfg", RECOVERY_RCVRCFG, 0, 2);
    clocks(2);
    is_1("held in Recovery", dis_scr, 1'b1);
    put(8, 1, K_PAD, K_PAD);
    wait_st("to Configuration", CONFIG_LINKWIDTH_START, 0, 60);
    clocks(1);
    is_1("off in a new Configuration", dis_scr, 1'b0);

    reset();
    is_1("polarity", polarity, 1'b0);
    to_poll();
    put(1, 1, K_PAD, K_PAD);
    is_1("polarity", polarity, 1'b0);
    put(1, -1, K_PAD, K_PAD);
    is_1("inverted", polarity, 1'b1);
    // ... held through Configuration, cleared in Detect (U3)
    clocks(2060);
    put(8, 1, K_PAD, K_PAD);
    wait_st("to Polling.Configuration", POLLING_CONFIG, 0, 2);
    clocks(2);
    put(8, 2, K_PAD, K_PAD);
    wait_st("to Configuration", CONFIG_LINKWIDTH_START, 0, 60);
    to_complete(8'h01, 8'h00);
    is_1("inverted in Configuration", polarity, 1'b1);
    clocks(62_500 + 10);
    is_st("Complete, timeout", DETECT_QUIET);
    is_1("polarity cleared in Detect (U3)", polarity, 1'b0);
    // an inverted TS outside Polling does not invert (U3)
    reset();
    to_l0();
    to_rlock();
    put(2, -1, 8'h12, 8'h00);
    is_1("not inverted in Recovery (U3)", polarity, 1'b0);

    //---- 5. L0 ----
    reset();
    to_l0();
    clocks(2000);
    skp = 1'b1;
    clocks(1);
    skp = 1'b0;
    put(1, 1, 8'h12, 8'h00);
    put(1, 1, 8'h13, 8'h00);
    put(1, 2, 8'h12, 8'h00);
    is_st("one TS at a time", L0);
    put(1, 1, 8'h12, 8'h00);
    is_st("two", RECOVERY_RCVRLOCK);
    is_1("LinkUp", link_up, 1'b1);
    is_1("packets on their way (4.2.6.4.1, b)", pkt_en, 1'b1);
    is_num("our numbers", 8'h12, 8'h00);
    reset();
    to_l0();
    rx_valid = 1'b0;
    clocks(63);
    rx_valid = 1'b1;
    clocks(5);
    is_st("RxValid low for 63 clocks", L0);
    rx_valid = 1'b0;
    wait_st("RxValid low for 2 us", RECOVERY_RCVRLOCK, 64, 66);
    rx_valid = 1'b1;
    reset();
    to_l0();
    repeat (3) begin
      clocks(3990);
      is_st("SKP", L0);
      skp = 1'b1;
      clocks(1);
      skp = 1'b0;
    end
    wait_st("no SKP for 128 us", RECOVERY_RCVRLOCK, 3999, 4003);

    //---- 6. Recovery ----
    clocks(2);
    put(7, 1, 8'h12, 8'h00);
    put(1, 1, 8'h12, 8'h01);
    put(3, 1, 8'h12, 8'h00);
    put(4, 2, 8'h12, 8'h00);
    is_st("seven", RECOVERY_RCVRLOCK);
    put(1, 1, 8'h12, 8'h00);
    is_st("eight TS1 and TS2", RECOVERY_RCVRCFG);
    is_1("TS2", sel == TX_TS2, 1'b1);
    is_1("no packets", pkt_en, 1'b0);
    clocks(60);
    put(7, 2, 8'h12, 8'h00);
    put(1, 1, 8'h12, 8'h00);
    put(7, 2, 8'h12, 8'h00);
    clocks(50);
    is_st("seven TS2", RECOVERY_RCVRCFG);
    put(1, 2, 8'h12, 8'h00);
    is_st("eight", RECOVERY_IDLE);
    is_1("Idle data", sel == TX_IDLE, 1'b1);
    clocks(2);
    put(1, 1, 8'h12, K_PAD);
    put(1, 1, 8'h12, 8'h00);
    put(1, 1, 8'h12, K_PAD);
    is_st("no two TS1 with Lane PAD", RECOVERY_IDLE);
    go_idle();
    wait_st("Recovery over", L0, 0, 8);
    is_1("LinkUp", link_up, 1'b1);

    to_rlock();  // the host wants a new Configuration
    clocks(2);
    put(8, 1, 8'h12, 8'h00);
    clocks(60);
    put(8, 2, 8'h12, 8'h00);
    wait_st("to Recovery.Idle", RECOVERY_IDLE, 0, 60);
    clocks(2);
    put(2, 1, 8'h12, K_PAD);
    is_st("two TS1 with Lane PAD", CONFIG_LINKWIDTH_START);
    is_1("LinkUp, a Configuration from Recovery (#46)", link_up, 1'b1);
    is_num("PAD again", K_PAD, K_PAD);
    to_complete(8'h77, 8'h00);
    clocks(2);
    put(8, 2, 8'h77, 8'h00);
    wait_st("to Configuration.Idle", CONFIG_IDLE, 0, 60);
    clocks(2);
    go_idle();
    wait_st("to L0", L0, 0, 8);
    is_1("LinkUp", link_up, 1'b1);

    clocks(2);
    to_rlock();
    clocks(2);
    put(8, 2, 8'h77, 8'h00);
    is_st("to RcvrCfg", RECOVERY_RCVRCFG);
    clocks(2);
    put(7, 1, K_PAD, K_PAD);
    clocks(60);
    is_st("seven TS1 with other numbers", RECOVERY_RCVRCFG);
    put(1, 1, K_PAD, K_PAD);
    is_st("eight", CONFIG_LINKWIDTH_START);
    reset();
    to_l0();
    to_rlock();
    clocks(2);
    put(8, 1, 8'h12, 8'h00);
    clocks(2);
    sending = 1'b0;
    clocks(4);
    put(9, 1, K_PAD, K_PAD);
    clocks(10);
    is_st("eight, but no TS2 sent", RECOVERY_RCVRCFG);
    sending = 1'b1;
    wait_st("17 TS2 sent", CONFIG_LINKWIDTH_START, 30, 40);

    reset();  // the timeouts of Recovery
    to_l0();
    to_rlock();
    out("RcvrLock, no TS", DETECT_QUIET, 24_000);
    clocks(1);
    is_1("LinkUp", link_up, 1'b0);
    reset();
    to_l0();
    put(1, 1, 8'h12, 8'h00);  // one in L0 does not count
    to_rlock();
    clocks(100);
    put(3, 1, 8'h13, 8'h00);  // nor do other numbers
    wait_st("a TS in L0, others", DETECT_QUIET, 700_000, 750_010);
    reset();
    to_l0();
    to_rlock();
    clocks(100);
    put(1, 2, 8'h12, 8'h00);
    wait_st("one TS", CONFIG_LINKWIDTH_START, 700_000, 750_010);
    is_1("LinkUp", link_up, 1'b1);
    reset();
    to_l0();
    to_rlock();
    clocks(2);
    put(7, 1, 8'h12, 8'h00);
    os = ts_os(1, 8'h12, 8'h00);
    clocks(1);
    os = '0;
    wait_st("to RcvrCfg", RECOVERY_RCVRCFG, 0, 2);
    out("RcvrCfg", DETECT_QUIET, 48_000);
    reset();
    to_l0();
    to_rlock();
    for (int i = 0; i < 3; i++) begin  // Recovery.Idle's timeout: to RcvrLock once, then to Detect (#34)
      clocks(2);
      put(8, 1, 8'h12, 8'h00);
      clocks(60);
      put(7, 2, 8'h12, 8'h00);
      os = ts_os(2, 8'h12, 8'h00);
      clocks(1);
      os = '0;
      wait_st("to Recovery.Idle", RECOVERY_IDLE, 0, 60);
      if (i == 0) begin  // and through L0, which counts as a new start
        out("Recovery.Idle, the first time", RECOVERY_RCVRLOCK, 2_000);
        clocks(2);
        put(8, 1, 8'h12, 8'h00);
        clocks(60);
        put(8, 2, 8'h12, 8'h00);
        wait_st("to Recovery.Idle", RECOVERY_IDLE, 0, 60);
        clocks(2);
        go_idle();
        wait_st("to L0", L0, 0, 8);
        to_rlock();
      end
      else if (i == 1) out("Recovery.Idle, after L0", RECOVERY_RCVRLOCK, 2_000);
      else out("Recovery.Idle, the second", DETECT_QUIET, 2_000);
    end

    //---- 7. Extended Synch ----
    reset();
    to_l0();
    ext_synch = 1'b1;
    to_rlock();
    n_sent = 0;
    clocks(2);
    put(8, 1, 8'h12, 8'h00);
    is_st("eight TS1, Extended Synch", RECOVERY_RCVRLOCK);
    is_1("TS1", sel == TX_TS1, 1'b1);
    wait_st("1024 TS1 sent", RECOVERY_RCVRCFG, 1900, 2100);
    if (n_sent < 1024) fail($sformatf("Extended Synch: %0d TS1 sent, at least 1024", n_sent));
    ext_synch = 1'b0;

    //---- 8. Disabled (4.2.6.9) ----
    // The host's EIOS came: Detect on electrical idle exit, no timeout
    reset();
    to_config();
    clocks(2);
    put(1, 1, K_PAD, K_PAD, 1'b0, 1'b1);
    put(1, 1, 8'h01, K_PAD);
    put(1, 1, K_PAD, K_PAD, 1'b0, 1'b1);
    is_st("no two TS1 with Disable Link in a row", CONFIG_LINKWIDTH_START);
    put(1, 1, K_PAD, K_PAD, 1'b0, 1'b1);
    is_st("two", DISABLED);
    is_1("LinkUp", link_up, 1'b0);
    is_1("TS1 with Disable Link", (sel == TX_TS1) && num.dis_link, 1'b1);
    n_sent = 0;
    wait_sel("TS1 sent", TX_EIOS, 1000);
    if (n_sent < 16 || n_sent > 32) fail($sformatf("Disabled: %0d TS1 sent, 16 to 32 expected", n_sent));
    wait_sel("then an EIOS", TX_IDLE, 3);
    clocks(1);
    is_1("electrical idle", tx_idle, 1'b1);
    host_eios();  // the line stays out of electrical idle: no exit yet
    clocks(62_500 + 100);
    is_st("the host's EIOS: no timeout", DISABLED);
    elec_idle = 1'b1;
    clocks(10);
    is_st("idle", DISABLED);
    elec_idle = 1'b0;
    wait_st("electrical idle exit", DETECT_QUIET, 0, 3);

    // No EIOS from the host: Detect after 2 ms, idle line or not
    reset();
    to_config();
    clocks(2);
    put(2, 1, K_PAD, K_PAD, 1'b0, 1'b1);
    out("Disabled, no EIOS received", DETECT_QUIET, 2_000);

    // From Recovery.Idle (4.2.6.4.4)
    reset();
    to_l0();
    to_rlock();
    clocks(2);
    put(8, 1, 8'h12, 8'h00);
    clocks(60);
    put(8, 2, 8'h12, 8'h00);
    wait_st("to Recovery.Idle", RECOVERY_IDLE, 0, 60);
    clocks(2);
    put(2, 1, 8'h12, 8'h00, 1'b0, 1'b1);
    is_st("Recovery.Idle, two TS1 with Disable Link", DISABLED);
    clocks(1);
    is_1("LinkUp ends", link_up, 1'b0);

    // From Recovery.Idle with its Idle data sent: to_send is 0 as Disabled
    // starts, and the TS1 with Disable Link still go out before the EIOS
    to_ridle();
    put(1, 1, 8'h12, K_PAD);  // one TS1 with Lane PAD: seen, no got_bad
    clocks(8);  // the Idle data go out
    is_st("Recovery.Idle, its Idle data sent", RECOVERY_IDLE);
    if (dut.to_send != '0) fail("Recovery.Idle: Idle data still to send");
    n_ts1 = 0;
    put(2, 1, 8'h12, 8'h00, 1'b0, 1'b1);
    is_st("Recovery.Idle, Idle data sent, two TS1 with Disable Link", DISABLED);
    wait_sel("TS1 with Disable Link, Idle data sent", TX_EIOS, 1000);
    if (n_ts1 < 16 || n_ts1 > 32) fail($sformatf("Disabled after Idle data: %0d TS1 on the line, 16 to 32 expected", n_ts1));

    //---- 9. Hot Reset (4.2.6.11) ----
    // From Recovery.Idle: TS1 with Hot Reset while the host's come, then 2 ms,
    // an EIOS, Detect
    to_ridle();
    n_ts1 = 0;
    put(2, 1, 8'h12, 8'h00, 1'b0, 1'b0, 1'b1);
    is_st("Recovery.Idle, two TS1 with Hot Reset", HOT_RESET);
    is_1("TS1 with Hot Reset", (sel == TX_TS1) && num.hot_reset, 1'b1);
    is_1("LinkUp ends", link_up, 1'b0);
    put(20, 1, 8'h12, 8'h00, 1'b0, 1'b0, 1'b1);  // the host's go on: 2 ms from the last
    begin : hr_eios
      int n;
      n = 0;
      while (sel != TX_EIOS && n <= 62_500 + 10) begin
        @(negedge clk);
        n++;
      end
      if (n < 62_500 - 4 || n > 62_500 + 4) fail($sformatf("Hot Reset: EIOS %0d clocks after the host's last TS1, 62500 expected", n));
    end : hr_eios
    if (n_ts1 < 20) fail($sformatf("Hot Reset: %0d TS1 on the line", n_ts1));
    wait_sel("then electrical idle", TX_IDLE, 3);
    wait_st("Hot Reset over", DETECT_QUIET, 0, 3);

    // The host's second TS1 with Hot Reset on the clock Recovery.Idle times
    // out: the timer holds Recovery.Idle's timeout as Hot Reset starts
    to_ridle();
    put(1, 1, 8'h12, 8'h00, 1'b0, 1'b0, 1'b1);
    while (!dut.timeout) @(negedge clk);
    n_ts1 = 0;
    os = ts_os(1, 8'h12, 8'h00, 1'b0, 1'b0, 1'b1);
    @(negedge clk);
    os = '0;
    is_st("Hot Reset on Recovery.Idle's timeout", HOT_RESET);
    is_1("TS1 first, not an EIOS", sel == TX_TS1, 1'b1);
    wait_sel("Hot Reset from the timeout clock: TS1, then an EIOS", TX_EIOS, 62_500 + 10);
    if (n_ts1 == 0) fail("Hot Reset from the timeout clock: no TS1 on the line");
    wait_st("Hot Reset from the timeout clock over", DETECT_QUIET, 0, 4);

    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_ltssm

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
