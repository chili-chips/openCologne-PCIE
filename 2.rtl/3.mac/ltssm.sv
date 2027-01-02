// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   ltssm: the Link Training and Status State Machine (PCIe 2.1, 4.2.6). It also
//   counts Ordered Sets received and sent, and time. mac_rx tells what came;
//   mac_tx is told what to send.
//
//   Counts: the first clock in a state (fresh) clears them, and no state is
//   left in it. What one state has counted never counts for the next.
//==========================================================================

module ltssm
  import top_pkg::*;
  import pipe_pkg::*;
  import mac_pkg::*;
#(
    // Detect.Quiet and Detect.Active timeout (4.2.6.1), see mac_top
    parameter int DETECT_TIMEOUT_US = MAC_DETECT_TIMEOUT_US
) (
    input  logic         clk,
    input  logic         rst_n,

    // PIPE
    input  logic         phy_status,
    input  rx_status_e   rx_status,
    input  logic         rx_elec_idle,
    input  logic         rx_valid,
    output power_state_e power_down,
    output logic         tx_detect_rx,
    output logic         tx_elec_idle,
    output logic         rx_polarity,

    // mac_rx
    input  rx_os_t       os,
    input  logic         idle,
    input  logic         skp,
    output logic         pkt_en,        // packets may come

    // mac_tx
    output tx_sel_e      tx_sel,
    output ts_num_t      tx_num,        // our Link and Lane number, Training Control
    output logic         dis_scr,       // the host has turned scrambling off, on both sides
    input  logic         sent,
    input  logic         eios_sent,     // ... an EIOS

    // the DLL
    input  logic         retrain,       // go from L0 to Recovery

    // the configuration space
    input  logic         ext_synch,     // Link Control: Extended Synch (below)
    output ltssm_state_e state,
    output logic         link_up
);

  localparam int CYCLE_TIME = 4 * DATA_BYTES;  // PCLK, ns
  localparam int TIMER_W    = 22;              // 48 ms, and a sign
  typedef logic [TIMER_W-1:0] timer_t;

  function automatic timer_t us(input int n);
    return timer_t'(n * 1000 / CYCLE_TIME - 1);
  endfunction

  ltssm_state_e next;
  logic  fresh;  // the first clock in a state
  logic  timeout;
  logic  in_idle;  // one of the two Idle states
  assign in_idle = (state == CONFIG_IDLE) | (state == RECOVERY_IDLE);

  // ---- The received Ordered Sets, as the state sees them -----------------------------
  // One count serves both kinds. An Ordered Set brings the state a step on (good),
  // or makes it give up (bad), or neither. Neither restarts the count, and so does
  // one of the other kind
  logic ours;  // Link and Lane number are those we send
  logic good, bad;
  logic       again;  // ... the same as the last one
  logic       last_bad;
  logic [2:0] cnt;  // so many in a row, modulo 8
  logic       enough;  // with this one: eight, or two
  logic got, got_bad;  // enough of them, and held
  logic       seen;  // one of them at least
  logic [7:0] link_num;  // the host's numbers
  logic [7:0] lane_num;

  // The same as comparing with tx_num, but the state picks between two
  // compares at the end: a shorter path to next
  assign ours = (tx_num.link_pad ? (os.link == K_PAD) : (os.link == link_num))
              & (tx_num.lane_pad ? (os.lane == K_PAD) : (os.lane == lane_num));

  always_comb begin
    good   = 1'b0;
    bad    = 1'b0;
    enough = (cnt == 3'd1);
    unique case (state)
      POLLING_ACTIVE, RECOVERY_RCVRLOCK: begin
        good   = (os.ts1 | os.ts2) & ours;
        enough = (cnt == 3'd7);
      end
      POLLING_CONFIG, CONFIG_COMPLETE: begin
        good   = os.ts2 & ours;
        enough = (cnt == 3'd7);
      end
      CONFIG_LINKWIDTH_START: begin  // the host gives a Link number
        good = os.ts1 & (os.link != K_PAD) & (os.lane == K_PAD);
      end
      CONFIG_LINKWIDTH_ACCEPT: begin  // ... and a Lane number
        good = os.ts1 & (os.link == link_num) & (os.lane != K_PAD);
        bad  = os.ts1 & (os.link == K_PAD) & (os.lane == K_PAD);
      end
      CONFIG_LANENUM_ACCEPT: begin
        good = os.ts2 & ours;
        bad  = os.ts1 & (os.link == K_PAD) & (os.lane == K_PAD);
      end
      L0:            good = (os.ts1 | os.ts2) & ours;
      RECOVERY_RCVRCFG: begin
        good   = os.ts2 & ours;
        bad    = os.ts1 & ~ours;
        enough = (cnt == 3'd7);
      end
      RECOVERY_IDLE: bad = os.ts1 & (os.lane == K_PAD);
      default:       ;
    endcase
    again = (cnt != '0)
          & (bad == last_bad)
          & ((state != CONFIG_LINKWIDTH_START) | (os.link == link_num));
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cnt      <= '0;
      last_bad <= 1'b0;
      got      <= 1'b0;
      got_bad  <= 1'b0;
      seen     <= 1'b0;
      link_num <= '0;
      lane_num <= '0;
    end
    else begin
      if (good || bad) begin
        cnt      <= again ? cnt + 1'b1 : 3'd1;
        last_bad <= bad;
        seen     <= 1'b1;
        got      <= got | (good & again & enough);
        got_bad  <= got_bad | (bad & again & enough);
      end
      else if (os.valid || !rx_valid) begin
        cnt <= '0;
      end
      if (idle && in_idle) begin
        seen <= 1'b1;
        got  <= 1'b1;
      end
      if (fresh) begin
        cnt     <= '0;
        got     <= 1'b0;
        got_bad <= 1'b0;
        seen    <= 1'b0;
      end
      if (good && (state == CONFIG_LINKWIDTH_START)) begin
        link_num <= os.link;
      end
      if (good && (state == CONFIG_LINKWIDTH_ACCEPT)) begin
        lane_num <= os.lane;
      end
    end
  end

  // ---- Hot Reset and Disable Link from the host ---------------------------------------
  // Required of an Upstream Port: two TS1 in a row with the bit; for Hot Reset also
  // with our Link and Lane numbers (4.2.6.4.4, 4.2.6.11; 4.2.6.3.1)
  logic last_hr, last_dl;  // the last Ordered Set was such a TS1
  logic hr2, dl2;
  // In Disabled, and in Hot Reset on its way to Detect: our EIOS went, and we are
  // electrically idle (4.2.4.2: an EIOS before every electrical idle; 4.2.6.9)
  logic eidle;
  logic rx_quiet;  // ... and so has the host been since
  logic eios_rcvd;  // Disabled: the host's EIOS came

  assign hr2 = os.ts1 & os.hot_reset & ours & last_hr;
  assign dl2 = os.ts1 & os.dis_link & last_dl;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      last_hr   <= 1'b0;
      last_dl   <= 1'b0;
      eidle     <= 1'b0;
      rx_quiet  <= 1'b0;
      eios_rcvd <= 1'b0;
    end
    else begin
      if (os.valid) begin
        last_hr <= os.ts1 & os.hot_reset & ours;
        last_dl <= os.ts1 & os.dis_link;
      end
      if ((state != DISABLED) && (state != HOT_RESET)) begin
        eidle     <= 1'b0;
        rx_quiet  <= 1'b0;
        eios_rcvd <= 1'b0;
      end
      else begin
        eidle     <= eidle | eios_sent;
        rx_quiet  <= rx_quiet | (eidle & rx_elec_idle);
        eios_rcvd <= eios_rcvd | os.eios;
      end
    end
  end

  // ---- What we have sent ------------------------------------------------------------
  // "After receiving one": the one under way then does not count, hence one more
  logic [10:0] to_send;
  logic        all_sent;
  assign       all_sent = (to_send == '0);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      to_send <= '0;
    end
    else if (fresh || (!seen && (state != POLLING_ACTIVE) && (state != DISABLED))) begin
      unique case (state)
        POLLING_ACTIVE:             to_send <= 11'd1024;
        // Extended Synch: at least 1024 TS1 before Recovery.RcvrCfg (4.2.6.4.1),
        // so an analyzer on the line can lock. Else none are counted here
        RECOVERY_RCVRLOCK:          to_send <= ext_synch ? 11'd1024 : 11'd0;
        CONFIG_IDLE, RECOVERY_IDLE: to_send <= 11'(16 / DATA_BYTES + 1);  // 16 symbols
        default:                    to_send <= 11'd17;
      endcase
    end
    else if (sent && !all_sent) begin
      to_send <= to_send - 1'b1;
    end
  end

  // ---- Time ---------------------------------------------------------------------------
  // In L0 the timer runs from SKP to SKP
  timer_t timer;
  assign timeout = timer[TIMER_W-1];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      timer <= us(DETECT_TIMEOUT_US);
    end
    // Hot Reset: the host's two TS1 with the bit start its 2 ms again (4.2.6.11)
    else if (fresh || ((state == L0) && skp) || ((state == HOT_RESET) && hr2)) begin
      unique case (state)
        DETECT_QUIET, DETECT_ACTIVE:                               timer <= us(DETECT_TIMEOUT_US);
        POLLING_ACTIVE, CONFIG_LINKWIDTH_START, RECOVERY_RCVRLOCK: timer <= us(24_000);
        POLLING_CONFIG, RECOVERY_RCVRCFG:                          timer <= us(48_000);
        L0:                                                        timer <= us(128);
        default:                                                   timer <= us(2_000);
      endcase
    end
    else if (!timeout) begin
      timer <= timer - 1'b1;
    end
  end

  // 2 us (our choice):
  // - Detect.Quiet: the line settles between two receiver detections, also while
  //   the host already sends. 4.2.6.1.1 has no minimum at 2.5 GT/s.
  // - L0: no symbol lock (RxValid)
  localparam int SHORT_W = $clog2(2_000 / CYCLE_TIME);
  logic [SHORT_W:0] short_cnt;
  logic             short_over;
  assign            short_over = short_cnt[SHORT_W];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      short_cnt <= '0;
    end
    else if (fresh || !((state == DETECT_QUIET) || ((state == L0) && !rx_valid))) begin
      short_cnt <= '0;
    end
    else if (!short_over) begin
      short_cnt <= short_cnt + 1'b1;
    end
  end

  // ---- The PHY ------------------------------------------------------------------------
  // PhyStatus (#12, README.md#waiting-for-the-phy-phystatus): high from reset until
  // the PHY is ready (PIPE 7.1, 8.2), then a pulse as each power-state change (8.3.1)
  // or receiver detection (8.7) ends. Nothing new is asked before it
  logic phy_up;  // the PHY is out of reset
  logic phy_p0;  // the power state it is in: P0, or P1
  logic want_p0;  // the one we ask for
  logic phy_ready;

  always_comb begin
    unique case (state)
      DETECT_QUIET, DETECT_ACTIVE: want_p0 = 1'b0;
      POLLING_P0:                  want_p0 = ~fresh;  // TxDetectRx is low a clock before (8.7)
      default:                     want_p0 = 1'b1;
    endcase
  end

  always_comb begin  // if/else: Icarus takes no ?: of enum values (#18)
    if (want_p0) begin
      power_down = P0;
    end
    else begin
      power_down = P1;
    end
  end

  assign tx_detect_rx = (state == DETECT_ACTIVE);
  assign tx_elec_idle = (state == DETECT_QUIET)
                      | (state == DETECT_ACTIVE)
                      | (state == POLLING_P0)
                      | eidle;
  assign phy_ready = phy_up & (phy_p0 == want_p0);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      phy_up <= 1'b0;
      phy_p0 <= 1'b0;  // P1 after reset
    end
    else if (!phy_up) begin
      phy_up <= ~phy_status;
    end
    else if (phy_status) begin  // a detection's pulse changes nothing: P1 is there and asked for
      phy_p0 <= want_p0;
    end
  end

  // ---- Held through more than one state -------------------------------------------------
  // idle_to_rlock_transitioned (4.2.6.3.6, 4.2.6.4.4): an Idle state's timeout has
  // gone to Recovery.RcvrLock once. The next such timeout goes to Detect (#34)
  logic idle_to_rlock;
  logic last_dis;  // the last TS2 in Configuration.Complete had Disable Scrambling

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      idle_to_rlock <= 1'b0;
      last_dis      <= 1'b0;
      dis_scr       <= 1'b0;
      rx_polarity   <= 1'b0;
      link_up       <= 1'b0;
    end
    else begin
      // Set on an Idle state's timeout, without next (a long path). Where
      // the timeout goes elsewhere it changes nothing: to Detect it is set
      // already; L0, Disabled and Hot Reset reach an Idle state only
      // through L0 or Detect, which clear it. got_bad goes to Configuration
      if ((state == L0) || (state == DETECT_QUIET)) begin
        idle_to_rlock <= 1'b0;
      end
      else if (in_idle && !fresh && timeout && !got_bad) begin
        idle_to_rlock <= 1'b1;
      end

      // Two TS2 in a row with the bit (4.2.6.3.5.2). Held until Detect, or a new
      // Configuration (#10)
      if ((state == DETECT_QUIET) || (state == CONFIG_LINKWIDTH_START)) begin
        dis_scr  <= 1'b0;
        last_dis <= 1'b0;
      end
      else if ((state == CONFIG_COMPLETE) && os.valid) begin
        last_dis <= os.ts2 & os.dis_scr;
        dis_scr  <= dis_scr | (os.ts2 & os.dis_scr & last_dis);
      end

      // Polarity (4.2.4.4, required): set in Polling (4.2.5.2, 4.2.6.2.3), kept
      // after (4.2.6.10.2). Our choice: Detect clears it, so an inverted-looking
      // TS after noise does not hold for good (U3)
      if (state == DETECT_QUIET) begin
        rx_polarity <= 1'b0;
      end
      else if (os.inv && ((state == POLLING_ACTIVE) || (state == POLLING_CONFIG))) begin
        rx_polarity <= 1'b1;
      end

      // LinkUp (Table 4-7) holds through Recovery, and through a Configuration
      // from it (#46): the DLL and all above keep their state, so the host need not
      // enumerate us again. Detect, Hot Reset and Disabled end it; DL_Down then resets
      // the DLL, and the TL with the configuration space (4.2.6.11, 4.2.6.9, 2.9.1)
      if (state == L0) begin
        link_up <= 1'b1;
      end
      else if ((state == DETECT_QUIET)
               || (state == POLLING_ACTIVE)
               || (state == HOT_RESET)
               || (state == DISABLED)) begin
        link_up <= 1'b0;
      end
    end
  end

  // ---- What we send, in each state -------------------------------------------------------
  // Disabled and Hot Reset: their TS1 are done (os_done). Never on the first
  // clock: to_send and the timer still hold the state before's counts then
  logic  os_done;
  assign os_done = ~fresh & ((state == DISABLED) ? all_sent : timeout);

  always_comb begin
    unique case (state)
      POLLING_ACTIVE, CONFIG_LINKWIDTH_START, CONFIG_LINKWIDTH_ACCEPT, CONFIG_LANENUM_ACCEPT,
      RECOVERY_RCVRLOCK:
      tx_sel = TX_TS1;
      POLLING_CONFIG, CONFIG_COMPLETE, RECOVERY_RCVRCFG: tx_sel = TX_TS2;
      L0: tx_sel = TX_DATA;
      // TS1 with Hot Reset; at the timeout an EIOS (4.2.6.11, 4.2.4.2)
      HOT_RESET: begin
        if (!os_done) begin
          tx_sel = TX_TS1;
        end
        else begin
          tx_sel = TX_EIOS;
        end
      end
      // 16 to 32 TS1 with Disable Link, an EIOS, electrical idle (4.2.6.9)
      DISABLED: begin
        if (!os_done) begin
          tx_sel = TX_TS1;
        end
        else if (!eidle) begin
          tx_sel = TX_EIOS;
        end
        else begin
          tx_sel = TX_IDLE;
        end
      end
      default: tx_sel = TX_IDLE;
    endcase
  end

  // PAD until we have the number. We send the Link number back from
  // Linkwidth.Accept on, the Lane number from Lanenum.Accept on (4.2.6.3)
  always_comb begin
    unique case (state)
      POLLING_ACTIVE, POLLING_CONFIG, CONFIG_LINKWIDTH_START: begin
        tx_num.link_pad = 1'b1;
        tx_num.lane_pad = 1'b1;
      end
      CONFIG_LINKWIDTH_ACCEPT: begin
        tx_num.link_pad = 1'b0;
        tx_num.lane_pad = 1'b1;
      end
      default: begin
        tx_num.link_pad = 1'b0;
        tx_num.lane_pad = 1'b0;
      end
    endcase
    tx_num.link      = tx_num.link_pad ? K_PAD : link_num;
    tx_num.lane      = tx_num.lane_pad ? K_PAD : lane_num;
    tx_num.hot_reset = (state == HOT_RESET);  // 4.2.6.11
    tx_num.dis_link  = (state == DISABLED);  // 4.2.6.9
  end

  // The host sends packets as soon as it is in L0, maybe before we are. So the
  // Idle states take them (#37). Recovery.RcvrLock takes what was on its way
  // when we left L0 (4.2.6.4.1, note b)
  always_comb begin
    unique case (state)
      L0, CONFIG_IDLE, RECOVERY_IDLE, RECOVERY_RCVRLOCK: pkt_en = 1'b1;
      default:                                           pkt_en = 1'b0;
    endcase
  end

  // ---- The states ---------------------------------------------------------------------------
  // Upstream lanes of a x1 link at 2.5 GT/s (4.2.6). Left out, for a minimal
  // endpoint: Polling.Compliance, Loopback, L0s, L1, L2, Recovery.Speed
  always_comb begin
    next = state;
    if (!fresh) begin
      unique case (state)
        DETECT_QUIET: begin
          if ((timeout | ~rx_elec_idle) & phy_ready & short_over) begin
            next = DETECT_ACTIVE;
          end
        end
        DETECT_ACTIVE: begin  // PhyStatus ends the detection, RxStatus is its result (4.2.6.1.2)
          if (phy_status & (rx_status == RX_DETECTED)) begin
            next = POLLING_P0;
          end
          else if (phy_status | timeout) begin
            next = DETECT_QUIET;
          end
        end
        POLLING_P0: begin  // in P0, we may leave electrical idle; our limit: 2 ms
          if (phy_ready) begin
            next = POLLING_ACTIVE;
          end
          else if (timeout) begin
            next = DETECT_QUIET;
          end
        end
        POLLING_ACTIVE: begin
          if (got & all_sent) begin
            next = POLLING_CONFIG;
          end
          else if (timeout) begin
            next = DETECT_QUIET;
          end
        end
        POLLING_CONFIG: begin
          if (got & all_sent) begin
            next = CONFIG_LINKWIDTH_START;
          end
          else if (timeout) begin
            next = DETECT_QUIET;
          end
        end
        CONFIG_LINKWIDTH_START: begin
          if (dl2) begin  // required (4.2.6.3.1)
            next = DISABLED;
          end
          else if (got) begin
            next = CONFIG_LINKWIDTH_ACCEPT;
          end
          else if (timeout) begin
            next = DETECT_QUIET;
          end
        end
        // No Lanenum.Wait (x1): its 2 ms timeout is Lanenum.Accept's
        CONFIG_LINKWIDTH_ACCEPT: begin
          if (got) begin
            next = CONFIG_LANENUM_ACCEPT;
          end
          else if (got_bad | timeout) begin
            next = DETECT_QUIET;
          end
        end
        CONFIG_LANENUM_ACCEPT: begin
          if (got) begin
            next = CONFIG_COMPLETE;
          end
          else if (got_bad | timeout) begin
            next = DETECT_QUIET;
          end
        end
        CONFIG_COMPLETE: begin
          if (got & all_sent) begin
            next = CONFIG_IDLE;
          end
          else if (timeout) begin
            next = DETECT_QUIET;
          end
        end
        CONFIG_IDLE, RECOVERY_IDLE: begin
          // Recovery.Idle, required of an Upstream Port (4.2.6.4.4)
          if (dl2 & (state == RECOVERY_IDLE)) begin
            next = DISABLED;
          end
          else if (hr2 & (state == RECOVERY_IDLE)) begin
            next = HOT_RESET;
          end
          else if (got & all_sent) begin
            next = L0;
          end
          else if (got_bad) begin
            next = CONFIG_LINKWIDTH_START;
          end
          else if (timeout & idle_to_rlock) begin
            next = DETECT_QUIET;
          end
          else if (timeout) begin
            next = RECOVERY_RCVRLOCK;
          end
        end
        // 4.2.6.5. Required: a TS1 or TS2 from the host; we take two.
        // "If directed to this state": REPLAY_NUM rolled over in the DLL (3.5.2.1).
        // Optional (#48, README.md#a-receiver-gone-deaf-in-l0): no symbol lock for
        // 2 us, or no SKP Ordered Set for 128 us
        L0:
        if (got | retrain | short_over | timeout) begin
          next = RECOVERY_RCVRLOCK;
        end
        // On the timeout, one TS with our numbers is enough to go to Configuration,
        // not to Detect (4.2.6.4.1, #46)
        RECOVERY_RCVRLOCK: begin
          if (got & all_sent) begin
            next = RECOVERY_RCVRCFG;
          end
          else if (timeout & seen) begin
            next = CONFIG_LINKWIDTH_START;
          end
          else if (timeout) begin
            next = DETECT_QUIET;
          end
        end
        RECOVERY_RCVRCFG: begin
          if (got & all_sent) begin
            next = RECOVERY_IDLE;
          end
          else if (got_bad & all_sent) begin
            next = CONFIG_LINKWIDTH_START;
          end
          else if (timeout) begin
            next = DETECT_QUIET;
          end
        end
        // Not directed (4.2.6.11): held while the host's TS1 with Hot Reset come,
        // then 2 ms; Detect once our EIOS went
        HOT_RESET:
        if (os_done & eidle) begin
          next = DETECT_QUIET;
        end
        // 4.2.6.9, for a Downstream component (us). An EIOS sent and received:
        // Detect when the host leaves electrical idle. No EIOS from it: Detect
        // after 2 ms
        DISABLED:
        if ((eios_rcvd & rx_quiet & ~rx_elec_idle) | (timeout & ~eios_rcvd)) begin
          next = DETECT_QUIET;
        end
        default: next = DETECT_QUIET;
      endcase
    end
  end

  // fresh compares two flops, not next with state: next is a long path.
  // last_state's reset value differs from state's, so the first clock is fresh
  ltssm_state_e last_state;  // the state a clock ago
  assign fresh = (state != last_state);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state      <= DETECT_QUIET;
      last_state <= DISABLED;
    end
    else begin
      state      <= next;
      last_state <= state;
    end
  end

endmodule : ltssm

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
