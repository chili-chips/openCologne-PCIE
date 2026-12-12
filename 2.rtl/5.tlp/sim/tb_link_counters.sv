// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_link_counters: link_counters against a model, every counter, every
//   clock. The counters start near the top (CNT_INIT), so each must wrap
//   from FFFF_FFFFh to 0 in the first half, which has no clear. Then random
//   clears, also in the clock of an event, which must not be lost. Random
//   events throughout; the LTSSM in and out of L0, the 8b/10b errors outside
//   it not counted; the buffer error as a level that stays high, counted once.
//==========================================================================

module tb_link_counters
  import pipe_pkg::*;
  import mac_pkg::*;
  import dll_pkg::*;
  import tl_pkg::*;
  import rnd_pkg::*;
;

  localparam logic [31:0] CNT_INIT = 32'hFFFF_FF80;  // 128 events to wrap

  int n_clk = 240000;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5ns clk = ~clk;

  ltssm_state_e ltssm_state = DETECT_QUIET;
  logic link_up = 1'b0;
  rx_status_e rx_status = RX_OK;
  logic rx_buf_err = 1'b0;
  logic bad_tlp = 1'b0, bad_dllp = 1'b0, replay_timeout = 1'b0, replay_rollover = 1'b0;
  dl_ev_t dl_ev = '0;
  logic [LINK_CNT_N-1:0] clr = '0;
  link_cnt_t cnt;

  link_counters #(
      .CNT_INIT(CNT_INIT)
  ) dut (
      .clk(clk), .rst_n(rst_n), .ltssm_state(ltssm_state), .link_up(link_up), .rx_status(rx_status),
      .rx_buf_err(rx_buf_err), .bad_tlp(bad_tlp), .bad_dllp(bad_dllp), .replay_timeout(replay_timeout),
      .replay_rollover(replay_rollover), .dl_ev(dl_ev), .clr(clr), .cnt(cnt)
  );

  // The model; the inputs a clock ago; the events and clears of the last
  // inputs, which the counters take a clock later (registered first)
  bit [31:0] m[12] = '{default: CNT_INIT};
  bit wrapped[12] = '{default: 0};
  int clears = 0, clr_ev = 0;  // clears, and those in the clock of an event
  int errors = 0;
  int clk_n = 0;
  bit l0_1 = 0, up_1 = 0, be_1 = 0, be_2 = 0;
  bit e_p[12] = '{default: 0}, c_p[12] = '{default: 0};
  rx_status_e st_1 = RX_OK;

  function automatic bit rnd(input int n);
    return (urnd() % n) == 0;
  endfunction

  always @(negedge clk) begin
    if (rst_n) begin
      automatic bit e[12];
      automatic bit l0;
      automatic link_cnt_t x;
      // what the last posedge made of the events and clears of two clocks ago
      x = cnt;
      for (int i = 0; i < 12; i++) begin
        automatic bit [31:0] g = 32'(x >> (32 * i));
        if (g != m[i]) begin
          if (errors < 10) $error("counter %0d: %08h, expected %08h", i, g, m[i]);
          errors++;
        end
      end
      // ... and the next one of those a clock ago
      for (int i = 0; i < 12; i++) begin
        if (c_p[i]) begin
          m[i] = 32'(e_p[i]);
          clears++;
          clr_ev += int'(e_p[i]);
        end
        else if (e_p[i]) begin
          m[i] = m[i] + 32'd1;
          if (m[i] == 0) wrapped[i] = 1;
        end
      end
      // new inputs, and their events
      clk_n++;
      if (rnd(12)) ltssm_state = rnd(3) ? DETECT_QUIET : rnd(2) ? RECOVERY_RCVRLOCK : L0;
      link_up         = (ltssm_state == L0) | (ltssm_state == RECOVERY_RCVRLOCK);
      rx_status       = rnd(8) ? DECODE_ERR : rnd(8) ? DISP_ERR : rnd(20) ? RX_DETECTED : RX_OK;
      if (rnd(rx_buf_err ? 30 : 60)) rx_buf_err = ~rx_buf_err;
      bad_tlp         = rnd(10);
      bad_dllp        = rnd(10);
      replay_timeout  = rnd(10);
      replay_rollover = rnd(10);
      dl_ev           = {rnd(10), rnd(10), rnd(10)};
      clr             = '0;
      if (clk_n > n_clk / 2) begin  // the second half: clears
        for (int i = 0; i < 12; i++) clr[i] = rnd(4000);
      end
      l0    = (ltssm_state == L0);
      e[0]  = l0_1 && !l0;
      e[1]  = up_1 && !link_up;
      e[2]  = l0_1 && st_1 == DECODE_ERR;
      e[3]  = l0_1 && st_1 == DISP_ERR;
      e[4]  = bad_tlp;
      e[5]  = bad_dllp;
      e[6]  = dl_ev.nak_sent;
      e[7]  = dl_ev.dup_tlp;
      e[8]  = dl_ev.nak_rcvd;
      e[9]  = replay_timeout;
      e[10] = replay_rollover;
      e[11] = up_1 && be_1 && !be_2;
      for (int i = 0; i < 12; i++) begin
        e_p[i] = e[i];
        c_p[i] = clr[i];
      end
      be_2 = be_1;
      be_1 = rx_buf_err;
      l0_1 = l0;
      up_1 = link_up;
      st_1 = rx_status;
    end
  end

  initial begin
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (n_clk) @(posedge clk);
    for (int i = 0; i < 12; i++) begin
      if (!wrapped[i]) begin
        $error("counter %0d did not wrap", i);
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
