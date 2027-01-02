// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_csr: dma_csr driven by MemWr and MemRd TLPs, as the driver's
//   readl/writel send them, plus multi-DW ones. Every CplD's header is
//   checked (Completer ID, status, Byte Count, Lower Address, Requester ID,
//   tag, TC, length; at most Max_Payload_Size and split at an RCB, Byte
//   Count and Lower Address by Base 2.1, 2.2.9 also for partial Byte Enables
//   and reads of up to 1024 DWs); the identifier, scratch, pcie_phy, the DMA bank (the
//   strobes and values the tables see, the status the engines give),
//   LitePCIeMSI (vector, enable, clear, one MSI held until taken) and
//   bme_drops. Random back-pressure on the CplDs. table_we: with PLUS_DMA_ADDR64 (top_pkg;
//   run-csr.sh --addr64) its value is address [63:32], beside the push
//   strobe and read back; without, it is ignored and reads 0. Writes take
//   only the bytes enabled; a zero-length write changes nothing.
//==========================================================================

module tb_dma_csr
  import top_pkg::*;
  import dma_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import rnd_pkg::*;
;

  localparam int CLK_PERIOD = 10;
  localparam pcie_id_t CPL_ID = '{bus: 8'h05, device: 5'd0, func: 3'd0};
  localparam pcie_id_t RC_ID = '{bus: 8'h00, device: 5'd0, func: 3'd0};
  localparam logic [31:0] BAR0 = 32'hE000_0000;
  localparam string ID = "openCologne-PCIE: LitePCIe DMA on GateMate";

  logic clk = 1'b0;
  // the reset falls at 1 ns, not low from time 0: with registers at random
  // start values (INIT_SEED) an asynchronous reset needs an edge, as the
  // FPGA's power-up gives it; otherwise the first clock runs unreset
  logic rst_n = 1'b1;
  initial #1ns rst_n = 1'b0;

  always #(CLK_PERIOD / 2 * 1ns) clk = ~clk;

  localparam core_rx_user_t RX_USER = '{dma_csr: 1'b1, cpl: 1'b0, bar_hit: '0};  // a request to dma_csr
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(core_rx_user_t))) rx ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) tx ();

  dma_chan_ctl_t w_ctl, r_ctl;  // the DUT's channel registers
  dma_chan_sta_t w_sta, r_sta;
  logic [31:0] w_msb_pushed = '0, r_msb_pushed = '0;  // address [63:32] beside the last push
  logic        loopback;
  logic [ 1:0] msi_req;  // [0] Reader, [1] Writer
  logic [31:0] w_loop_status = 32'h0003_0011;
  logic [31:0] r_loop_status = 32'h0004_0022;
  logic [ 8:0] w_level = 9'd5;
  logic [ 8:0] r_level = 9'd7;
  logic        w_idle = 1'b1;
  logic        r_idle = 1'b0;
  logic [ 1:0] irqs = 2'b00;
  cpl_err_t    cpl_err = '0;
  logic        wr_drop = 1'b0;  // the TL dropped a MemWr, an MRd: bme_drops
  logic        rd_drop = 1'b0;
  logic        msi_rdy = 1'b0;

  assign w_sta = '{loop_status: w_loop_status, level: w_level, idle: w_idle};
  assign r_sta = '{loop_status: r_loop_status, level: r_level, idle: r_idle};

  dma_csr dut (
      .clk(clk), .rst_n(rst_n), .id(CPL_ID), .link_up(1'b1), .msi_en(1'b1), .bme(1'b1),
      .mrrs_bytes(13'd512), .mps_bytes(13'd256), .rx(rx), .tx(tx),
      .w_ctl(w_ctl), .w_sta(w_sta), .r_ctl(r_ctl), .r_sta(r_sta), .loopback(loopback), .irqs(irqs),
      .cpl_err(cpl_err), .wr_drop(wr_drop), .rd_drop(rd_drop),
      .msi_req(msi_req), .msi_rdy(msi_rdy)
  );

  int errors = 0;
  int n_we_w = 0, n_we_r = 0, n_rst_w = 0, n_rst_r = 0;

  always @(posedge clk) begin
    tx.tready <= (urnd() % 3) != 0;
    if (w_ctl.we_stb) n_we_w++;
    if (r_ctl.we_stb) n_we_r++;
    if (w_ctl.we_stb) w_msb_pushed <= w_ctl.addr_msb;
    if (r_ctl.we_stb) r_msb_pushed <= r_ctl.addr_msb;
    if (w_ctl.reset_stb) n_rst_w++;
    if (r_ctl.reset_stb) n_rst_r++;
  end

  task automatic check(input string what, input logic [31:0] got, input logic [31:0] exp);
    if (got !== exp) begin
      $error("%s: 0x%08h, expected 0x%08h", what, got, exp);
      errors++;
    end
  endtask

  // a TLP on rx, DWs in order (first DW in [31:0])
  task automatic send(input logic [31:0] d[$]);
    for (int k = 0; k < d.size(); k += 2) begin
      rx.tdata  <= {(k + 1 < d.size()) ? d[k+1] : 32'h0, d[k]};
      rx.tlast  <= (k + 2 >= d.size());
      rx.tvalid <= 1'b1;
      @(posedge clk);
      while (!rx.tready) @(posedge clk);
    end
    rx.tvalid <= 1'b0;
    rx.tlast  <= 1'b0;
  endtask

  // writel: n DWs from offset off of BAR0, host values (little endian)
  task automatic mem_wr(input logic [15:0] off, input logic [31:0] v[$]);
    automatic logic [31:0] d[$];
    automatic dw0_t        h0 = '0;
    automatic dw1_req_t    h1 = '0;
    h0.fmt          = TLP_FMT_3DW_DATA;
    h0.tlp_type     = TLP_TYPE_MEM;
    h0.length       = tlp_len_t'(v.size());
    h1.requester_id = RC_ID;
    h1.first_be     = 4'hF;
    h1.last_be      = (v.size() > 1) ? 4'hF : 4'h0;
    d.push_back(h0);
    d.push_back(h1);
    d.push_back(BAR0 | 32'(off));
    foreach (v[k]) d.push_back(dw_byte_swap(v[k]));
    send(d);
    repeat (v.size() + 1) @(posedge clk);  // the writes land
  endtask

  // one DW, with its First DW BE (0000: a zero-length write)
  task automatic wr1_be(input logic [15:0] off, input logic [31:0] v, input logic [3:0] fbe);
    automatic logic [31:0] d[$];
    automatic dw0_t        h0 = '0;
    automatic dw1_req_t    h1 = '0;
    h0.fmt          = TLP_FMT_3DW_DATA;
    h0.tlp_type     = TLP_TYPE_MEM;
    h0.length       = tlp_len_t'(1);
    h1.requester_id = RC_ID;
    h1.first_be     = fbe;
    d.push_back(h0);
    d.push_back(h1);
    d.push_back(BAR0 | 32'(off));
    d.push_back(dw_byte_swap(v));
    send(d);
    repeat (2) @(posedge clk);
  endtask

  task automatic wr1(input logic [15:0] off, input logic [31:0] v);
    automatic logic [31:0] q[$];
    q.push_back(v);
    mem_wr(off, q);
  endtask

  // the bytes a read asks for, its Byte Count (Base 2.1, 2.2.9, Table 2-21; 2.3.1.1)
  function automatic int read_bytes(input int n, input logic [3:0] fbe, input logic [3:0] lbe);
    automatic int lo = 0, hi = 3;
    if (n == 1) begin
      if (fbe == 4'b0000) return 1;  // a zero-length read
      while (!fbe[lo]) lo++;
      while (!fbe[hi]) hi--;
      return hi - lo + 1;
    end
    while (!fbe[lo]) lo++;
    while (!lbe[hi]) hi--;
    return 4 * n - lo - (3 - hi);
  endfunction

  // readl: n DWs from offset off, with its Byte Enables; the CplDs are checked
  // and the values returned. Each CplD (Base 2.1, 2.2.9, 2.3.1.1): at most
  // Max_Payload_Size (dut: 256 bytes), all but the last end at an RCB (64
  // bytes); Byte Count the bytes left with this one; Lower Address its first
  // enabled byte
  int n_split = 0;  // reads answered in more than one CplD
  task automatic mem_rd_be(input logic [15:0] off, input int n, input logic [3:0] fbe, input logic [3:0] lbe,
                           output logic [31:0] v[$]);
    automatic logic [31:0] d[$];
    automatic dw0_t        h0 = '0;
    automatic dw1_req_t    h1 = '0;
    automatic logic [ 7:0] tag = 8'(urnd());
    automatic logic [ 2:0] tc = 3'(urnd());
    automatic int          lo = 0;
    automatic int          left = read_bytes(n, fbe, lbe);  // Byte Count of the next CplD
    automatic int          dw = 0;  // DWs answered so far
    automatic int          n_cpl = 0;
    if (fbe != 4'b0000) while (!fbe[lo]) lo++;
    h0.tlp_type     = TLP_TYPE_MEM;
    h0.tc           = tc;
    h0.length       = tlp_len_t'(n);
    h1.requester_id = RC_ID;
    h1.tag          = tag;
    h1.first_be     = fbe;
    h1.last_be      = lbe;
    d.push_back(h0);
    d.push_back(h1);
    d.push_back(BAR0 | 32'(off));
    send(d);
    v.delete();
    while (dw < n) begin
      automatic logic [31:0] c[$];
      automatic dw0_t        g0;
      automatic dw1_cpl_t    g1;
      automatic dw2_cpl_t    g2;
      automatic int          a = int'(off) + 4 * dw;  // the CplD's first DW
      automatic int          m;
      automatic int          end_a;
      automatic logic [ 6:0] la = 7'(a) | ((dw == 0) ? 7'(lo) : 7'd0);
      forever begin
        @(posedge clk);
        if (tx.tvalid && tx.tready) begin
          c.push_back(tx.tdata[31:0]);
          c.push_back(tx.tdata[63:32]);
          if (tx.tlast) break;
        end
      end
      g0 = dw0_t'(c[0]);
      g1 = dw1_cpl_t'(c[1]);
      g2 = dw2_cpl_t'(c[2]);
      m = int'(tlp_length_dw(g0));
      end_a = a + 4 * m;
      if (g0.fmt != TLP_FMT_3DW_DATA || g0.tlp_type != TLP_TYPE_CPL || g0.tc != tc
          || g1.completer_id != CPL_ID || g1.cpl_status != CPL_SC || int'(g1.byte_count) != (left & 12'hFFF)
          || g2.requester_id != RC_ID || g2.tag != tag || g2.lower_addr != la
          || c.size() != 2 * ((3 + m + 1) / 2)) begin
        $error("CplD %0d for %0d DWs at 0x%04h, BE %b/%b: DW0 %h DW1 %h DW2 %h, %0d DWs; Byte Count %0d, Lower Address 0x%02h expected",
               n_cpl, n, off, fbe, lbe, c[0], c[1], c[2], c.size(), left, la);
        errors++;
      end
      if (4 * m > 256 || m > n - dw || (dw + m < n && (end_a % 64) != 0)) begin
        $error("CplD %0d for %0d DWs at 0x%04h: %0d DWs from 0x%04h, over Max_Payload_Size or not ended at an RCB",
               n_cpl, n, off, m, a);
        errors++;
        m = n - dw;  // no more CplDs to wait for
      end
      for (int k = 0; k < m && 3 + k < c.size(); k++) v.push_back(dw_byte_swap(c[3+k]));
      left -= 4 * m - ((dw == 0) ? lo : 0);
      dw += m;
      n_cpl++;
    end
    if (n_cpl > 1) n_split++;
  endtask

  task automatic mem_rd(input logic [15:0] off, input int n, output logic [31:0] v[$]);
    mem_rd_be(off, n, 4'hF, (n > 1) ? 4'hF : 4'h0, v);
  endtask

  initial begin
    automatic logic [31:0] v[$];
    rx.tvalid = 1'b0;
    rx.tlast  = 1'b0;
    rx.tdata  = '0;
    rx.tkeep  = '1;
    rx.tuser  = RX_USER;
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
    repeat (3) @(posedge clk);

    // identifier: the string, a NUL, then 0s (the driver reads 256 words)
    for (int i = 0; i < 256; i++) begin
      mem_rd(16'hB800 + 16'(4 * i), 1, v);
      check($sformatf("identifier[%0d]", i), v[0], (i < ID.len()) ? 32'(ID[i]) : 32'h0);
    end

    // ctrl: scratch
    mem_rd(16'h8004, 1, v);
    check("scratch at reset", v[0], 32'h1234_5678);
    wr1(16'h8004, 32'hCAFE_F00D);
    mem_rd(16'h8004, 1, v);
    check("scratch", v[0], 32'hCAFE_F00D);

    // pcie_phy
    mem_rd(16'h9000, 6, v);
    check("link_status", v[0], 32'h1);
    check("msi_enable", v[1], 32'h1);
    check("msix_enable", v[2], 32'h0);
    check("bus_master_enable", v[3], 32'h1);
    check("max_request_size", v[4], 32'd512);
    check("max_payload_size", v[5], 32'd256);

    // pcie_dma0: the writer's descriptor, as the driver writes it
    wr1(16'hC000, 32'h0);  // writer disable
    wr1(16'hC01C, 32'h1);  // table reset
    wr1(16'hC010, 32'h0);  // Prog
    for (int i = 0; i < 3; i++) begin
      wr1(16'hC004, 32'h0300_2000 + 32'(i));
      wr1(16'hC008, 32'h1000_0000 + 32'(i * 8192));
      check("writer value_hi", w_ctl.value_hi, 32'h0300_2000 + 32'(i));
      check("writer value_lo", w_ctl.value_lo, 32'h1000_0000 + 32'(i * 8192));
      wr1(16'hC00C, 32'h0000_0010 + 32'(i));  // push, address [63:32]
      check("writer address [63:32] with the push", w_msb_pushed, PLUS_DMA_ADDR64 ? 32'h0000_0010 + 32'(i) : 32'h0);
    end
    wr1(16'hC010, 32'h1);  // Loop
    wr1(16'hC000, 32'h1);  // enable
    repeat (3) @(posedge clk);
    check("writer pushes", 32'(n_we_w), 32'd3);
    check("writer resets", 32'(n_rst_w), 32'd1);
    check("writer loop_prog_n", 32'(w_ctl.loop_prog_n), 32'd1);
    check("writer enable", 32'(w_ctl.enable), 32'd1);
    // the reader's, multi-DW: value_hi, value_lo in one MemWr
    wr1(16'hC03C, 32'h1);
    begin
      automatic logic [31:0] q[$];
      q.push_back(32'h0200_2000);
      q.push_back(32'h2000_0000);
      mem_wr(16'hC024, q);
    end
    wr1(16'hC02C, 32'hFEDC_BA98);
    check("reader address [63:32] with the push", r_msb_pushed, PLUS_DMA_ADDR64 ? 32'hFEDC_BA98 : 32'h0);
    wr1(16'hC020, 32'h1);
    wr1(16'hC040, 32'h1);  // loopback
    repeat (3) @(posedge clk);
    check("reader value_hi", r_ctl.value_hi, 32'h0200_2000);
    check("reader value_lo", r_ctl.value_lo, 32'h2000_0000);
    check("reader pushes", 32'(n_we_r), 32'd1);
    check("reader loop_prog_n", 32'(r_ctl.loop_prog_n), 32'd0);
    check("reader enable", 32'(r_ctl.enable), 32'd1);
    check("reader resets", 32'(n_rst_r), 32'd1);
    check("loopback", 32'(loopback), 32'd1);
    // read the bank back, 17 DWs in one MemRd
    mem_rd(16'hC000, 17, v);
    check("writer_enable (idle, enabled)", v[0], 32'h3);
    check("writer value_hi read", v[1], 32'h0300_2002);
    check("writer table_we read", v[3], PLUS_DMA_ADDR64 ? 32'h0000_0012 : 32'h0);
    check("reader table_we read", v[11], PLUS_DMA_ADDR64 ? 32'hFEDC_BA98 : 32'h0);
    check("writer loop_status", v[5], 32'h0003_0011);
    check("writer level", v[6], 32'd5);
    check("reader_enable (busy, enabled)", v[8], 32'h1);
    check("reader loop_status", v[13], 32'h0004_0022);
    check("reader level", v[14], 32'd7);
    check("loopback read", v[16], 32'h1);

    // MSI: Writer IRQ masked, then enabled
    irqs = 2'b10;
    @(posedge clk);
    irqs = 2'b00;
    repeat (2) @(posedge clk);
    if (msi_req) begin
      $error("MSI asked while disabled");
      errors++;
    end
    wr1(16'h9800, 32'h3);  // enable both
    irqs = 2'b10;
    @(posedge clk);
    irqs = 2'b01;
    @(posedge clk);
    irqs = 2'b00;
    repeat (3) @(posedge clk);
    if (!msi_req) begin
      $error("no MSI asked");
      errors++;
    end
    check("msi_req: a bit per IRQ, both", 32'(msi_req), 32'h3);
    mem_rd(16'h9808, 1, v);
    check("vector", v[0], 32'h3);
    msi_rdy = 1'b1;
    @(posedge clk);
    msi_rdy = 1'b0;
    repeat (2) @(posedge clk);
    if (msi_req) begin
      $error("MSI still asked after it was taken");
      errors++;
    end
    wr1(16'h9804, 32'h2);  // clear the Writer's
    mem_rd(16'h9808, 1, v);
    check("vector after clear", v[0], 32'h1);
    mem_rd(16'h9800, 1, v);
    check("msi enable", v[0], 32'h3);

    // bus_errors: 3 timeouts, then one of each failed kind, 300 Unexpected Completions; cleared by a write
    mem_rd(16'h8008, 1, v);
    check("bus_errors at first", v[0], 32'h0);
    for (int k = 0; k < 300; k++) begin
      cpl_err            = '0;
      cpl_err.timeout    = (k < 3);
      cpl_err.ur         = (k == 4);
      cpl_err.ca         = (k == 5);
      cpl_err.poisoned   = (k == 6);
      cpl_err.unexpected = 1'b1;
      @(posedge clk);
      if (k == 99) begin
        cpl_err = '0;
        mem_rd(16'h8008, 1, v);
        check("bus_errors", v[0], 32'h0064_0303);
      end
    end
    cpl_err = '0;
    mem_rd(16'h8008, 1, v);
    check("bus_errors, at its end", v[0], 32'h00FF_0303);
    wr1(16'h8008, 32'h0);
    mem_rd(16'h8008, 1, v);
    check("bus_errors cleared", v[0], 32'h0);

    // bme_drops: 3 MemWr and 300 MRd dropped at Bus Master Enable 0; cleared by a write
    mem_rd(16'h800C, 1, v);
    check("bme_drops at first", v[0], 32'h0);
    for (int k = 0; k < 300; k++) begin
      wr_drop = (k < 3);
      rd_drop = 1'b1;
      @(posedge clk);
      if (k == 99) begin
        rd_drop = 1'b0;
        wr_drop = 1'b0;
        mem_rd(16'h800C, 1, v);
        check("bme_drops", v[0], 32'h0000_6403);
      end
    end
    rd_drop = 1'b0;
    wr_drop = 1'b0;
    mem_rd(16'h800C, 1, v);
    check("bme_drops, at its end", v[0], 32'h0000_FF03);
    mem_rd(16'h8008, 1, v);
    check("bme_drops apart from bus_errors", v[0], 32'h0);
    wr1(16'h800C, 32'h0);
    mem_rd(16'h800C, 1, v);
    check("bme_drops cleared", v[0], 32'h0);

    // reads over Max_Payload_Size or across an RCB: split CplDs (S1), the
    // identifier in them; 1024 DWs (Length 0) from 0xB000, its second half the
    // identifier window
    begin
      automatic int offs[4] = '{16'hB800, 16'hB874, 16'hB804, 16'hB000};
      automatic int lens[4] = '{64, 40, 128, 1024};
      for (int t = 0; t < 4; t++) begin
        mem_rd(16'(offs[t]), lens[t], v);
        for (int i = 0; i < lens[t] && i < v.size(); i++) begin
          automatic int w = (offs[t] - int'(16'hB800)) / 4 + i;  // identifier word
          check($sformatf("%0d-DW read at 0x%04h, DW %0d", lens[t], offs[t], i), v[i],
                (w >= 0 && w < ID.len()) ? 32'(ID[w]) : 32'h0);
        end
      end
      if (n_split < 2) begin  // 128 and 1024 DWs must split, over 256 bytes
        $error("%0d reads answered in split CplDs, expected 2 or more", n_split);
        errors++;
      end
    end

    // partial Byte Enables: Byte Count and Lower Address (S2, Table 2-21)
    mem_rd_be(16'h8004, 1, 4'b0010, 4'b0000, v);
    check("scratch, BE 0010", v[0], 32'hCAFE_F00D);
    mem_rd_be(16'h8004, 1, 4'b0000, 4'b0000, v);  // a zero-length read
    mem_rd_be(16'h8004, 1, 4'b1100, 4'b0000, v);
    mem_rd_be(16'h8004, 1, 4'b1001, 4'b0000, v);
    mem_rd_be(16'h9000, 3, 4'b1110, 4'b0011, v);
    check("msix_enable, 3 DWs, BE 1110/0011", v[2], 32'h0);
    mem_rd_be(16'h9008, 2, 4'b1000, 4'b0001, v);
    mem_rd_be(16'hB87C, 2, 4'b0100, 4'b0010, v);  // across 128 bytes: one CplD or two

    // Byte Enables on writes: only the bytes enabled; none, no change (2.2.5)
    wr1_be(16'h8004, 32'h1111_2222, 4'b0000);
    mem_rd(16'h8004, 1, v);
    check("scratch, a zero-length write", v[0], 32'hCAFE_F00D);
    wr1_be(16'h8004, 32'h1111_2222, 4'b0010);
    mem_rd(16'h8004, 1, v);
    check("scratch, a write with BE 0010", v[0], 32'hCAFE_220D);
    begin : we_zero
      automatic int n = n_we_w;
      wr1_be(16'hC00C, 32'h0, 4'b0000);
      check("table_we, a zero-length write: no push", 32'(n_we_w - n), 32'd0);
    end
    wr1(16'h8004, 32'hCAFE_F00D);

    // no 4-DW header comes here: tlp_rx sends only 3-DW requests to dma_csr
    // (its SVA a_3dw)
    mem_rd(16'h8004, 1, v);
    check("scratch at the end", v[0], 32'hCAFE_F00D);

    $display("tb_dma_csr: %0d error(s)", errors);
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_dma_csr

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
