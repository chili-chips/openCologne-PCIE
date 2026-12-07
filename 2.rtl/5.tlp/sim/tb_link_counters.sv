// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_link_counters: link_counters against a model, every counter, every
//   clock. Random events, dense enough that counters reach 255 and must stop
//   there; random clears, also in the clock of an event, which must not be
//   lost; the LTSSM in and out of L0, the 8b/10b errors outside it not
//   counted; the buffer error as a level that stays high, counted once.
//==========================================================================

module tb_link_counters
  import pipe_pkg::*;
  import mac_pkg::*;
  import dll_pkg::*;
  import tl_pkg::*;
  import rnd_pkg::*;
;

  int          n_clk = 200000;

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

  link_counters dut (
      .clk(clk), .rst_n(rst_n), .ltssm_state(ltssm_state), .link_up(link_up), .rx_status(rx_status),
      .rx_buf_err(rx_buf_err), .bad_tlp(bad_tlp), .bad_dllp(bad_dllp), .replay_timeout(replay_timeout),
      .replay_rollover(replay_rollover), .dl_ev(dl_ev), .clr(clr), .cnt(cnt)
  );

  // The model, and the inputs a clock or two ago
  int m[12] = '{default: 0};
  int top[12] = '{default: 0};  // the highest each reached
  int errors = 0;
  bit l0_1 = 0, up_1 = 0, be_1 = 0, be_2 = 0;
  rx_status_e st_1 = RX_OK;

  function automatic bit rnd(input int n);
    return (urnd() % n) == 0;
  endfunction

  always @(negedge clk) begin
    if (rst_n) begin
      automatic bit e[12];
      automatic bit l0;
      automatic link_cnt_t x;
      // what the last posedge made of the inputs set a clock ago
      x = cnt;
      for (int i = 0; i < 12; i++) begin
        automatic int g = int'(8'(x >> (8 * i)));
        if (g != m[i]) begin
          if (errors < 10) $error("counter %0d: %0d, expected %0d", i, g, m[i]);
          errors++;
        end
      end
      // new inputs, then what the next posedge makes of them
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
      for (int i = 0; i < 12; i++) clr[i] = rnd(40000);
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
        if (clr[i]) m[i] = int'(e[i]);
        else if (e[i] && m[i] < 255) m[i]++;
        if (m[i] > top[i]) top[i] = m[i];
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
      if (top[i] != 255) begin
        $error("counter %0d only reached %0d", i, top[i]);
        errors++;
      end
    end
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
