// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_tx: dma_tx between a TL model and a model of what sits below it.
//   - Below (trn_bridge's way): it starts a TLP only when its free beats
//     have room for a largest one, 0 to 2 clocks after it looked, and then
//     sends it whole, whatever tready says: a beat it sends while tready is
//     low is lost. One in 8 is an MRd.
//   - The TL: tready drops only between TLPs, while a largest TLP would not
//     fit; its free beats walk at random around that threshold, or around the
//     backlog limit (DMA_TX_BACKLOG largest TLPs queued). No MemWr may start
//     below that limit.
//   - Reads that go below (dn_req), at random: the DMA's turn must end after
//     the TLP under way.
//   - NP header credits (fc_nph): the host grants 1 to 8, or infinite ones
//     (seed % 4 = 3), and returns each a while after a read passed the TL's
//     gate. The TL counts a request 3 clocks after its first beat, as
//     tlp_tx, and shows it a clock after (nph_in). A DMA MRd may start only
//     with a credit for it and for every request ahead of it; reads from
//     below do not wait.
//   - The DMA: random MRds (2 to 128 DWs) and MemWrs (2 to 32 DWs, inside a
//     4 KB page, random data, random gaps in the data). With PLUS_DMA_ADDR64
//     (top_pkg; run-tx.sh --addr64) half of them at 4 GB or above: a 4-DW
//     header there, a 3-DW one below.
//   Every TLP on tx_tl must be whole and equal what its source sent, in the
//   source's order; no beat from below may be lost.
//==========================================================================

module tb_dma_tx
  import top_pkg::*;
  import dma_pkg::*;
  import dll_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import rnd_pkg::*;
;

  localparam int CLK_PERIOD = 10;
  localparam int MAX_DW = DMA_MAX_DW;
  localparam int CW = $clog2(MAX_DW) + 1;
  localparam int FREE_MIN = TRN_TLP_MAX_BEATS + 4;
  localparam int FREE_LO = TRN_TLP_MAX_BEATS - 16;  // tl_free walks between these
  localparam int FREE_HI = TRN_TLP_MAX_BEATS + 40;
  localparam int Q_BEATS = (1 << TRN_TX_ADDR_W) - 1;
  localparam int CAP = Q_BEATS - DMA_TX_BACKLOG * TRN_TLP_MAX_BEATS;  // a MemWr starts from here
  localparam int CAP_LO = CAP - 40;  // ... the other band tl_free walks in
  localparam int CAP_HI = (CAP + 40 > Q_BEATS) ? Q_BEATS : CAP + 40;
  localparam pcie_id_t REQ_ID = '{bus: 8'h05, device: 5'd0, func: 3'd0};

  int unsigned seed = 1;
  int          n_ops = 3000;

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;

  always #(CLK_PERIOD / 2 * 1ns) clk = ~clk;

  logic          mrd_vld = 1'b0;
  logic          mrd_rdy;
  dma_addr_t     mrd_addr = '0;
  logic [CW-1:0] mrd_dw = '0;
  logic   [ 7:0] mrd_tag = '0;
  logic          wr_vld = 1'b0;
  logic          wr_rdy;
  dma_addr_t     wr_addr = '0;
  logic [CW-1:0] wr_dw = '0;
  logic          bme = 1'b1;  // random too: no MRd or MemWr may start while it is clear
  logic          bme_q = 1'b1;
  logic          sof_wait = 1'b0;  // a header beat shown last clock, not taken
  logic          wd_vld = 1'b0;
  logic          wd_rdy;
  logic   [63:0] wd_dat = '0;
  logic          dn_req = 1'b0;  // a read went below
  logic          dn_wait = 1'b0;  // ... the DMA's turn must end
  int            dn_tlps = 0;  // DMA TLPs begun since, before below's turn
  int            n_dn_req = 0;
  int            n_dn_rd = 0;  // MRds from below
  logic          hi_band = 1'b0;  // tl_free walks around CAP, not a TLP
  logic   [ 7:0] fc_nph = '0;  // the TL's NP header credits for us
  logic   [ 1:0] np_d = '0;  // ... a request's first beat 1, 2 clocks ago; [0]: nph_in

  axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) tx_tl ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) tx_dn ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) tx_csr ();
  trn_words_t tl_free;  // the TL's free TX beats
  trn_words_t dn_free;  // ... as the DUT shows them below
  logic       dn_sof = 1'b0;  // below: the beat on tx_dn is a TLP's first

  // the bench's flat signals on the DUT's streams
  axis_if #(.DATA_W(DMA_MRD_W)) mrd ();
  axis_if #(.DATA_W(DMA_REQ_W)) wr ();
  axis_if #(.DATA_W(DMA_WORD_W)) wd ();

  assign mrd.tvalid = mrd_vld;
  assign mrd.tdata  = DMA_MRD_W'(dma_mrd_t'{addr: mrd_addr, dw: mrd_dw, tag: mrd_tag});
  assign mrd_rdy    = mrd.tready;
  assign wr.tvalid  = wr_vld;
  assign wr.tdata   = DMA_REQ_W'(dma_req_t'{addr: wr_addr, dw: wr_dw});
  assign wr_rdy     = wr.tready;
  assign wd.tvalid  = wd_vld;
  assign wd.tdata   = wd_dat;
  assign wd_rdy     = wd.tready;
  // a word a beat: no tkeep, tuser or tlast
  assign mrd.tkeep = '1;
  assign mrd.tuser = '0;
  assign mrd.tlast = 1'b1;
  assign wr.tkeep = '1;
  assign wr.tuser = '0;
  assign wr.tlast = 1'b1;
  assign wd.tkeep = '1;
  assign wd.tuser = '0;
  assign wd.tlast = 1'b1;

  dma_tx dut (
      .clk          (clk),
      .rst_n        (rst_n),
      .id           (REQ_ID),
      .bme          (bme),
      .dn_req       (dn_req),
      .fc_nph       (fc_nph),
      .nph_in       (np_d[0]),
      .s_axis_mrd   (mrd),
      .s_axis_wr    (wr),
      .s_axis_wd    (wd),
      .tx_csr       (tx_csr),
      .tx_tl        (tx_tl),
      .tx_tl_free   (tl_free),
      .tx_dn        (tx_dn),
      .tx_dn_free   (dn_free)
  );

  typedef logic [31:0] dws_t[$];

  dws_t exp_mrd[$];  // each source's TLPs, as DW lists, in its order
  dws_t exp_wr[$];
  dws_t exp_dn[$];
  dws_t exp_csr[$];
  int   errors = 0;
  int   n_mrd = 0;
  int   n_wr = 0;
  int   n_dn = 0;
  int   n_csr = 0;
  int   n_seen = 0;
  int   n_4dw = 0;  // DMA TLPs with a 4-DW header
  bit   stop = 0;

  // ---- The DMA: MRds and MemWrs ------------------------------------------------

  // an 8-byte aligned address; 64-bit: half of them 4 GB or above
  function automatic logic [63:0] rnd_addr();
    logic [63:0] a = {32'h0, (urnd() % 32'h4000_0000) & ~32'h7};
    if (PLUS_DMA_ADDR64 && (urnd() % 2)) begin
      a[63:32] = ((urnd() % 4) == 0) ? 32'h1 : urnd() | 32'h1;
    end
    return a;
  endfunction

  // the header: Fmt (MRd 000/001, MemWr 010/011, 4 DWs at 4 GB or above,
  // 2.2.4.1), Type 00000, Length; DW1; then the address
  function automatic dws_t hdr(input bit wr, input int dw, input logic [7:0] tag, input logic [63:0] a);
    dws_t d;
    d.push_back({1'b0, wr, a[63:32] != '0, 29'(dw)});
    d.push_back({REQ_ID, tag, 8'hFF});
    if (a[63:32] != '0) d.push_back(a[63:32]);
    d.push_back(a[31:0]);
    return d;
  endfunction

  initial begin
    @(posedge rst_n);
    while (!stop) begin
      if (!mrd_vld && (urnd() % 3) == 0) begin
        automatic dws_t        d;
        automatic int          dw = 2 * (1 + urnd() % (MAX_DW / 2));
        automatic logic [63:0] a = rnd_addr();
        automatic logic [ 7:0] tag = 8'(urnd() % 4);
        mrd_addr <= dma_addr_t'(a);
        mrd_dw   <= CW'(dw);
        mrd_tag  <= tag;
        mrd_vld  <= 1'b1;
        @(posedge clk);
        d = hdr(1'b0, dw, tag, a);
        exp_mrd.push_back(d);
        while (!mrd_rdy) @(posedge clk);
        mrd_vld <= 1'b0;
        n_mrd++;
      end
      else begin
        @(posedge clk);
      end
    end
  end

  initial begin
    @(posedge rst_n);
    while (!stop) begin
      if ((urnd() % 3) == 0) begin
        automatic dws_t        d;
        automatic int          dw = 2 * (1 + urnd() % 16);
        automatic logic [63:0] a = rnd_addr();
        automatic logic [63:0] w[$];
        if (a[11:0] + 12'(4 * dw) > 13'h1000) a = a - 64'(4 * dw);  // inside its 4 KB page
        for (int k = 0; k < dw / 2; k++) w.push_back({urnd(), urnd()});
        d = hdr(1'b1, dw, 8'h00, a);
        foreach (w[k]) begin
          d.push_back(dw_byte_swap(w[k][31:0]));  // on the wire: byte A first
          d.push_back(dw_byte_swap(w[k][63:32]));
        end
        exp_wr.push_back(d);
        wr_addr <= dma_addr_t'(a);
        wr_dw   <= CW'(dw);
        wr_vld  <= 1'b1;
        @(posedge clk);
        while (!wr_rdy) @(posedge clk);
        wr_vld <= 1'b0;
        foreach (w[k]) begin
          while ((urnd() % 6) == 0) begin  // a gap in the data
            wd_vld <= 1'b0;
            @(posedge clk);
          end
          wd_dat <= w[k];
          wd_vld <= 1'b1;
          @(posedge clk);
          while (!wd_rdy) @(posedge clk);
        end
        wd_vld <= 1'b0;
        n_wr++;
      end
      else begin
        @(posedge clk);
      end
    end
  end

  // ---- dma_csr's CplDs: tvalid on every beat, each waits for tready ----------------

  initial begin
    tx_csr.tvalid = 1'b0;
    tx_csr.tlast  = 1'b0;
    tx_csr.tdata  = '0;
    tx_csr.tkeep  = '1;
    tx_csr.tuser  = '0;
    @(posedge rst_n);
    while (!stop) begin
      if ((urnd() % 8) == 0) begin
        automatic dws_t d;
        automatic int   nb = 2 + urnd() % 9;  // 1 to 17 DWs of data
        d.push_back(32'h4A00_0000 | 32'(n_csr));  // CplD
        for (int k = 1; k < 2 * nb; k++) d.push_back(urnd());
        exp_csr.push_back(d);
        for (int k = 0; k < nb; k++) begin
          tx_csr.tdata  <= {d[2*k+1], d[2*k]};
          tx_csr.tlast  <= (k == nb - 1);
          tx_csr.tvalid <= 1'b1;
          @(posedge clk);
          while (!tx_csr.tready) @(posedge clk);
        end
        tx_csr.tvalid <= 1'b0;
        tx_csr.tlast  <= 1'b0;
        n_csr++;
      end
      else begin
        @(posedge clk);
      end
    end
  end

  // ---- Below: trn_bridge's way -------------------------------------------------

  initial begin
    tx_dn.tvalid = 1'b0;
    tx_dn.tlast  = 1'b0;
    tx_dn.tdata  = '0;
    tx_dn.tkeep  = '1;
    tx_dn.tuser  = '0;
    @(posedge rst_n);
    while (!stop) begin
      if ((urnd() % 4) == 0 && dn_free >= trn_words_t'(FREE_MIN)) begin
        automatic dws_t d;
        automatic int   nb = 2 + urnd() % (TRN_TLP_MAX_BEATS - 1);  // beats
        repeat (urnd() % 3) @(posedge clk);  // it decided a moment ago
        if ((urnd() % 8) == 0) begin  // an MRd of 2 DWs, 7E7Eh in DW1 tells whose it is
          nb = 2;
          d.push_back(32'h0000_0002);
          d.push_back(32'h7E7E_0000 | 32'(n_dn[15:0]));
          d.push_back(urnd() & ~32'h7);
          d.push_back(32'h0);
          n_dn_rd++;
        end
        else begin
          d.push_back(32'h7E00_0000 | 32'(n_dn));  // not a Memory TLP: tells the monitor whose it is
          for (int k = 1; k < 2 * nb; k++) d.push_back(urnd());
        end
        exp_dn.push_back(d);
        for (int k = 0; k < nb; k++) begin
          tx_dn.tdata  <= {d[2*k+1], d[2*k]};  // first DW in [31:0]
          dn_sof       <= (k == 0);
          tx_dn.tlast  <= (k == nb - 1);
          tx_dn.tvalid <= 1'b1;
          @(posedge clk);
          if (!tx_dn.tready) begin
            $error("below: beat %0d of TLP %0d lost (tready low)", k, n_dn);
            errors++;
          end
        end
        tx_dn.tvalid <= 1'b0;
        dn_sof       <= 1'b0;
        tx_dn.tlast  <= 1'b0;
        n_dn++;
      end
      else begin
        @(posedge clk);
      end
    end
  end

  // ---- The TL ------------------------------------------------------------------

  logic tl_mid = 1'b0;
  logic tl_sof;  // the beat on tx_tl is a TLP's first
  dws_t got;

  assign tl_sof = tx_tl.tvalid & ~tl_mid;

  // NP header credits: the host's left (CREDIT_LIMIT - CREDITS_CONSUMED), and
  // owed back; the requests sent to the TL not through its gate, and those
  // of them the TL counted (np_d: first beats of the last 2 clocks)
  bit         np_inf;
  int         np_left = 0, np_owed = 0, np_all = 0, np_tl = 0;
  int         n_rd_wait = 0;  // clocks a DMA MRd waited for a credit

  function automatic bit is_np(input logic [31:0] dw0);
    return tlp_class(tlp_kind(dw0_t'(dw0))) == FC_NP;
  endfunction

  always @(posedge clk) begin
    if (!rst_n) begin
      tx_tl.tready     <= 1'b0;
      tl_free          <= '0;
      np_inf           <= (seed % 4) == 3;
      np_left          <= 1 + int'(seed % 8);
    end
    else begin
      // NP header credits: a read passes the TL's gate now and then, the host
      // returns its credit later
      begin : np_model
        automatic bit sof_np = tx_tl.tvalid && tx_tl.tready && tl_sof && is_np(tx_tl.tdata[31:0]);
        automatic bit pass = (np_tl > 0) && (np_inf || np_left > 0) && ((urnd() % 4) == 0);
        automatic bit back = (np_owed > 0) && (stop || (urnd() % 16) == 0);
        automatic int space = np_left - np_tl;
        if (sof_np && !dut.conn && !np_inf && np_all + 1 > np_left) begin
          $error("TL: a DMA MRd sent without a credit: %0d requests ahead, %0d credits left", np_all, np_left);
          errors++;
        end
        np_d    <= {np_d[0], sof_np};
        np_all  <= np_all + int'(sof_np) - int'(pass);
        np_tl   <= np_tl + int'(np_d[0]) - int'(pass);
        np_left <= np_left - int'(pass && !np_inf) + int'(back);
        np_owed <= np_owed + int'(pass && !np_inf) - int'(back);
        fc_nph  <= (np_inf || space > 127) ? 8'h7F : (space < -128) ? 8'h80 : 8'(space);
        if (mrd_vld && !dut.rd_ok) n_rd_wait++;
      end
      // tl_free: a random walk around the thresholds, a step a clock at most;
      // once stopped, the queue empties: the drain sees room at once
      // The high band: CAP_LO to CAP_HI, entered at random in it; stopped, up to the top
      if ((urnd() % 256) == 0) hi_band <= ~hi_band;
      if (stop) begin
        tl_free <= trn_words_t'(Q_BEATS);
      end
      else if (hi_band && tl_free < trn_words_t'(CAP_LO)) begin
        tl_free <= trn_words_t'(CAP_LO + urnd() % (CAP_HI - CAP_LO + 1));
      end
      else if (!hi_band && tl_free > trn_words_t'(FREE_HI)) begin
        tl_free <= trn_words_t'(FREE_HI);
      end
      else if ((urnd() % 2) == 0) begin
        automatic int f  = int'(tl_free) + ((urnd() % 2) ? 1 : -1);
        automatic int lo = hi_band ? CAP_LO : FREE_LO;
        automatic int hi = hi_band ? CAP_HI : FREE_HI;
        tl_free <= trn_words_t'((f < lo) ? lo : (f > hi) ? hi : f);
      end
      if (wr_vld && wr_rdy && DMA_TX_BACKLOG != 0 && tl_free < trn_words_t'(CAP)) begin
        $error("TL: a MemWr picked with %0d beats free, below the backlog limit %0d", tl_free, CAP);
        errors++;
      end
      // a read below, now and then: after it, the TLP under way ends the
      // DMA's turn. One picked in this clock still counts as under way
      dn_req <= ((urnd() % 512) == 0) & ~stop;
      if (dn_req) begin
        n_dn_req++;
        dn_wait <= 1'b1;
        dn_tlps <= 0;
      end
      else if (dn_wait && (dn_free != '0 || (tx_dn.tvalid && dn_sof && tx_dn.tready))) begin
        dn_wait <= 1'b0;  // below's turn, or a TLP of theirs
      end
      else if (dn_wait && tx_tl.tvalid && tx_tl.tready && tl_sof && dut.st == dut.S_DMA) begin
        dn_tlps <= dn_tlps + 1;
        if (dn_tlps >= 1) begin
          $error("TL: a DMA TLP begun after the read below, beyond the one under way");
          errors++;
        end
      end
      // Bus Master Enable: clear now and then, for a short while
      if (bme ? ((urnd() % 2048) == 0) : ((urnd() % 32) == 0)) bme <= ~bme;
      bme_q <= bme;
      // a DMA TLP first shown now was picked last clock: Bus Master Enable was set then
      sof_wait <= tl_sof & ~tx_tl.tready;
      if (tl_sof && !sof_wait && !bme_q && !dut.conn && tx_tl.tdata[31:24] inside {8'h00, 8'h20, 8'h40, 8'h60}) begin
        $error("TL: a DMA TLP picked without Bus Master Enable: DW0 %h", tx_tl.tdata[31:0]);
        errors++;
      end
      if (tx_tl.tvalid && tx_tl.tready) begin
        got.push_back(tx_tl.tdata[31:0]);
        got.push_back(tx_tl.tdata[63:32]);
        tl_mid <= ~tx_tl.tlast;
        if (tx_tl.tlast) begin
          automatic dws_t e;
          automatic dws_t g = got;
          automatic string who;
          got.delete();
          if (g[0][31:24] == 8'h7E) begin
            who = "below";
            if (exp_dn.size() != 0) e = exp_dn.pop_front();
          end
          else if (g[0][31:24] == 8'h4A) begin
            who = "CplD";
            if (exp_csr.size() != 0) e = exp_csr.pop_front();
          end
          else if (g[1][31:16] == 16'h7E7E) begin
            who = "below's MRd";
            if (exp_dn.size() != 0) e = exp_dn.pop_front();
          end
          else if (g[0][30]) begin
            who = "MemWr";
            if (exp_wr.size() != 0) e = exp_wr.pop_front();
            if (g[0][29]) n_4dw++;
          end
          else begin
            who = "MRd";
            if (exp_mrd.size() != 0) e = exp_mrd.pop_front();
            if (g[0][29]) n_4dw++;
          end
          if (e.size() == 0) begin
            $error("TL: a %s TLP nobody sent", who);
            errors++;
          end
          else begin
            if (e.size() % 2) e.push_back(g[g.size()-1]);  // the last beat's unused DW
            if (g != e) begin
              $error("TL: %s TLP differs: got %0d DWs, DW0 %h; expected %0d DWs, DW0 %h", who, g.size(),
                     g[0], e.size(), e[0]);
              errors++;
            end
          end
          n_seen++;
        end
      end
      // the TL drops tready only between TLPs, while a largest TLP would not fit
      if ((tx_tl.tvalid && tx_tl.tready) ? !tx_tl.tlast : tl_mid) tx_tl.tready <= 1'b1;
      else tx_tl.tready <= (tl_free >= trn_words_t'(TRN_TLP_MAX_BEATS));
    end
  end

  initial begin
    if ($value$plusargs("seed=%d", seed)) begin
    end
    if ($value$plusargs("ops=%d", n_ops)) begin
    end
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
    fork
      wait (n_mrd + n_wr >= n_ops);
      begin
        repeat (100 * n_ops) @(posedge clk);
        $error("timeout: %0d of %0d DMA TLPs", n_mrd + n_wr, n_ops);
        errors++;
      end
    join_any
    stop = 1;
    repeat (400) @(posedge clk);
    if (exp_mrd.size() + exp_wr.size() + exp_dn.size() + exp_csr.size() != 0) begin
      $error("TLPs never seen: %0d MRd, %0d MemWr, %0d from below, %0d CplD", exp_mrd.size(), exp_wr.size(),
             exp_dn.size(), exp_csr.size());
      errors++;
    end
    $display("tb_dma_tx: seed %0d, %0d MRd, %0d MemWr, %0d CplD, %0d TLPs from below, %0d TLPs checked",
             seed, n_mrd, n_wr, n_csr, n_dn, n_seen);
    $display("tb_dma_tx: %0d-bit addresses, %0d DMA TLPs with a 4-DW header", DMA_ADDR_W, n_4dw);
    $display("tb_dma_tx: NP header credits %s, %0d MRds from below, DMA MRds waited %0d clocks for a credit",
             np_inf ? "infinite" : $sformatf("%0d", 1 + seed % 8), n_dn_rd, n_rd_wait);
    if (!np_inf && n_rd_wait == 0) begin
      $error("no DMA MRd waited for a credit");
      errors++;
    end
    if (PLUS_DMA_ADDR64 && n_4dw == 0) begin
      $error("no 4-DW header seen");
      errors++;
    end
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_dma_tx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
