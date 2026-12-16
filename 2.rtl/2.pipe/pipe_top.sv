// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   pipe_top: the PIPE, between the MAC and the SerDes. The SerDes does the 8b/10b
//   coding and finds COM; here are the power states P0 and P1, receiver detection,
//   RxValid and RxStatus, and the RX resets that keep the receiver listening. The
//   data go straight through, 64 bits a PCLK.
//==========================================================================

module pipe_top
  import top_pkg::*;
  import pipe_pkg::*;
(
    pipe_if.phy        pipe,

    // the SerDes
    input  logic       clk,             // its PLL clock at the word rate, 31.25 MHz: PCLK
    input  logic       tx_reset_done,
    output serdes_tx_t tx,
    input  logic       rx_detect_done,  // held until the next detection is asked for
    input  logic       rx_present,
    input  serdes_rx_t rx,
    input  logic       rx_aligned,      // symbol lock
    output logic       rx_align,        // look for COM
    input  logic       rx_elec_idle,
    input  logic       rx_buf_err,      // held until the buffer's reset
    output logic       rx_buf_reset,
    output logic       rx_eqa_reset,    // each runs the later RX reset stages after it:
    output logic       rx_cdr_reset     // EQA, CDR, PCS, buffer
);

  // ---- From the SerDes ------------------------------------------------------------------
  // BEWARE FIXME (#35, #58): CC_SERDES has no timing model in nextpnr, so a timing PASS
  // says nothing about the paths from its ports into the fabric. Its RX outputs come
  // from rising-edge RX_CLK_I flops (PCLK), so each one is taken first by a falling-edge
  // flop here: half a clock after it changes, wherever the placer puts that flop, and
  // the paths on from it are timed. The rising edge after takes the same word as
  // before: no latency is added. The technique of the TX side (below). Only what changes
  // in use; RxElecIdle is asynchronous and has its own synchronizer (ei_meta, ei_sync)
  serdes_rx_t rx_q;
  logic       rx_aligned_q;
  logic       rx_buf_err_q;
  logic       rx_detect_done_q;
  logic       rx_present_q;
  logic       tx_reset_done_q;

  always_ff @(negedge clk or negedge pipe.reset_n) begin
    if (!pipe.reset_n) begin
      rx_q             <= '0;
      rx_aligned_q     <= 1'b0;
      rx_buf_err_q     <= 1'b0;
      rx_detect_done_q <= 1'b0;
      rx_present_q     <= 1'b0;
      tx_reset_done_q  <= 1'b0;
    end
    else begin
      rx_q             <= rx;
      rx_aligned_q     <= rx_aligned;
      rx_buf_err_q     <= rx_buf_err;
      rx_detect_done_q <= rx_detect_done;
      rx_present_q     <= rx_present;
      tx_reset_done_q  <= tx_reset_done;
    end
  end

  // ---- Power states and receiver detection (PIPE 7.1, 8.2, 8.3.1, 8.7) ------------------
  typedef enum logic [2:0] {
    S_RESET    = 3'd0,  // until the SerDes TX is out of reset
    S_P1       = 3'd1,
    S_DETECT   = 3'd2,  // receiver detection under way
    S_DETECTED = 3'd3,  // ... over, until the MAC takes TxDetectRx back
    S_P0       = 3'd4,
    S_TO_P1    = 3'd5   // the transmitter goes to electrical idle
  } state_e;

  // PhyStatus is high from reset on, then a pulse as each request is done
  state_e           state;
  logic             phy_status;
  rx_status_e       det_status;  // the last detection's result
  logic             done_q;
  logic             done;  // its rise: the level may still be the last detection's
  logic       [9:0] cnt;  // clocks in S_DETECT or S_TO_P1
  logic             in_p0;

  assign in_p0 = (state == S_P0);
  assign done  = rx_detect_done_q & ~done_q;

  always_ff @(posedge clk or negedge pipe.reset_n) begin
    if (!pipe.reset_n) begin
      state      <= S_RESET;
      phy_status <= 1'b1;
      det_status <= RX_OK;
      done_q     <= 1'b0;
      cnt        <= '0;
    end
    else begin
      done_q     <= rx_detect_done_q;
      phy_status <= 1'b0;
      cnt        <= '0;
      unique case (state)
        S_RESET: begin
          phy_status <= ~tx_reset_done_q;
          if (tx_reset_done_q) begin
            state <= S_P1;
          end
        end
        S_P1: begin
          if (pipe.power_down == P0) begin
            state      <= S_P0;
            phy_status <= 1'b1;
          end
          else if (pipe.tx_detect_rx) begin
            state <= S_DETECT;
          end
        end
        // A SerDes that does not answer in 1023 clocks, 33 us (it takes about 1.5):
        // "detected" (#53). With nobody there, Polling times out and asks again
        S_DETECT: begin
          cnt <= cnt + 1'b1;
          if (done || (cnt == '1)) begin
            state      <= S_DETECTED;
            phy_status <= 1'b1;
            det_status <= RX_OK;
            if (!done || rx_present_q) begin
              det_status <= RX_DETECTED;
            end
          end
        end
        S_DETECTED: begin
          if (!pipe.tx_detect_rx) begin
            state <= S_P1;
          end
        end
        S_P0: begin
          if (pipe.power_down == P1) begin
            state <= S_TO_P1;
          end
        end
        // ... once the line is idle, the words given before all out (below); 8 clocks at most
        S_TO_P1: begin
          cnt <= cnt + 1'b1;
          if ((cnt[1] & tx.elec_idle) | cnt[3]) begin
            state      <= S_P1;
            phy_status <= 1'b1;
          end
        end
        default: state <= S_RESET;
      endcase
    end
  end

  // ---- To the SerDes --------------------------------------------------------------------
  // BEWARE FIXME (#35): nextpnr does not time the CC_SERDES ports, so the TX inputs come from
  // falling-edge flops: they change half a clock before the SerDes samples them,
  // wherever the placer puts them, and no latency is added (Goran Mahovlic's find)
  //
  // TxElecIdle in P0 follows the data (required: PIPE 7.1 8.16, 8.19; Base 2.1 4.2.4.2):
  // the words given before it, the EIOS last, all go out first. The SerDes idles its pins
  // at once (TX_ELEC_IDLE_I), but a word reaches them 4.5 clocks after it was given (its
  // TX buffer and serializer), so in P0 TxElecIdle waits: 5 clocks to idle, the last word
  // out whole; 4 clocks back, the first word given out whole. On the way to P1 too (an EIOS
  // just before Detect), then PhyStatus
  logic        [4:0] ei_q;  // TxElecIdle 1 to 5 clocks ago

  // Error injection (PLUS_ERR_INJ): a symbol the MAC marks bad goes as INJ_CODE10[7:0],
  // phy_top bypasses the encoder for it; 0 without PLUS_ERR_INJ
  // (plain vectors: Icarus takes no variable part-select of a struct member)
  pipe_flags_t       bad;
  pipe_data_t        bad_data;
  always_comb begin
    bad      = PLUS_ERR_INJ ? pipe.tx_bad : '0;
    bad_data = pipe.tx.data;
    for (int b = 0; b < DATA_BYTES; b++) begin
      if (bad[b]) begin
        bad_data[8*b+:8] = INJ_CODE10[7:0];
      end
    end
  end

  always_ff @(negedge clk or negedge pipe.reset_n) begin
    if (!pipe.reset_n) begin
      tx.sym       <= '0;
      tx.bad       <= '0;
      tx.elec_idle <= 1'b1;
      tx.detect_rx <= 1'b0;
      ei_q         <= '1;
    end
    else begin
      tx.sym       <= {bad_data, pipe.tx.kcode};
      tx.bad       <= bad;
      ei_q         <= {ei_q[3:0], pipe.tx_elec_idle};
      // high outside P0: the MAC's part (8.3.1)
      tx.elec_idle <= (in_p0 | (state == S_TO_P1)) ? (ei_q[4] & ei_q[3]) : pipe.tx_elec_idle;
      tx.detect_rx <= (state == S_DETECT);
    end
  end

  // ---- RxValid --------------------------------------------------------------------------
  // Symbol lock for 8 clocks, and an elastic buffer that is all right. If it over- or
  // underflowed, its data is undefined until its reset (DS1001, 2.5.6.8), so it
  // gets one (#52). The SerDes takes RX_BUF_RESET_TIME for that, 3 * 9 clocks with our
  // prescaler, and a few to take the flag back, so we look at it again 48 clocks
  // later: RxValid is low for 1.8 us, and the link need not go to Recovery for it
  logic [5:0] wait_cnt;
  logic       near_end;
  assign      near_end = ~(|wait_cnt[5:3]);

  // ---- The receiver, kept listening (our choice) ----------------------------------------
  // - The equaliser (RX_EN_EQA) adapts, then locks (RX_EQA_LOCK_CFG). From reset, or after
  //   a long electrical idle, it may have locked on a line nobody drove: 8 us after the
  //   signal comes, it starts again (the EQA reset).
  // - COM alignment is off once aligned, so a false COM from a bit error during the search
  //   leaves a wrong symbol boundary with symbol lock held: every word an error. 4 words
  //   with errors in 16 clocks, with symbol lock in P0, look for COM again, for 1024
  //   clocks. A COM on the right boundary changes nothing.
  // - No symbol lock for 131 us with a signal: the CDR reset, again every 131 us.
  //   Without, the receiver could stay deaf until the LTSSM gave up on the link.
  // RxElecIdle is asynchronous to PCLK (PIPE 7.1, RxElecIdle): the SerDes drives
  // RX_EI_EN_O from its reference clock (checkrtl, run-lint.sh). 2 PCLK flops (our
  // choice), for this block and the MAC; idle in reset
  logic ei_meta, ei_sync;
  logic align_req;  // look for COM, on the rising edge; rx_align gives it to the SerDes

  always_ff @(posedge clk or negedge pipe.reset_n) begin
    if (!pipe.reset_n) begin
      ei_meta <= 1'b1;
      ei_sync <= 1'b1;
    end
    else begin
      ei_meta <= rx_elec_idle;
      ei_sync <= ei_meta;
    end
  end

  logic [ 8:0] sig_cnt;  // clocks since ei_sync last changed, at most 511
  logic        idle_q;
  logic        eqa_armed;  // after reset, and after 2 us of electrical idle
  logic [ 3:0] win_cnt;  // a window of 16 clocks
  logic [ 2:0] err_cnt;  // words with an error in it, at most 7
  logic        err_word;
  logic [ 9:0] align_cnt;  // clocks to look for COM
  logic [11:0] dog_cnt;  // clocks with a signal and no symbol lock
  assign       err_word = (|rx_q.dec_err) | (|rx_q.disp_err);

  always_ff @(posedge clk or negedge pipe.reset_n) begin
    if (!pipe.reset_n) begin
      sig_cnt      <= '0;
      idle_q       <= 1'b1;
      eqa_armed    <= 1'b1;
      rx_eqa_reset <= 1'b0;
      win_cnt      <= '0;
      err_cnt      <= '0;
      align_cnt    <= '0;
      dog_cnt      <= '0;
      rx_cdr_reset <= 1'b0;
    end
    else begin
      idle_q       <= ei_sync;
      sig_cnt      <= (ei_sync != idle_q) ? 9'd0 : sig_cnt + {8'd0, ~&sig_cnt};
      // sig_cnt counts the level since the last clock's. The pulse: 8 clocks, at 8.2 us
      rx_eqa_reset <= eqa_armed & ~ei_sync & ~idle_q & (sig_cnt[8:3] == 6'h20);
      if (ei_sync && idle_q && sig_cnt[6]) begin
        eqa_armed <= 1'b1;
      end
      else if (!ei_sync && (sig_cnt[8:3] == 6'h21)) begin  // the pulse is over
        eqa_armed <= 1'b0;
      end

      win_cnt <= win_cnt + 1'b1;
      // errors with symbol lock: before it, they are no news
      err_cnt <= ((win_cnt == '0) | ~in_p0 | ~rx_aligned_q) ? 3'd0
                                                         : err_cnt + {2'd0, err_word & ~&err_cnt};
      if (!in_p0) begin
        align_cnt <= '0;
      end
      else if (err_cnt[2]) begin
        align_cnt <= '1;
      end
      else if (align_cnt != '0) begin
        align_cnt <= align_cnt - 1'b1;
      end

      dog_cnt      <= (in_p0 & ~rx_aligned_q & ~ei_sync) ? dog_cnt + 1'b1 : 12'd0;
      rx_cdr_reset <= &dog_cnt[11:3];  // the last 8 clocks of each 4096
    end
  end

  always_ff @(posedge clk or negedge pipe.reset_n) begin
    if (!pipe.reset_n) begin
      wait_cnt     <= '0;
      rx_buf_reset <= 1'b0;
      align_req    <= 1'b0;
    end
    else begin
      // not in the noise of a line nobody drives
      align_req    <= in_p0 & (~rx_aligned_q | (align_cnt != '0));
      rx_buf_reset <= (wait_cnt[5:3] == 3'd6);  // 8 clocks
      if (near_end && rx_buf_err_q) begin
        wait_cnt <= 6'd55;
      end
      else if (near_end && !rx_aligned_q) begin
        wait_cnt <= 6'd7;
      end
      else if (wait_cnt != '0) begin
        wait_cnt <= wait_cnt - 1'b1;
      end
    end
  end

  // RX_MCOMMA/PCOMMA_ALIGN_I: the SerDes samples them on RX_CLK_I (PCLK), and nextpnr does
  // not time them (#35): from a falling-edge flop, as the TX inputs
  always_ff @(negedge clk or negedge pipe.reset_n) begin
    if (!pipe.reset_n) begin
      rx_align <= 1'b0;
    end
    else begin
      rx_align <= align_req;
    end
  end

  // ---- To the MAC -------------------------------------------------------------------------
  // Plain vectors: Icarus takes no variable part-select of a struct member
  pipe_data_t  rx_data;
  pipe_flags_t rx_dec_err;
  pipe_data_t  rx_out;
  assign rx_data    = rx_q.data;
  assign rx_dec_err = rx_q.dec_err;

  always_comb begin
    for (int b = 0; b < DATA_BYTES; b++) begin  // a symbol that did not decode becomes EDB (8.15.1)
      rx_out[8*b+:8] = rx_dec_err[b] ? K_EDB : rx_data[8*b+:8];
    end
    pipe.rx_status = det_status;
    if (in_p0) begin
      pipe.rx_status = RX_OK;
      if (|rx_q.dec_err) begin
        pipe.rx_status = DECODE_ERR;
      end
      else if (|rx_q.disp_err) begin
        pipe.rx_status = DISP_ERR;
      end
    end
  end

  assign pipe.pclk         = clk;
  assign pipe.phy_status   = phy_status;
  assign pipe.rx_valid     = (wait_cnt == '0);
  assign pipe.rx_elec_idle = ei_sync;
  assign pipe.rx_buf_err   = rx_buf_err_q;
  assign pipe.rx.data      = rx_out;
  assign pipe.rx.kcode     = rx_q.kcode;

endmodule : pipe_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
