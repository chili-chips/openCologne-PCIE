// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//     tb_hw_pio: hw_pio (PIO in hardware, here on BAR2) between a model of the
//     TL and the real trn_bridge, with a reference memory and a user model on
//     its soc_if:
//
//       TL model --rx_tl--> hw_pio --rx_br--> trn_bridge --m_axis_rx--> SOC model
//       TL model <--tx_tl-- hw_pio <--tx_br-- trn_bridge <--s_axis_tx-- SOC model
//                             `--soc--> user model (memory, random latency)
//
//     - The sub-options by parameter (run-pio.sh runs them): RAM_KB of RAM
//       aliased over the window (SOC_IF 0), or RAM_KB from the window's start
//       and soc_if for the rest (SOC_IF 1; RAM_KB 0: all of it on soc_if).
//     - MemWr and MemRd, 3DW and 4DW headers, random length, address and
//       Byte Enables (inside one 4 KB page, as PCIe allows). Every CplD is
//       checked: header (Length, Byte Count, Lower Address, IDs, tag, TC,
//       Attr) and data, against the reference memory. With soc_if: requests
//       right up to the RAM's end and from it, no soc_if request below it,
//       and the host's byte order on soc_if.
//     - Other TLPs on rx_tl must reach m_axis_rx unchanged, their BAR hit in
//       tuser (rx_tuser_t [8:2]), and the SOC's TLPs
//       on s_axis_tx must reach tx_tl unchanged and whole, between the CplDs.
//     - Random back-pressure: m_axis_rx tready, gaps between TL beats, low
//       free beats, tx_tl.tready low while hw_pio sends (trn_bridge never
//       sees it low: it does not wait on it), and 0 to 3 clocks of soc_if
//       latency.
//     - Prints TEST PASSED or TEST FAILED.
//
//   No `timescale: 1ns/10ps from the simulator command line (run-pio.sh).
//==========================================================================

module tb_hw_pio
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import axis_pkg::*;
  import rnd_pkg::*;
#(
    parameter int BAR_BITS = 16,  // the window, 2^N bytes
    parameter int RAM_KB   = 4,
    parameter bit SOC_IF   = 1'b0
);

  localparam int CLK_PERIOD = 10;
  localparam int RAM_DWS = RAM_KB * 256;
  localparam int WIN_DWS = 1 << (BAR_BITS - 2);
  localparam int MEM_DWS = SOC_IF ? WIN_DWS : RAM_DWS;  // what the bench sees
  localparam logic [31:0] BAR2 = 32'hE000_0000;
  localparam pcie_id_t CPL_ID = '{bus: 8'h05, device: 5'd0, func: 3'd0};
  localparam pcie_id_t RC_ID = '{bus: 8'h00, device: 5'd0, func: 3'd0};

  int unsigned seed = 1;
  int          n_ops = 3000;

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;

  always #(CLK_PERIOD / 2 * 1ns) clk = ~clk;

  // the TLP streams on either side of hw_pio (trn_pkg)
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(core_rx_user_t))) rx_tl ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(core_rx_user_t))) rx_br ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) tx_tl ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) tx_br ();
  trn_words_t tx_tl_free;  // the TL's free TX beats
  trn_words_t tx_br_free;  // ... as hw_pio shows them below
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(tx_tuser_t))) s_axis_tx ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(rx_tuser_t))) m_axis_rx ();
  soc_if soc (
      .arst_n (rst_n),
      .clk    (clk)
  );

  pcie_size_e max_payload = SZ_128B;  // then up to ours (PCIE_MPS_SZ)
  int         mps_dw;
  assign mps_dw = 32 << max_payload;

  hw_pio #(
      .ON            (1'b1),  // on, whatever top_pkg says
      .BAR           (2),
      .BAR_SIZE_BITS (BAR_BITS),
      .RAM_SIZE_KB   (RAM_KB),
      .SOC_IF        (SOC_IF)
  ) dut (
      .clk          (clk),
      .rst_n        (rst_n),
      .id           (CPL_ID),
      .max_payload  (max_payload),
      .rx_tl        (rx_tl),
      .rx_br        (rx_br),
      .tx_tl        (tx_tl),
      .tx_br        (tx_br),
      .tx_tl_free   (tx_tl_free),
      .tx_br_free   (tx_br_free),
      .soc          (soc)
  );

  trn_top u_trn_bridge (
      .s_axis_tx  (s_axis_tx),
      .m_axis_rx  (m_axis_rx),
      .tx_tl      (tx_br),
      .rx_tl      (rx_br),
      .tx_free    (tx_br_free),
      .clk        (clk),
      .core_rst_n (rst_n)
  );

  int errors = 0;

  task automatic fail(input string msg);
    errors++;
    if (errors <= 20) $display("[%0t] ERROR: %s", $time, msg);
  endtask

  // ---- reference memory, in DWs; byte enable i: bits [31-8i -: 8] ------------

  logic [31:0] mem[MEM_DWS];

  function automatic logic [31:0] be_bits(input logic [3:0] be);
    logic [31:0] m = '0;
    for (int i = 0; i < 4; i++) if (be[i]) m[31-8*i-:8] = 8'hFF;
    return m;
  endfunction

  // ---- the user model on soc_if: memory for the window past the RAM, the
  // host's byte order (byte 0 in [7:0]), an answer after 0 to 3 clocks ------

  logic [31:0] smem[MEM_DWS];
  int          s_wait = -1;
  int          n_soc_wr = 0, n_soc_rd = 0;

  always @(posedge clk) begin
    if (!rst_n) begin
      soc.rdy <= 1'b0;
      s_wait = -1;
    end
    else if (soc.rdy) begin
      soc.rdy <= 1'b0;
    end
    else if (soc.vld) begin
      if (s_wait < 0) s_wait = int'(urnd() % 4);
      if (s_wait == 0) begin
        automatic int a = int'(soc.addr) % MEM_DWS;
        if (!SOC_IF || int'(soc.addr) < RAM_DWS || int'(soc.addr) >= MEM_DWS)
          fail($sformatf("soc_if: a request to word %0h, in the RAM or past the window", soc.addr));
        if (soc.we != '0) begin
          for (int i = 0; i < 4; i++) if (soc.we[i]) smem[a][8*i+:8] <= soc.wdat[8*i+:8];
          n_soc_wr++;
        end
        else begin
          soc.rdat <= smem[a];
          n_soc_rd++;
        end
        soc.rdy <= 1'b1;
        s_wait = -1;
      end
      else s_wait--;
    end
  end

  // ---- header DWs (numeric, as on TRN) ---------------------------------------

  function automatic logic [31:0] h_dw0(input logic [1:0] fmt, input logic [4:0] typ,
                                        input logic [2:0] tc, input logic [1:0] attr,
                                        input int len);
    dw0_t d = '0;
    d.fmt      = tlp_fmt_e'(fmt);
    d.tlp_type = tlp_type_e'(typ);
    d.tc       = tc;
    d.attr     = attr;
    d.length   = tlp_len_t'(len);
    return d;
  endfunction

  function automatic logic [31:0] h_req(input logic [7:0] tag, input logic [3:0] lbe,
                                        input logic [3:0] fbe);
    dw1_req_t d;
    d.requester_id = RC_ID;
    d.tag          = tag;
    d.last_be      = lbe;
    d.first_be     = fbe;
    return d;
  endfunction

  // ---- TL model, RX: TLPs into rx_tl -------------------------------------------

  typedef logic [31:0] dws_t[$];

  // a TLP as DWs, out as beats (first DW in [31:0]); its flags on all beats
  task automatic rx_send(input dws_t d, input core_rx_user_t user);
    int nb = (d.size() + 1) / 2;
    for (int b = 0; b < nb; b++) begin
      // a gap between beats now and then
      while (urnd() % 8 == 0) begin
        rx_tl.tvalid = 1'b0;
        @(posedge clk);
        #1ns;
      end
      rx_tl.tdata  = {(2 * b + 1 < d.size()) ? d[2*b+1] : 32'h0, d[2*b]};
      rx_tl.tlast  = (b == nb - 1);
      rx_tl.tuser  = user;
      rx_tl.tvalid = 1'b1;
      do begin
        @(negedge clk);
      end while (!rx_tl.tready);
      @(posedge clk);
      #1ns;
    end
    rx_tl.tvalid = 1'b0;
    rx_tl.tlast  = 1'b0;
    rx_tl.tuser  = '0;
  endtask

  localparam core_rx_user_t HIT2 = '{dma_csr: 1'b0, cpl: 1'b0, bar_hit: '{rom: 1'b0, bar: 6'b000100}};

  // ---- expected streams ------------------------------------------------------

  dws_t        exp_cpl[$];  // CplDs, in order
  logic [63:0] exp_rx_beats[$];  // m_axis_rx beats, AXI order
  logic        exp_rx_last[$];
  bar_hit_t    exp_rx_hit[$];  // ... and their BAR hit
  dws_t        exp_tx[$];  // the SOC's TLPs on tx_tl, in order
  int          n_cpl = 0, n_rx = 0, n_tx = 0, n_wr = 0, n_rd = 0;

  // ---- MemWr and MemRd ------------------------------------------------------------

  task automatic mem_wr(input int dwa, input int len, input logic [3:0] fbe, input logic [3:0] lbe,
                        input logic four, input logic [31:0] first);
    dws_t d;
    logic [31:0] v;
    d.push_back(h_dw0(four ? 2'b11 : 2'b10, 5'd0, 3'd0, 2'd0, len));
    d.push_back(h_req(8'h00, lbe, fbe));
    if (four) d.push_back(32'h0);
    d.push_back(BAR2 + 32'(dwa * 4));
    for (int i = 0; i < len; i++) begin
      logic [31:0] m;
      v = (i == 0) ? first : urnd();
      d.push_back(v);
      m = be_bits((i == 0) ? fbe : (i == len - 1) ? lbe : 4'hF);
      mem[(dwa+i)%MEM_DWS] = (mem[(dwa+i)%MEM_DWS] & ~m) | (v & m);
    end
    n_wr++;
    rx_send(d, HIT2);
  endtask

  function automatic int lo_byte(input logic [3:0] be);
    for (int i = 0; i < 4; i++) if (be[i]) return i;
    return 0;
  endfunction

  function automatic int hi_byte(input logic [3:0] be);
    for (int i = 3; i >= 0; i--) if (be[i]) return i;
    return 0;
  endfunction

  task automatic mem_rd(input int dwa, input int len, input logic [3:0] fbe, input logic [3:0] lbe,
                        input logic four, input logic [7:0] tag, input logic [2:0] tc,
                        input logic [1:0] attr);
    dws_t d;
    int lo = lo_byte(fbe);
    int hi = (len == 1) ? hi_byte(fbe) : hi_byte(lbe);
    int left = len * 4 - lo - (3 - hi);
    int dw = 0;
    d.push_back(h_dw0(four ? 2'b01 : 2'b00, 5'd0, tc, attr, len));
    d.push_back(h_req(tag, lbe, fbe));
    if (four) d.push_back(32'h0);
    d.push_back(BAR2 + 32'(dwa * 4));
    // the CplDs it must give: one per block of Max_Payload_Size
    while (dw < len) begin
      int a = dwa + dw;
      int n = mps_dw - (a % mps_dw);
      dws_t c;
      dw1_cpl_t h1;
      dw2_cpl_t h2;
      if (n > len - dw) n = len - dw;
      h1              = '0;
      h1.completer_id = CPL_ID;
      h1.cpl_status   = CPL_SC;
      h1.byte_count   = 12'(left);
      h2              = '0;
      h2.requester_id = RC_ID;
      h2.tag          = tag;
      h2.lower_addr   = 7'(((a * 4) & 8'h7C) | ((dw == 0) ? lo : 0));
      c.push_back(h_dw0(2'b10, 5'd10, tc, attr, n));
      c.push_back(h1);
      c.push_back(h2);
      for (int i = 0; i < n; i++) c.push_back(mem[(a+i)%MEM_DWS]);
      exp_cpl.push_back(c);
      left -= n * 4 - ((dw == 0) ? lo : 0);
      dw += n;
    end
    n_rd++;
    rx_send(d, HIT2);
  endtask

  // another TLP on rx_tl (BAR0, BAR1, a completion: hw_pio does not look)
  task automatic other_rx();
    dws_t          d;
    int            n = 3 + urnd() % 12;
    int            k = urnd() % 3;
    core_rx_user_t u = '0;
    u.cpl         = (k == 0);
    u.bar_hit.bar = (k == 1) ? 6'b000001 : (k == 2) ? 6'b000010 : 6'b000000;
    for (int i = 0; i < n; i++) d.push_back(urnd());
    for (int b = 0; b < (n + 1) / 2; b++) begin
      exp_rx_beats.push_back({(2 * b + 1 < n) ? d[2*b+1] : 32'h0, d[2*b]});
      exp_rx_last.push_back(b == (n + 1) / 2 - 1);
      exp_rx_hit.push_back(u.bar_hit);
    end
    rx_send(d, u);
  endtask

  // ---- random request inside one 4 KB page -------------------------------------

  task automatic rand_req(input logic rd);
    int          max_len = rd ? 128 : mps_dw;
    int          dwa = urnd() % WIN_DWS;  // all of the window: the RAM aliases
    int          room = 1024 - (dwa % 1024);
    int          len = 1 + urnd() % max_len;
    logic  [3:0] fbe;
    logic  [3:0] lbe;
    if (len > room) len = room;
    fbe = urnd();
    lbe = urnd();
    if (len == 1) lbe = 4'h0;
    else begin
      if (fbe == 4'h0) fbe = 4'h1;  // non-zero for Length > 1
      if (lbe == 4'h0) lbe = 4'h8;
    end
    if (rd) mem_rd(dwa, len, fbe, lbe, urnd() % 4 == 0, 8'(urnd()), 3'(urnd()),
                   2'(urnd()));
    else mem_wr(dwa, len, fbe, lbe, urnd() % 4 == 0, urnd());
  endtask

  // ---- SOC model, TX: TLPs into s_axis_tx (MWr headers, never a Cpl) -----------

  logic tx_src_on = 1'b0;

  initial begin
    s_axis_tx.tvalid = 1'b0;
    s_axis_tx.tlast  = 1'b0;
    s_axis_tx.tdata  = '0;
    s_axis_tx.tkeep  = '1;
    s_axis_tx.tuser  = '0;
    wait (tx_src_on);
    while (tx_src_on) begin
      automatic dws_t d;
      automatic int len = 1 + urnd() % 32;
      automatic int nb;
      repeat (urnd() % 40) @(posedge clk);
      #1ns;
      d.push_back(h_dw0(2'b10, 5'd0, 3'd0, 2'd0, len));
      d.push_back(h_req(8'(urnd()), 4'hF, 4'hF));
      d.push_back(urnd() & 32'hFFFF_FFFC);
      for (int i = 0; i < len; i++) d.push_back(urnd());
      exp_tx.push_back(d);
      nb = (d.size() + 1) / 2;
      for (int b = 0; b < nb; b++) begin
        // the SOC builds a whole TLP, but may pause inside one
        while (urnd() % 10 == 0) begin
          s_axis_tx.tvalid = 1'b0;
          @(posedge clk);
          #1ns;
        end
        s_axis_tx.tdata  = {(2 * b + 1 < d.size()) ? d[2*b+1] : 32'h0, d[2*b]};
        s_axis_tx.tlast  = (b == nb - 1);
        s_axis_tx.tvalid = 1'b1;
        do begin
          @(negedge clk);
        end while (!s_axis_tx.tready);
        @(posedge clk);
        #1ns;
      end
      s_axis_tx.tvalid = 1'b0;
      s_axis_tx.tlast  = 1'b0;
    end
  end

  // ---- TL model, TX: tready and free beats -------------------------------------

  always @(posedge clk) begin
    #1ns;
    // tready low only while hw_pio sends: trn_bridge does not wait on it
    tx_tl.tready <= rst_n & ~(dut.own & (urnd() % 4 == 0));
    // now and then less room than a largest TLP
    tx_tl_free   <= (urnd() % 16 == 0) ? trn_words_t'(urnd() % 20) : trn_words_t'(511);
  end

  // ---- monitors -------------------------------------------------------------

  dws_t tx_cur;

  always @(negedge clk) begin
    if (rst_n && tx_tl.tvalid && tx_tl.tready) begin
      tx_cur.push_back(tx_tl.tdata[31:0]);
      tx_cur.push_back(tx_tl.tdata[63:32]);
      if (tx_tl.tlast) begin
        automatic dw0_t h0 = tx_cur[0];
        automatic int len = (h0.length == '0) ? 1024 : int'(h0.length);
        automatic int ndw = 3 + len + int'(h0.fmt[0]);
        automatic dws_t e;
        if (h0.tlp_type == TLP_TYPE_CPL) begin
          if (exp_cpl.size() == 0) fail("tx_tl: a CplD that no MemRd asked for");
          else begin
            e = exp_cpl.pop_front();
            n_cpl++;
          end
        end
        else begin
          if (exp_tx.size() == 0) fail("tx_tl: a TLP the SOC did not send");
          else begin
            e = exp_tx.pop_front();
            n_tx++;
          end
        end
        if (e.size() != 0) begin
          if (tx_cur.size() < ndw || ndw != e.size())
            fail($sformatf("tx_tl: TLP of %0d DWs, expected %0d", ndw, e.size()));
          else
            for (int i = 0; i < ndw; i++)
              if (tx_cur[i] !== e[i]) begin
                fail($sformatf("tx_tl: %s DW%0d %h, expected %h",
                               (h0.tlp_type == TLP_TYPE_CPL) ? "CplD" : "SOC TLP", i, tx_cur[i],
                               e[i]));
                break;
              end
        end
        tx_cur.delete();
      end
    end
  end

  always @(negedge clk) begin
    if (rst_n && m_axis_rx.tvalid && m_axis_rx.tready) begin
      if (exp_rx_beats.size() == 0) fail("m_axis_rx: a beat no TLP had");
      else begin
        automatic logic [63:0] e = exp_rx_beats.pop_front();
        automatic logic l = exp_rx_last.pop_front();
        automatic bar_hit_t h = exp_rx_hit.pop_front();
        automatic rx_tuser_t u = rx_tuser_t'(m_axis_rx.tuser);
        if (m_axis_rx.tdata !== e || m_axis_rx.tlast !== l)
          fail($sformatf("m_axis_rx: %h/%0b, expected %h/%0b", m_axis_rx.tdata, m_axis_rx.tlast,
                         e, l));
        if (u.bar_hit !== h || u.err_fwd !== 1'b0 || u.ecrc_err !== 1'b0)
          fail($sformatf("m_axis_rx: tuser %h, expected BAR hit %h", u, h));
        if (l) n_rx++;
      end
    end
  end

  always @(posedge clk) begin
    #1ns;
    m_axis_rx.tready <= (urnd() % 5 != 0);
  end

  // ---- the test ---------------------------------------------------------------

  task automatic drain();
    fork
      begin
        wait (exp_cpl.size() == 0 && exp_rx_beats.size() == 0 && exp_tx.size() == 0
              && !s_axis_tx.tvalid);
        repeat (20) @(posedge clk);
      end
      begin
        repeat (400000) @(posedge clk);
        fail($sformatf("timeout: %0d CplDs, %0d RX beats, %0d SOC TLPs left", exp_cpl.size(),
                       exp_rx_beats.size(), exp_tx.size()));
      end
    join_any
    disable fork;
  endtask

  initial begin
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("ops=%d", n_ops));
    rx_tl.tvalid     = 1'b0;
    rx_tl.tlast      = 1'b0;
    rx_tl.tuser      = '0;
    rx_tl.tkeep      = '1;
    rx_tl.tdata      = '0;
    tx_tl.tready     = 1'b0;
    tx_tl_free       = '0;
    m_axis_rx.tready = 1'b0;
    soc.rdat         = '0;

    repeat (5) @(posedge clk);
    #1ns;
    rst_n = 1'b1;
    repeat (5) @(posedge clk);
    #1ns;

    $display("=== window %0d KB, RAM %0d KB, soc_if %0b: fill, 32-DW MemWr ===",
             1 << (BAR_BITS - 10), RAM_KB, SOC_IF);
    for (int a = 0; a < MEM_DWS; a += 32) mem_wr(a, 32, 4'hF, 4'hF, 1'b0, urnd());

    if (SOC_IF) begin
      // the RAM's end: requests right up to it and from it (none crosses it: a
      // TLP stays inside a 4 KB page, and the RAM is a multiple of 4 KB)
      if (RAM_DWS > 0) begin
        mem_wr(RAM_DWS - 32, 32, 4'hF, 4'hF, 1'b0, urnd());
        mem_rd(RAM_DWS - 32, 32, 4'hF, 4'hF, 1'b0, 8'h11, 3'd0, 2'd0);
      end
      mem_wr(RAM_DWS, 32, 4'hF, 4'hF, 1'b1, urnd());
      mem_rd(RAM_DWS, 32, 4'hF, 4'hF, 1'b1, 8'h12, 3'd0, 2'd0);
      // the host's byte order: TRN byte 0 (bits [31:24]) is soc_if's [7:0]
      mem_wr(RAM_DWS + 5, 1, 4'b0001, 4'h0, 1'b0, 32'hA1B2_C3D4);
      drain();
      if (smem[RAM_DWS+5][7:0] !== 8'hA1)
        fail($sformatf("soc_if byte order: byte 0 %h, expected a1", smem[RAM_DWS+5][7:0]));
    end

    for (int m = 0; m <= int'(PCIE_MPS_SZ); m++) begin
      max_payload = pcie_size_e'(m);
      @(posedge clk);
      #1ns;
      $display("=== %0d random requests, SOC TLPs alongside (seed %0d), MPS %0d ===", n_ops, seed, 4 * mps_dw);
      tx_src_on = 1'b1;
      for (int i = 0; i < n_ops; i++) begin
        automatic int k = urnd() % 20;
        if (k < 8) rand_req(1'b0);
        else if (k < 15) rand_req(1'b1);
        else other_rx();
      end
      tx_src_on = 1'b0;
      drain();
    end

    $display("MemWr %0d, MemRd %0d, CplD %0d, other RX TLPs %0d, SOC TLPs %0d, soc_if writes %0d, reads %0d",
             n_wr, n_rd, n_cpl, n_rx, n_tx, n_soc_wr, n_soc_rd);
    if (errors == 0 && n_cpl > 0 && n_tx > 0 && n_rx > 0 && (!SOC_IF || (n_soc_wr > 0 && n_soc_rd > 0)))
      $display("TEST PASSED");
    else $display("TEST FAILED: %0d errors", errors);
    $finish;
  end

endmodule : tb_hw_pio

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 1, 2026
// -----------------------------------------------------------------------------
