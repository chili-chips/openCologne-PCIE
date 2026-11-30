// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   ep_sva: simulation-only assertions inside our EP (make EP=rtl, Verilator
//   --assert), bound into pcie_core. Nothing in the design reads them. Each
//   fails at the clock an open issue happens, not when the host's checker
//   later sees its effect, so a run reaches it whatever the timing:
//
//     SKP     in L0, the MAC sends an SKP Ordered Set on the PIPE at least
//             every 1538 + Max_Payload_Size (128) + 28 Symbol Times, 8 a
//             PCLK (4.2.7.1; #6)
//     SKP-MUX the SKP word the MAC's SKP generator sends (and took off its
//             queue) reaches the PIPE: no data, OS or IDLE in that cycle,
//             which ccfpga_tx_MAC's output mux puts first (#6)
//     REPLAY  a TLP in the retry buffer is Acked (the buffer empties) or
//             replayed within the REPLAY_TIMER limit: 711 Symbol Times at
//             2.5 GT/s x1 and 128 bytes, +100% (3.5.2.1, Table 3-4), plus
//             the TLP itself; the timer counts in L0 only (#3)
//     RELEASE an Ack that releases the TLP empties the retry buffer within
//             RELEASE_MAX PCLK, even when it comes during a replay: a lost
//             release replays an Acked TLP for ever (#3)
//     FCINIT  when the DLL enters DL_Active, the TL holds the TX credit
//             limits of P, NP and Cpl, taken in DL_Init: the DLL leaves
//             FC_INIT1 only with an InitFC of each type (3.2.1, 3.3.1)
//     RXBUSY  no STP that the DLL's RX ring (tlp_rx_buffer) has no room for:
//             it would be Naked. The ring takes an STP right after an END
//             (#4), and its reader forwards as fast as TLPs come in
//     IDLE    Configuration.Idle and Recovery.Idle go on to L0 only after
//             eight D0.0 data symbols in a row received since the state
//             began, across PCLK words (4.2.6.3.6, 4.2.6.4.5): not the body
//             of a TS2
//==========================================================================

module ep_sva (
    input logic pclk,
    input logic rst_n,      // mac_rst_n
    input logic l0,         // the LTSSM in L0
    input logic dl_active,  // the DLL in DL_Active
    input logic [63:0] tx_data,   // PIPE, MAC -> PHY
    input logic [ 7:0] tx_datak,
    input logic skp_gen,    // ccfpga_tx_MAC: the SKP generator's word, and the
    input logic tx_other,   // data, OS or IDLE its output mux puts first
    input logic buf_empty,  // the DLL's retry buffer
    input logic replay,     // the DLL replays the buffer
    input logic released,   // the DLL releases the buffer (an Ack of its TLP)
    input logic [2:0] fc_init,  // the TL's TX credit limits of P, NP, Cpl are set
    input logic rx_stp_busy,    // an STP tlp_rx_buffer has no room for
    input logic idle_state,     // the LTSSM in Configuration.Idle or Recovery.Idle
    input logic pre_l0,         // ... in PRE_L0, on its way to L0
    input logic [63:0] rx_data,   // the MAC's received word, aligned and descrambled
    input logic [ 7:0] rx_datak
);

  localparam int SKP_MAX    = (1538 + 128 + 28 + 7) / 8;     // PCLK
  localparam int REPLAY_MAX = (2 * 711 + 128 + 28 + 7) / 8;  // PCLK

  // An SKP symbol (K28.0) in the word
  logic skp;
  always_comb begin
    skp = 1'b0;
    for (int b = 0; b < 8; b++) skp |= tx_datak[b] && tx_data[8*b+:8] == 8'h1C;
  end

  a_skp :
  assert property (@(posedge pclk) disable iff (!rst_n || !l0)
      (skp || $rose(l0)) |-> ##[1:SKP_MAX] skp)
  else $error("**** SVA #6: no SKP Ordered Set from the EP's MAC on the PIPE for %0d PCLK (%0d Symbol Times) in L0",
              SKP_MAX, 8 * SKP_MAX);

  a_skp_mux :
  assert property (@(posedge pclk) disable iff (!rst_n) skp_gen |-> !tx_other)
  else $error("**** SVA #6: the MAC dropped an SKP Ordered Set: data, OS or IDLE in its cycle");

  a_replay :
  assert property (@(posedge pclk) disable iff (!rst_n || !l0 || !dl_active)
      ($fell(buf_empty) || $rose(replay) || ($rose(l0) && !buf_empty)) |->
      ##[1:REPLAY_MAX] (buf_empty || $rose(replay)))
  else $error("**** SVA #3: a TLP in the EP's retry buffer neither Acked nor replayed in %0d PCLK in L0",
              REPLAY_MAX);

  // a release held through a replay of the largest TLP (128 B, 20 PCLK) and
  // its start; double that
  localparam int RELEASE_MAX = 64;  // PCLK

  a_release :
  assert property (@(posedge pclk) disable iff (!rst_n || !dl_active)
      released |-> ##[1:RELEASE_MAX] buf_empty)
  else $error("**** SVA #3: an Ack released the EP's retry buffer, but it is not empty after %0d PCLK",
              RELEASE_MAX);

  a_fc_init :
  assert property (@(posedge pclk) disable iff (!rst_n) $rose(dl_active) |-> &fc_init)
  else $error("**** SVA FCINIT: DL_Active, but the TL has not taken the InitFC credit limits (Cpl, NP, P: %b)",
              fc_init);

  a_rx_stp_busy :
  assert property (@(posedge pclk) disable iff (!rst_n) !rx_stp_busy)
  else $error("**** SVA #4: an STP while the DLL's RX buffer still handles the TLP before: this TLP is lost");

  // Idle data symbol by symbol, symbol 0 first: the run in a row, and
  // whether it reached eight since the Idle state began
  int   idle_run;
  logic idle_seen;
  always_ff @(posedge pclk or negedge rst_n) begin
    if (!rst_n) begin
      idle_run  <= 0;
      idle_seen <= 1'b0;
    end
    else begin
      automatic int   n    = idle_state ? idle_run : 0;
      automatic logic seen = idle_state && idle_seen;
      for (int b = 0; b < 8; b++) begin
        n    = (rx_data[8*b+:8] == 8'h00 && !rx_datak[b]) ? n + 1 : 0;
        seen = seen || n >= 8;
      end
      idle_run  <= n;
      idle_seen <= seen;
    end
  end

  a_idle :
  assert property (@(posedge pclk) disable iff (!rst_n) (pre_l0 && $past(idle_state)) |-> $past(idle_seen))
  else $error("**** SVA IDLE: the LTSSM left an Idle state for L0 without eight Idle data symbols in a row");

endmodule: ep_sva

bind pcie_core ep_sva sva (
    .pclk     (pipe.pclk),
    .rst_n    (mac_rst_n),
    .l0       (mac.ltssm_state == mac_pkg::L0),
    .dl_active(dll.dl_state == DL_ACTIVE),
    .tx_data  (pipe.tx.data),
    .tx_datak (pipe.tx.kcode),
    .skp_gen  (u_mac.u_tx_mac.sending_skp),
    .tx_other (u_mac.u_tx_mac.sending_data || u_mac.u_tx_mac.o_sending_os || u_mac.u_tx_mac.sending_idle),
    .buf_empty(u_dll.g_vc[0].u_vc.retry_buffer_empty),
    .replay   (u_dll.g_vc[0].u_vc.tlp_retransmit_flag),
    .released (u_dll.g_vc[0].u_vc.tlp_released_flag),
    .fc_init  ({u_tl.u_fc_credit.tx_fc[2].init, u_tl.u_fc_credit.tx_fc[1].init,
                u_tl.u_fc_credit.tx_fc[0].init}),
    // an STP the ring had no room for
    .rx_stp_busy(u_dll.g_vc[0].u_vc.u_vc_rx.u_tlp_rx_buffer.stp_no_room),
    .idle_state (mac.ltssm_state == mac_pkg::CONFIG_IDLE || mac.ltssm_state == mac_pkg::RECOVERY_IDLE),
    .pre_l0     (mac.ltssm_state == mac_pkg::PRE_L0),
    .rx_data    (u_mac.u_rx_mac.assembled_sym.data),
    .rx_datak   (u_mac.u_rx_mac.assembled_sym.kcode)
);
