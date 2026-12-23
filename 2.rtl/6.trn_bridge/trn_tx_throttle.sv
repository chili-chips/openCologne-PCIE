// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   trn_tx_throttle: stops the SOC between two TLPs while a largest TLP
//   might not fit in the TL's transmit queue.
//==========================================================================

module trn_tx_throttle
  import trn_pkg::*;
(
    input  logic       s_axis_tx_tvalid,  // the SOC's AXIS TX handshake
    input  logic       s_axis_tx_tlast,
    output logic       s_axis_tx_tready,  // low while paused
    input  logic       tl_tready,         // the TL takes TLPs
    input  trn_words_t tx_free,           // ... and has this many free beats

    input  logic       clk,
    input  logic       core_rst_n
);

  // A largest TLP, plus 2 beats of the TLP before that tx_free does not
  // count yet (one on s_axis_tx, one in trn_tx's beat register), plus 2 of
  // margin.
  localparam trn_words_t FREE_MIN = trn_words_t'(TRN_TLP_MAX_BEATS + 4);

  logic rdy_pause;

  logic free_low_pause;
  logic free_low_trig;

  logic any_trig;
  logic any_pause;

  logic tready_mux;

  typedef enum logic {
    IDLE  = 1'd0,
    PAUSE = 1'd1
  } state_e;
  state_e cur_state;
  state_e next_state;

  logic   axi_pkt_started;
  logic   axi_busy;
  logic   axi_pkt_ending;
  logic   axi_paused;
  logic   axi_pause_ok;

  // out of reset, wait for the TL's first rdy
  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      rdy_pause <= 1'b1;
    end
    else begin
      if (tl_tready) begin
        rdy_pause <= 1'b0;
      end
    end
  end

  assign free_low_trig = (tx_free < FREE_MIN);

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      free_low_pause <= 1'b0;
    end
    else begin
      free_low_pause <= free_low_trig;
    end
  end

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      axi_pkt_started <= 1'b0;
    end
    else begin
      if (s_axis_tx_tvalid && s_axis_tx_tlast) begin
        axi_pkt_started <= 1'b0;
      end
      else if (s_axis_tx_tready && s_axis_tx_tvalid) begin
        axi_pkt_started <= 1'b1;
      end
    end
  end

  assign axi_busy       = s_axis_tx_tvalid | axi_pkt_started;
  assign axi_pkt_ending = s_axis_tx_tvalid & s_axis_tx_tlast;
  assign axi_paused     = ~s_axis_tx_tready;
  assign axi_pause_ok   = ~axi_busy | axi_pkt_ending | axi_paused;

  assign any_trig       = free_low_trig;

  assign any_pause      = free_low_pause | rdy_pause;

  always_comb begin
    tready_mux = 1'b0;
    next_state = PAUSE;
    unique case (cur_state)
      IDLE: begin
        if (any_pause && axi_pause_ok) begin
          tready_mux = 1'b0;
          next_state = PAUSE;
        end
        else begin
          tready_mux = ~(axi_pause_ok & any_trig);
          next_state = IDLE;
        end
      end

      PAUSE: begin
        if (!any_pause) begin
          tready_mux = ~any_trig;
          next_state = IDLE;
        end
        else begin
          tready_mux = 1'b0;
          next_state = PAUSE;
        end
      end
      default: ;
    endcase
  end

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      cur_state        <= PAUSE;

      s_axis_tx_tready <= 1'b0;
    end
    else begin
      cur_state        <= next_state;

      s_axis_tx_tready <= tready_mux;
    end
  end

endmodule : trn_tx_throttle
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        May 24, 2024
// -----------------------------------------------------------------------------
