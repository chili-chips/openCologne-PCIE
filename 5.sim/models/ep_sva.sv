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
//             every 1538 + Max_Payload_Size (128; 512 when set) + 28 Symbol Times, 8 a
//             PCLK (4.2.7.1; #6)
//     SKP-OUT a SKP Ordered Set the MAC takes for sent is on the PIPE (#6)
//     REPLAY  while TLPs sent are not Acked, an Ack releases one or a replay
//             starts within the REPLAY_TIMER limit: 711 Symbol Times at
//             2.5 GT/s x1 and 128 bytes, 1248 at 256, 1677 at 512, +100% (3.5.2.1, Table 3-4), plus
//             the TLP itself; the timer counts in L0 only (#3)
//     RELEASE RELEASE_MAX PCLK after an Ack came in, no TLP up to it starts
//             any more, even when it came during a replay: a lost release
//             replays an Acked TLP for ever (#3, #42)
//     FCINIT  when the DLL enters DL_Active, the TL holds the TX credit
//             limits of P, NP and Cpl, taken in DL_Init: the DLL leaves
//             FC_INIT1 only with an InitFC of each type (3.2.1, 3.3.1)
//     RXFULL  no TLP the TL takes (commits) lost a word to a full queue: the
//             credits see to that. A TLP the DLL drops never commits: one
//             longer than any credit allows (line noise, a missing END) may
//             fill the queue, its words go with it
//     IDLE    Configuration.Idle and Recovery.Idle go on to L0 only after
//             eight D0.0 data symbols in a row received since the state
//             began, across PCLK words (4.2.6.3.6, 4.2.6.4.5): not the body
//             of a TS2
//     #10     Disable Scrambling, once set by the partner's TS2, stays set
//             until Detect or a new Configuration (4.2.6.3.5); run with
//             make SCRAMBLE=0, where the RC sets it
//     #7      in Polling, Configuration and Recovery the MAC sends ordered
//             sets only, word by word: no TS cut short, no data or empty
//             word next to an SKP (4.2.7.1)
//==========================================================================

module ep_sva (
    input logic pclk,
    input logic rst_n,      // mac_rst_n
    input logic l0,         // the LTSSM in L0
    input logic dl_active,  // the DLL in DL_Active
    input logic [63:0] tx_data,   // PIPE, MAC -> PHY
    input logic [ 7:0] tx_datak,
    input logic skp_due,    // mac_tx: a SKP Ordered Set is due
    input logic [1:0] mps,  // Max_Payload_Size in use: 0 128, 1 256, 2 512 (dll_mps_e)
    input logic all_acked,  // every TLP the DLL sent is Acked
    input logic replay,     // the DLL replays the buffer
    input logic released,   // an Ack or Nak releases TLPs
    input logic tlp_start,  // a TLP starts
    input logic [11:0] tlp_seq,   // ... its sequence number
    input logic [11:0] ackd_seq,  // the last one Acked
    input logic [2:0] fc_init,  // the TL's TX credit limits of P, NP, Cpl are set
    input logic [1:0] rx_full,    // P, NP queue: a received word finds it full, and is lost
    input logic       rx_start,   // ... a TLP's first word is written: what was not committed goes
    input logic [1:0] rx_commit,  // ... a TLP is committed: the TL takes it
    input logic idle_state,     // the LTSSM in Configuration.Idle or Recovery.Idle
    input logic [63:0] rx_data,   // the MAC's received word, descrambled
    input logic [ 7:0] rx_datak,
    input logic dis_scr,        // the MAC's Disable Scrambling (Training Control bit 3)
    input logic dis_scr_clear,  // the LTSSM in Detect.Quiet or a new Configuration
    input logic os_state,       // the LTSSM in Polling, Configuration or Recovery, not an Idle state
    input logic tx_meet         // tlp_tx: cpl_gen's TLP passes the gate, a user TLP waiting at it
);

  localparam int SKP_MAX    = (1538 + 128 + 28 + 7) / 8;     // PCLK
  localparam int SKP_MAX_512 = (1538 + 512 + 28 + 7) / 8;  // at Max_Payload_Size 512
  localparam int REPLAY_MAX = (2 * 711 + 128 + 28 + 7) / 8;  // PCLK, at Max_Payload_Size 128
  localparam int REPLAY_MAX_256 = (2 * 1248 + 256 + 28 + 7) / 8;  // at 256
  localparam int REPLAY_MAX_512 = (2 * 1677 + 512 + 28 + 7) / 8;  // at 512

  // An SKP symbol (K28.0) in the word
  logic skp;
  always_comb begin
    skp = 1'b0;
    for (int b = 0; b < 8; b++) skp |= tx_datak[b] && tx_data[8*b+:8] == 8'h1C;
  end

  a_skp :
  assert property (@(posedge pclk) disable iff (!rst_n || !l0 || mps == 2'd2)
      (skp || $rose(l0)) |-> ##[1:SKP_MAX] skp)
  else $error("**** SVA #6: no SKP Ordered Set from the EP's MAC on the PIPE for %0d PCLK (%0d Symbol Times) in L0",
              SKP_MAX, 8 * SKP_MAX);

  // at Max_Payload_Size 512 a TLP under way holds the SKP back longer (4.2.7.1)
  a_skp_512 :
  assert property (@(posedge pclk) disable iff (!rst_n || !l0 || mps != 2'd2)
      (skp || $rose(l0)) |-> ##[1:SKP_MAX_512] skp)
  else $error("**** SVA #6: no SKP Ordered Set from the EP's MAC on the PIPE for %0d PCLK (%0d Symbol Times) in L0",
              SKP_MAX_512, 8 * SKP_MAX_512);

  a_skp_out :
  assert property (@(posedge pclk) disable iff (!rst_n) $fell(skp_due) |-> skp)
  else $error("**** SVA #6: the MAC dropped an SKP Ordered Set: it is not on the PIPE");

  a_replay :
  assert property (@(posedge pclk) disable iff (!rst_n || !l0 || !dl_active || mps != 2'd0)
      ($fell(all_acked) || ((released || $rose(replay) || $rose(l0)) && !all_acked)) |->
      ##[1:REPLAY_MAX] (all_acked || released || $rose(replay)))
  else $error("**** SVA #3: a TLP in the EP's retry buffer neither Acked nor replayed in %0d PCLK in L0",
              REPLAY_MAX);

  a_replay_256 :
  assert property (@(posedge pclk) disable iff (!rst_n || !l0 || !dl_active || mps != 2'd1)
      ($fell(all_acked) || ((released || $rose(replay) || $rose(l0)) && !all_acked)) |->
      ##[1:REPLAY_MAX_256] (all_acked || released || $rose(replay)))
  else $error("**** SVA #3: a TLP in the EP's retry buffer neither Acked nor replayed in %0d PCLK in L0",
              REPLAY_MAX_256);

  a_replay_512 :
  assert property (@(posedge pclk) disable iff (!rst_n || !l0 || !dl_active || mps != 2'd2)
      ($fell(all_acked) || ((released || $rose(replay) || $rose(l0)) && !all_acked)) |->
      ##[1:REPLAY_MAX_512] (all_acked || released || $rose(replay)))
  else $error("**** SVA #3: a TLP in the EP's retry buffer neither Acked nor replayed in %0d PCLK in L0",
              REPLAY_MAX_512);

  // an Ack may meet a TLP that starts; after that, TLP ackd_seq and those
  // before it are gone
  localparam int RELEASE_MAX = 4;  // PCLK
  logic [11:0] ackd_old;  // ackd_seq RELEASE_MAX PCLK ago
  logic [RELEASE_MAX-1:0][11:0] ackd_hist;
  assign ackd_old = ackd_hist[RELEASE_MAX-1];
  always_ff @(posedge pclk) begin
    if (!rst_n || !dl_active) ackd_hist <= '1;  // none Acked
    else ackd_hist <= {ackd_hist[RELEASE_MAX-2:0], ackd_seq};
  end

  a_release :
  assert property (@(posedge pclk) disable iff (!rst_n || !dl_active)
      tlp_start |-> (12'(ackd_old - tlp_seq) >= 12'd2048))
  else $error("**** SVA #3: the EP sends TLP %0d again, %0d is Acked since %0d PCLK or more", tlp_seq, ackd_old,
              RELEASE_MAX);

  a_fc_init :
  assert property (@(posedge pclk) disable iff (!rst_n) $rose(dl_active) |-> &fc_init)
  else $error("**** SVA FCINIT: DL_Active, but the TL has not taken the InitFC credit limits (Cpl, NP, P: %b)",
              fc_init);

  // the words lost since the TLP being written began, per queue
  logic [1:0] rx_lost;
  always_ff @(posedge pclk) begin
    if (!rst_n) rx_lost <= '0;
    else rx_lost <= ((rx_start || |rx_commit) ? 2'b00 : rx_lost) | rx_full;
  end

  a_rx_full :
  assert property (@(posedge pclk) disable iff (!rst_n) !(|(rx_commit & (rx_lost | rx_full))))
  else $error("**** SVA RXFULL: the TL takes a TLP that lost a word to a full queue, though the credits should see to that");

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
  assert property (@(posedge pclk) disable iff (!rst_n) (l0 && $past(idle_state)) |-> $past(idle_seen))
  else $error("**** SVA IDLE: the LTSSM left an Idle state for L0 without eight Idle data symbols in a row");

  a_dis_scr :
  assert property (@(posedge pclk) disable iff (!rst_n) $fell(dis_scr) |-> $past(dis_scr_clear))
  else $error("**** SVA #10: the MAC turned Disable Scrambling off outside Detect and a new Configuration");

  // Ordered sets only, word by word on the PIPE, in Polling, Configuration
  // and Recovery (not their Idle states), from the EP's first TS there and
  // 4 PCLK into the state (the TX pipeline): a TS's first half (COM in symbol
  // 0), its second half (ten TS1 or TS2 identifiers, symbols 8 to 15), or a
  // K word of two 4-symbol ordered sets (COM and three SKP, IDL or FTS)
  logic [4:0] os_state_d;  // os_state in this PCLK and the four before
  logic       os_check;
  logic       ts_half;  // the last word was a TS's first half
  logic       ts_synced;  // a TS seen since the check began
  logic       w_first, w_second, w_k;

  function automatic logic os4(input logic [31:0] d);
    return d[7:0] == 8'hBC && d[15:8] == d[23:16] && d[15:8] == d[31:24]
        && (d[15:8] == 8'h1C || d[15:8] == 8'h7C || d[15:8] == 8'h3C);
  endfunction

  assign os_check = &os_state_d;
  assign w_first  = tx_datak[0] && tx_data[7:0] == 8'hBC && tx_datak != 8'hFF;
  assign w_second = tx_datak == 8'h00 && (tx_data == {8{8'h4A}} || tx_data == {8{8'h45}});
  assign w_k      = tx_datak == 8'hFF && os4(tx_data[31:0]) && os4(tx_data[63:32]);

  always_ff @(posedge pclk or negedge rst_n) begin
    if (!rst_n) begin
      os_state_d <= '0;
      ts_half    <= 1'b0;
      ts_synced  <= 1'b0;
    end
    else begin
      os_state_d <= {os_state_d[3:0], os_state};
      ts_half    <= os_check && w_first;
      ts_synced  <= os_check && (ts_synced || w_first);
    end
  end

  a_tx_os :
  assert property (@(posedge pclk) disable iff (!rst_n)
      (os_check && ts_synced) |-> (ts_half ? w_second : (w_first || w_k)))
  else $error("**** SVA #7: in Polling, Configuration or Recovery the MAC sent a word that is no part of an ordered set (word %h, K %b)",
              tx_data, tx_datak);

  // Not an assertion, a count: the clocks of pci_eerie's arbiter race window,
  // in which its TX arbiter lost the user's beat (tlp_tx SIM_RACE). The
  // host's cfg race (CFG_RACE) should hit it often
  int unsigned tx_meets = 0;
  always_ff @(posedge pclk) begin
    if (tx_meet) tx_meets <= tx_meets + 1;
  end
  final begin
    if (tx_meets) $display("ep_sva: tlp_tx: cpl_gen's TLP took the slot %0d times with a user TLP waiting at the gate", tx_meets);
  end

endmodule : ep_sva

bind pcie_core ep_sva sva (
    .pclk     (pipe.pclk),
    .rst_n    (mac_rst_n),
    .l0       (mac.ltssm_state == mac_pkg::L0),
    .dl_active(dll.dl_state == DL_ACTIVE),
    .tx_data  (pipe.tx.data),
    .tx_datak (pipe.tx.kcode),
    .skp_due  (mac.skp_due),
    .mps      (dll.mps),
    .all_acked(u_dll.u_retry.all_acked),
    .replay   (u_dll.u_retry.replay),
    .released (u_dll.u_retry.released),
    .tlp_start(u_dll.u_tx.tlp_sending && u_dll.u_retry.at_first),
    .tlp_seq  (u_dll.u_retry.tx_seq),
    .ackd_seq (u_dll.u_retry.ackd_seq),
    .fc_init  ({u_tl.u_tx.fc[2].init, u_tl.u_tx.fc[1].init,
                u_tl.u_tx.fc[0].init}),
    .rx_full    ({u_tl.u_np_queue.we && u_tl.u_np_queue.full, u_tl.u_p_queue.we && u_tl.u_p_queue.full}),
    .rx_start   (u_tl.q_start && |u_tl.q_we),
    .rx_commit  ({u_tl.u_np_queue.commit, u_tl.u_p_queue.commit}),
    .idle_state (mac.ltssm_state == mac_pkg::CONFIG_IDLE || mac.ltssm_state == mac_pkg::RECOVERY_IDLE),
    .rx_data    (mac.rx.data),
    .rx_datak   (mac.rx.kcode),
    .dis_scr     (u_mac.dis_scr),
    .dis_scr_clear(mac.ltssm_state == mac_pkg::DETECT_QUIET || mac.ltssm_state == mac_pkg::CONFIG_LINKWIDTH_START),
    .os_state   (!(mac.ltssm_state inside {mac_pkg::DETECT_QUIET, mac_pkg::DETECT_ACTIVE, mac_pkg::POLLING_P0,
                                           mac_pkg::CONFIG_IDLE, mac_pkg::L0, mac_pkg::RECOVERY_IDLE})
                 && !pipe.tx_elec_idle),  // Disabled: idle after its EIOS
    .tx_meet    (u_tl.u_tx.start && u_tl.u_tx.cand == 1'b0 && u_tl.u_tx.app_go)  // cand SRC_INT
);

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 2, 2026
// -----------------------------------------------------------------------------
