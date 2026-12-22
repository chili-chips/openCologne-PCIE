// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   link_counters: five link events, counted for the host's link debugging.
//   AER (config_space) tells which errors happened; these tell how often.
//
//   Counters: 16 bits each, in link_cnt_t's order:
//     code_err        a word with an 8b/10b code or disparity error, in L0
//     nak_rcvd        a Nak received: the partner got one of our TLPs wrong
//     recovery        L0 left for Recovery: the link retrained
//     replay_timeout  our Replay Timer expired: no Ack in time
//     link_down       the MAC's link went down
//   They wrap, so the host takes differences mod 2^16 and need not clear
//   them; it reads them before 65,536 more events. A word is 8 symbols, so
//   several errors in one count once; errors while training are normal and
//   not counted.
//
//   Reset: only by mac_rst_n (PERST#, and until phy_rdy; clk_rst_gen). A
//   link that drops resets the DLL, TL and SOC, not these, so the host can
//   read afterwards what happened.
//
//   Access: the Vendor-Specific Capability at A0h, revision 4 (config_space),
//   two counters a DW from A4h. A write clears the counter under its byte
//   enables. The layout: 6.test/README.md, "The A0h register block".
//
//   Timing: events and clears are registered first, so each incrementer has
//   a clock to itself.
//==========================================================================

module link_counters
  import pipe_pkg::*;
  import mac_pkg::*;
  import dll_pkg::*;  // dl_ev_t, dl_err_t
  import tl_pkg::*;
#(
    // the counters out of reset: 0; a bench starts them near the top, to wrap
    parameter logic [15:0] CNT_INIT = '0
) (
    input  logic                          clk,
    input  logic                          rst_n,        // mac_rst_n

    input  ltssm_state_e                  ltssm_state,
    input  logic                          link_up,      // the MAC's
    input  rx_status_e                    rx_status,
    input  dl_ev_t                        dl_ev,        // the DLL's: nak_rcvd, a pulse each
    input  dl_err_t                       dl_err,       // ... replay_timeout, a pulse each

    input  logic         [LINK_CNT_N-1:0] clr,          // a counter's bit: to 0
    output link_cnt_t                     cnt
);

  logic       l0_q;
  logic       up_q;
  rx_status_e status_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l0_q     <= 1'b0;
      up_q     <= 1'b0;
      status_q <= RX_OK;
    end
    else begin
      l0_q     <= (ltssm_state == L0);
      up_q     <= link_up;
      status_q <= rx_status;
    end
  end

  // the events, in link_cnt_t's order
  logic [LINK_CNT_N-1:0] ev;
  logic [LINK_CNT_N-1:0] ev_q;
  logic [LINK_CNT_N-1:0] clr_q;
  logic                  unused;  // the DLL's other events and errors: not counted

  assign unused = ^{dl_ev, dl_err};

  assign ev = {
    up_q & ~link_up,
    dl_err.replay_timeout,
    l0_q & (ltssm_state == RECOVERY_RCVRLOCK),
    dl_ev.nak_rcvd,
    l0_q & ((status_q == DECODE_ERR) | (status_q == DISP_ERR))
  };

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ev_q  <= '0;
      clr_q <= '0;
    end
    else begin
      ev_q  <= ev;
      clr_q <= clr;
    end
  end

  logic [LINK_CNT_N-1:0][15:0] cnt_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cnt_q <= {LINK_CNT_N{CNT_INIT}};
    end
    else begin
      for (int i = 0; i < LINK_CNT_N; i++) begin
        if (clr_q[i]) begin
          cnt_q[i] <= {15'd0, ev_q[i]};  // an event in the same clock is not lost
        end
        else if (ev_q[i]) begin
          cnt_q[i] <= cnt_q[i] + 16'd1;  // wraps
        end
      end
    end
  end

  assign cnt = {16'h0000, cnt_q};

endmodule : link_counters

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 3, 2026
// -----------------------------------------------------------------------------
