// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_link_counters: link_counters against a model, all five counters,
//   every clock. They start near the top (CNT_INIT), so each must wrap from
//   FFFFh to 0 in the first half, which has no clear. Then random clears,
//   also in the clock of an event, which must not be lost. Random events
//   throughout; the LTSSM in and out of L0, the 8b/10b errors outside it not
//   counted; the reserved half of ACh always 0.
//==========================================================================

module tb_link_counters
  import pipe_pkg::*;
  import mac_pkg::*;
  import dll_pkg::*;
  import tl_pkg::*;
  import rnd_pkg::*;
;

  localparam logic [15:0] CNT_INIT = 16'hFF80;  // 128 events to wrap

  int n_clk = 240000;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5ns clk = ~clk;

  ltssm_state_e ltssm_state = DETECT_QUIET;
  logic link_up = 1'b0;
  rx_status_e rx_status = RX_OK;
  logic nak_rcvd = 1'b0, replay_timeout = 1'b0;
  logic [LINK_CNT_N-1:0] clr = '0;
  link_cnt_t cnt;

  link_counters #(
      .CNT_INIT(CNT_INIT)
  ) dut (
      .clk(clk), .rst_n(rst_n), .ltssm_state(ltssm_state), .link_up(link_up), .rx_status(rx_status),
      .dl_ev(dl_ev_t'{nak_rcvd: nak_rcvd, default: 1'b0}),
      .dl_err(dl_err_t'{replay_timeout: replay_timeout, default: 1'b0}), .clr(clr), .cnt(cnt)
  );

  localparam int N = LINK_CNT_N;
  localparam string NAME[N] = '{"code errors", "Naks received", "Recoveries", "replay timeouts", "link downs"};

  // The model; the inputs a clock ago; the events and clears of the last
  // inputs, which the counters take a clock later (registered first)
  bit [15:0] m[N] = '{default: CNT_INIT};
  bit wrapped[N] = '{default: 0};
  int clears = 0, clr_ev = 0;  // clears, and those in the clock of an event
  int errors = 0;
  int clk_n = 0;
  bit l0_1 = 0, up_1 = 0;
  bit e_p[N] = '{default: 0}, c_p[N] = '{default: 0};
  rx_status_e st_1 = RX_OK;

  function automatic bit rnd(input int n);
    return (urnd() % n) == 0;
  endfunction

  always @(negedge clk) begin
    if (rst_n) begin
      automatic bit e[N];
      automatic bit [15:0] g[N];
      // what the last posedge made of the events and clears of two clocks ago
      g = '{cnt.code_err, cnt.nak_rcvd, cnt.recovery, cnt.replay_timeout, cnt.link_down};
      for (int i = 0; i < N; i++) begin
        if (g[i] != m[i]) begin
          if (errors < 10) $error("%s: %04h, expected %04h", NAME[i], g[i], m[i]);
          errors++;
        end
      end
      if (cnt.rsvd != 16'h0) begin
        if (errors < 10) $error("ACh [31:16]: %04h, expected 0", cnt.rsvd);
        errors++;
      end
      // ... and the next one of those a clock ago
      for (int i = 0; i < N; i++) begin
        if (c_p[i]) begin
          m[i] = 16'(e_p[i]);
          clears++;
          clr_ev += int'(e_p[i]);
        end
        else if (e_p[i]) begin
          m[i] = m[i] + 16'd1;
          if (m[i] == 0) wrapped[i] = 1;
        end
      end
      // new inputs, and their events
      clk_n++;
      if (rnd(12)) ltssm_state = rnd(3) ? DETECT_QUIET : rnd(2) ? RECOVERY_RCVRLOCK : L0;
      link_up        = (ltssm_state == L0) | (ltssm_state == RECOVERY_RCVRLOCK);
      rx_status      = rnd(8) ? DECODE_ERR : rnd(8) ? DISP_ERR : rnd(20) ? RX_DETECTED : RX_OK;
      nak_rcvd       = rnd(10);
      replay_timeout = rnd(10);
      clr            = '0;
      if (clk_n > n_clk / 2) begin  // the second half: clears
        for (int i = 0; i < N; i++) clr[i] = rnd(4000);
      end
      e[0] = l0_1 && (st_1 == DECODE_ERR || st_1 == DISP_ERR);
      e[1] = nak_rcvd;
      e[2] = l0_1 && ltssm_state == RECOVERY_RCVRLOCK;
      e[3] = replay_timeout;
      e[4] = up_1 && !link_up;
      for (int i = 0; i < N; i++) begin
        e_p[i] = e[i];
        c_p[i] = clr[i];
      end
      l0_1 = (ltssm_state == L0);
      up_1 = link_up;
      st_1 = rx_status;
    end
  end

  initial begin
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (n_clk) @(posedge clk);
    for (int i = 0; i < N; i++) begin
      if (!wrapped[i]) begin
        $error("%s did not wrap", NAME[i]);
        errors++;
      end
    end
    if (clr_ev == 0) begin
      $error("no clear in the clock of an event (%0d clears)", clears);
      errors++;
    end
    $display("%0d clears, %0d of them with an event", clears, clr_ev);
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_link_counters

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 3, 2026
// -----------------------------------------------------------------------------
