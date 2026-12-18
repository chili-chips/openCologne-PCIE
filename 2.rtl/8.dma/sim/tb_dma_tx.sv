// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_tx: dma_tx between a TL model and a model of what sits below it.
//   - Below (trn_bridge's way): it starts a TLP only when free_words has
//     room for a largest one, 0 to 2 clocks after it looked, and then sends
//     it whole, whatever rdy says: a beat it sends while rdy is low is lost.
//   - The TL: rdy drops only between TLPs, while a largest TLP would not
//     fit; free_words walks at random around that threshold.
//   - The DMA: random MRds (2 to 128 DWs) and MemWrs (2 to 32 DWs, inside a
//     4 KB page, random data, random gaps in the data). With PLUS_DMA_ADDR64
//     (top_pkg; run-tx.sh --addr64) half of them at 4 GB or above: a 4-DW
//     header there, a 3-DW one below.
//   Every TLP on tx_tl must be whole and equal what its source sent, in the
//   source's order; no beat from below may be lost.
//==========================================================================

module tb_dma_tx
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import rnd_pkg::*;
;

  localparam int CLK_PERIOD = 10;
  localparam int MAX_DW = 128;
  localparam int CW = $clog2(MAX_DW) + 1;
  localparam int FREE_MIN = TRN_TLP_MAX_BEATS + 4;
  localparam int FREE_LO = TRN_TLP_MAX_BEATS - 16;  // free_words walks between these
  localparam int FREE_HI = TRN_TLP_MAX_BEATS + 40;
  // ... or around dma_tx's pacing: a MemWr starts only at FREE_WR or more
  localparam int FREE_MAX = (1 << TRN_TX_ADDR_W) - 1;
  localparam int FREE_WR = FREE_MAX - 2 * TRN_TLP_MAX_BEATS;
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
  logic          pause = 1'b0;  // random: no MRd or MemWr may start under it
  logic          pause_q = 1'b0;
  logic          bme = 1'b1;  // random too: no MRd or MemWr may start while it is clear
  logic          bme_q = 1'b1;
  logic          sof_wait = 1'b0;  // a header beat shown last clock, not taken
  int            n_paused = 0;
  bit            free_up = 0;  // free_words walks near the top: MemWrs may start
  trn_words_t    free_q = '0;
  int            n_paced = 0;  // clocks a MemWr waited for room
  logic          wd_vld = 1'b0;
  logic          wd_rdy;
  logic   [63:0] wd_dat = '0;

  trn_tx_if tx_tl ();
  trn_tx_if tx_dn ();
  trn_tx_if tx_csr ();

  dma_tx #(
      .MAX_DW (MAX_DW)
  ) dut (
      .clk          (clk),
      .rst_n        (rst_n),
      .requester_id (REQ_ID),
      .pause        (pause),
      .bme          (bme),
      .mrd_vld      (mrd_vld),
      .mrd_rdy      (mrd_rdy),
      .mrd_addr     (mrd_addr),
      .mrd_dw       (mrd_dw),
      .mrd_tag      (mrd_tag),
      .wr_vld       (wr_vld),
      .wr_rdy       (wr_rdy),
      .wr_addr      (wr_addr),
      .wr_dw        (wr_dw),
      .wd_vld       (wd_vld),
      .wd_rdy       (wd_rdy),
      .wd_dat       (wd_dat),
      .tx_csr       (tx_csr),
      .tx_tl        (tx_tl),
      .tx_dn        (tx_dn)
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

  // ---- dma_csr's CplDs: valid on every beat, each waits for rdy --------------------

  initial begin
    tx_csr.vld = 1'b0;
    tx_csr.sof = 1'b0;
    tx_csr.eof = 1'b0;
    tx_csr.dat = '0;
    @(posedge rst_n);
    while (!stop) begin
      if ((urnd() % 8) == 0) begin
        automatic dws_t d;
        automatic int   nb = 2 + urnd() % 9;  // 1 to 17 DWs of data
        d.push_back(32'h4A00_0000 | 32'(n_csr));  // CplD
        for (int k = 1; k < 2 * nb; k++) d.push_back(urnd());
        exp_csr.push_back(d);
        for (int k = 0; k < nb; k++) begin
          tx_csr.dat <= {d[2*k], d[2*k+1]};
          tx_csr.sof <= (k == 0);
          tx_csr.eof <= (k == nb - 1);
          tx_csr.vld <= 1'b1;
          @(posedge clk);
          while (!tx_csr.rdy) @(posedge clk);
        end
        tx_csr.vld <= 1'b0;
        tx_csr.sof <= 1'b0;
        tx_csr.eof <= 1'b0;
        n_csr++;
      end
      else begin
        @(posedge clk);
      end
    end
  end

  // ---- Below: trn_bridge's way -------------------------------------------------

  initial begin
    tx_dn.vld = 1'b0;
    tx_dn.sof = 1'b0;
    tx_dn.eof = 1'b0;
    tx_dn.dat = '0;
    @(posedge rst_n);
    while (!stop) begin
      if ((urnd() % 4) == 0 && tx_dn.free_words >= trn_words_t'(FREE_MIN)) begin
        automatic dws_t d;
        automatic int   nb = 2 + urnd() % (TRN_TLP_MAX_BEATS - 1);  // beats
        repeat (urnd() % 3) @(posedge clk);  // it decided a moment ago
        d.push_back(32'h7E00_0000 | 32'(n_dn));  // not a Memory TLP: tells the monitor whose it is
        for (int k = 1; k < 2 * nb; k++) d.push_back(urnd());
        exp_dn.push_back(d);
        for (int k = 0; k < nb; k++) begin
          tx_dn.dat <= {d[2*k], d[2*k+1]};  // TRN: first DW in [63:32]
          tx_dn.sof <= (k == 0);
          tx_dn.eof <= (k == nb - 1);
          tx_dn.vld <= 1'b1;
          @(posedge clk);
          if (!tx_dn.rdy) begin
            $error("below: beat %0d of TLP %0d lost (rdy low)", k, n_dn);
            errors++;
          end
        end
        tx_dn.vld <= 1'b0;
        tx_dn.sof <= 1'b0;
        tx_dn.eof <= 1'b0;
        n_dn++;
      end
      else begin
        @(posedge clk);
      end
    end
  end

  // ---- The TL ------------------------------------------------------------------

  logic tl_mid = 1'b0;
  dws_t got;

  always @(posedge clk) begin
    if (!rst_n) begin
      tx_tl.rdy        <= 1'b0;
      tx_tl.free_words <= '0;
    end
    else begin
      // free_words: a random walk around the TL's threshold, or now and then
      // around the pacing one, a step a clock at most; once stopped, up only,
      // near the top, so the drain sees room soon
      if ((urnd() % (free_up ? 2048 : 256)) == 0) free_up <= ~free_up;
      if ((urnd() % 2) == 0) begin
        automatic int f  = int'(tx_tl.free_words) + ((stop || (urnd() % 2)) ? 1 : -1);
        automatic int lo = (free_up || stop) ? FREE_WR - 24 : FREE_LO;
        automatic int hi = (free_up || stop) ? FREE_MAX : FREE_HI;
        tx_tl.free_words <= trn_words_t'((f < lo) ? lo : (f > hi) ? hi : f);
      end
      free_q <= tx_tl.free_words;
      if (wr_vld && !wr_rdy && tx_tl.free_words < trn_words_t'(FREE_WR)) n_paced++;
      // pause: long stretches, now and then
      if ((urnd() % 64) == 0) pause <= ~pause;
      pause_q <= pause;
      // Bus Master Enable: clear now and then, for a short while
      if (bme ? ((urnd() % 2048) == 0) : ((urnd() % 32) == 0)) bme <= ~bme;
      bme_q <= bme;
      if (pause_q) n_paused++;
      // a DMA TLP first shown now was picked last clock: pause was low then
      sof_wait <= tx_tl.vld & tx_tl.sof & ~tx_tl.rdy;
      if (tx_tl.vld && tx_tl.sof && !sof_wait && (pause_q || !bme_q) && tx_tl.dat[63:56] inside {8'h00, 8'h20, 8'h40, 8'h60}) begin
        $error("TL: a DMA TLP picked under pause or without Bus Master Enable: DW0 %h", tx_tl.dat[63:32]);
        errors++;
      end
      // pacing: a MemWr picked last clock had room for WR_AHEAD more TLPs
      if (tx_tl.vld && tx_tl.sof && !sof_wait && free_q < trn_words_t'(FREE_WR) &&
          tx_tl.dat[63:56] inside {8'h40, 8'h60}) begin
        $error("TL: a MemWr picked with free_words %0d, under %0d", free_q, FREE_WR);
        errors++;
      end
      if (tx_tl.vld && tx_tl.rdy) begin
        if (tx_tl.sof == tl_mid) begin
          $error("TL: sof %0d inside a TLP %0d", tx_tl.sof, tl_mid);
          errors++;
        end
        got.push_back(tx_tl.dat[63:32]);
        got.push_back(tx_tl.dat[31:0]);
        tl_mid <= ~tx_tl.eof;
        if (tx_tl.eof) begin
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
      // the TL drops rdy only between TLPs, while a largest TLP would not fit
      if ((tx_tl.vld && tx_tl.rdy) ? !tx_tl.eof : tl_mid) tx_tl.rdy <= 1'b1;
      else tx_tl.rdy <= (tx_tl.free_words >= trn_words_t'(TRN_TLP_MAX_BEATS));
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
    $display("tb_dma_tx: seed %0d, %0d MRd, %0d MemWr, %0d CplD, %0d TLPs from below, %0d TLPs checked, %0d clocks paused, %0d paced",
             seed, n_mrd, n_wr, n_csr, n_dn, n_seen, n_paused, n_paced);
    $display("tb_dma_tx: %0d-bit addresses, %0d DMA TLPs with a 4-DW header", DMA_ADDR_W, n_4dw);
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
