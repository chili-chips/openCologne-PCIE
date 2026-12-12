// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   link_counters: what goes wrong on the link, counted. One 32-bit counter an
//   event, which wraps: the host takes differences mod 2^32 and need not clear
//   them (at an event every clock, 31.25 MHz, a counter wraps in 137 s). Reset
//   only by mac_rst_n (PERST#, and until phy_rdy: the SerDes out of reset,
//   pcie_top): a link that drops takes the DLL, TL and SOC with it, not these,
//   so the host can read afterwards what happened. It reads them in
//   configuration space, the Vendor-Specific Capability at A0h, revision 2
//   (config_space), a DW each; a write to a counter's DW clears it:
//
//     A4h  L0 left for Recovery          BCh  Naks sent
//     A8h  link downs                    C0h  duplicate TLPs
//     ACh  words with a code error       C4h  Naks received
//     B0h  ... with a disparity error    C8h  Replay Timer timeouts
//     B4h  Bad TLPs                      CCh  REPLAY_NUM rollovers
//     B8h  Bad DLLPs                     D0h  RX buffer errors
//
//   A code error is an 8b/10b symbol in no column. Both 8b/10b errors count
//   only in L0: while the link trains, errors are normal. A word is 8 symbols,
//   so several errors in one count once.
//
//   The events and the clears are registered first, so a counter's 32-bit
//   incrementer has a clock to itself. An event in the clock of a clear is not
//   lost: the counter starts at 1.
//==========================================================================

module link_counters
  import pipe_pkg::*;
  import mac_pkg::*;
  import dll_pkg::*;
  import tl_pkg::*;
#(
    // the counters out of reset: 0; a bench starts them near the top, to wrap
    parameter logic [31:0] CNT_INIT = '0
) (
    input  logic                          clk,
    input  logic                          rst_n,            // mac_rst_n

    input  ltssm_state_e                  ltssm_state,
    input  logic                          link_up,          // the MAC's
    input  rx_status_e                    rx_status,
    input  logic                          rx_buf_err,       // a level, until the buffer's reset
    input  logic                          bad_tlp,          // the DLL's, dl_err: a pulse each
    input  logic                          bad_dllp,
    input  logic                          replay_timeout,
    input  logic                          replay_rollover,
    input  dl_ev_t                        dl_ev,

    input  logic         [LINK_CNT_N-1:0] clr,              // a counter's bit: to 0
    output link_cnt_t                     cnt
);

  logic       l0;
  logic       l0_q;
  logic       up_q;
  logic       buf_err_q;
  logic       buf_err_q2;
  rx_status_e status_q;

  assign l0 = (ltssm_state == L0);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l0_q       <= 1'b0;
      up_q       <= 1'b0;
      buf_err_q  <= 1'b0;
      buf_err_q2 <= 1'b0;
      status_q   <= RX_OK;
    end
    else begin
      l0_q       <= l0;
      up_q       <= link_up;
      buf_err_q  <= rx_buf_err;
      buf_err_q2 <= buf_err_q;
      status_q   <= rx_status;
    end
  end

  // the events, in link_cnt_t's order
  logic [LINK_CNT_N-1:0] ev;

  assign ev = {
    up_q & buf_err_q & ~buf_err_q2,
    replay_rollover,
    replay_timeout,
    dl_ev.nak_rcvd,
    dl_ev.dup_tlp,
    dl_ev.nak_sent,
    bad_dllp,
    bad_tlp,
    l0_q & (status_q == DISP_ERR),
    l0_q & (status_q == DECODE_ERR),
    up_q & ~link_up,
    l0_q & ~l0
  };

  logic [LINK_CNT_N-1:0] ev_q;
  logic [LINK_CNT_N-1:0] clr_q;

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

  logic [LINK_CNT_N-1:0][31:0] cnt_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cnt_q <= {LINK_CNT_N{CNT_INIT}};
    end
    else begin
      for (int i = 0; i < LINK_CNT_N; i++) begin
        if (clr_q[i]) begin
          cnt_q[i] <= {31'd0, ev_q[i]};  // an event in the same clock is not lost
        end
        else if (ev_q[i]) begin
          cnt_q[i] <= cnt_q[i] + 32'd1;  // wraps
        end
      end
    end
  end

  assign cnt = cnt_q;

endmodule : link_counters

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 3, 2026
// -----------------------------------------------------------------------------
