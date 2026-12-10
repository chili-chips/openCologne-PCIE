// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   link_counters: what goes wrong on the link, counted. One 8-bit counter an
//   event, which stops at 255. Reset only by mac_rst_n (PERST#, and until
//   phy_rdy: the SerDes out of reset, pcie_top): a link that
//   drops takes the DLL, TL and SOC with it, not these, so the host can read
//   afterwards what happened. It reads and clears them in configuration space,
//   the Vendor-Specific Capability at A0h (config_space):
//
//     bits      A4h: PHY, LTSSM           A8h: DLL, receive   ACh: DLL, transmit
//     [7:0]     L0 left for Recovery      Bad TLPs            Naks received
//     [15:8]    link downs                Bad DLLPs           Replay Timer timeouts
//     [23:16]   words with a code error   Naks sent           REPLAY_NUM rollovers
//     [31:24]   ... a disparity error     duplicate TLPs      RX buffer errors
//
//   A code error is an 8b/10b symbol in no column. Both 8b/10b errors count
//   only in L0: while the link trains, errors are normal. A word is 8 symbols,
//   so several errors in one count once.
//==========================================================================

module link_counters
  import pipe_pkg::*;
  import mac_pkg::*;
  import dll_pkg::*;
  import tl_pkg::*;
(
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

  logic [LINK_CNT_N-1:0][7:0] cnt_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cnt_q <= '0;
    end
    else begin
      for (int i = 0; i < LINK_CNT_N; i++) begin
        if (clr[i]) begin
          cnt_q[i] <= {7'd0, ev[i]};  // an event in the same clock is not lost
        end
        else if (ev[i] && (cnt_q[i] != '1)) begin
          cnt_q[i] <= cnt_q[i] + 8'd1;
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
