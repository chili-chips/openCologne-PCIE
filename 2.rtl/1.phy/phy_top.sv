// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
//                   Copyright (C) 2026 Chili.CHIPS
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1. Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
//
// 3. Neither the name of the copyright holder nor the names of its
// contributors may be used to endorse or promote products derived
// from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
// IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
// TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
// PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//
//              https://opensource.org/license/bsd-3-clause
//--------------------------------------------------------------------------
// Description:
//   phy_top: the PHY, everything below the PIPE interface. Two parts:
//
//   - pipe_top (2.pipe): the power states, receiver detection, RxValid.
//   - the SerDes, one ccfpga_serdes instance; the file list picks the
//     module: ccfpga_serdes.SYNTH.sv for the chip (the CC_SERDES hard macro
//     behind the BFM's ports), ccfpga_serdes.BFM.sv (our opensource BFM) or
//     the vendor's model for simulation. Parameters set it up, as on the
//     chip: SerDes and PLL on from reset, no regfile writes.
//
//   On the chip CC_SERDES has its own serial pins and reference clock, so
//   clk_ref and ser_* go unused there; in simulation they are the model's.
//
//   The analog settings are Goran Mahovlic's hardware-proven recipe, for
//   2.5 GT/s from the 100 MHz REFCLK.
//==========================================================================

module phy_top
  import pipe_pkg::*;
(
    input  logic clk_ref,     // 100 MHz PCIE REFCLK, the model's reference
    input  logic rst_pipe_n,  // PIPE Reset#, released on clk_aon; also the SerDes and PLL reset
    input  logic ser_rxp,
    input  logic ser_rxn,
    output logic ser_txp,
    output logic ser_txn,

    pipe_if.phy  pipe,

    output logic phy_rdy      // high once the SerDes TX is out of reset
);

  // SerDes settings, shared by both SerDes: as in Cologne Chip's
  // ccfpga_pipe_wrapper.sv (gatemate-pipe), a 64-bit datapath and the PLL
  // clock at the word rate (31.25 MHz at 2.5 Gb/s). The comma may land in
  // any byte lane (ALIGN_COMMA_WORD 0), as in Goran Mahovlic's recipe; the
  // MAC takes COM in any lane
  localparam logic [5:0] PLL_FCNTRL         = 6'h3A;
  localparam logic [5:0] PLL_MAIN_DIVSEL    = {1'b0, 2'd3, 1'b0, 2'd3};
  localparam logic [1:0] PLL_OUT_DIVSEL     = 2'd1;
  localparam logic [1:0] RX_DATAPATH_SEL    = 2'd3;
  localparam logic [1:0] TX_DATAPATH_SEL    = 2'd3;
  localparam logic [9:0] ALIGN_MCOMMA_VALUE = 10'b1010000011;
  localparam logic [9:0] ALIGN_PCOMMA_VALUE = 10'b0101111100;
  localparam logic [9:0] ALIGN_COMMA_ENABLE = 10'b1111111111;
  localparam logic [1:0] ALIGN_COMMA_WORD   = 2'd0;

  logic       clk;  // the SerDes PLL's clock, the word rate: PCLK, and the SerDes core clocks
  logic       reset_core_pll_n;  // the model's PLL-locked reset for its cores
  logic       pll_reset;
  logic       tx_reset_done;
  serdes_tx_t tx;
  serdes_rx_t rx;
  logic rx_detect_done, rx_present;
  logic rx_aligned, rx_align;
  logic rx_elec_idle;
  logic rx_buf_err, rx_buf_reset;
  logic rx_polarity;

  assign phy_rdy     = tx_reset_done;  // CC_SERDES TX_RESET_DONE_O
  assign pll_reset   = ~rst_pipe_n;
  assign rx_polarity = pipe.rx_polarity;

  pipe_top u_pipe (
      .pipe           (pipe),
      .clk            (clk),
      .tx_reset_done  (tx_reset_done),
      .tx             (tx),
      .rx_detect_done (rx_detect_done),
      .rx_present     (rx_present),
      .rx             (rx),
      .rx_aligned     (rx_aligned),
      .rx_align       (rx_align),
      .rx_elec_idle   (rx_elec_idle),
      .rx_buf_err     (rx_buf_err),
      .rx_buf_reset   (rx_buf_reset)
  );

  // The SerDes. PLL, RX and TX analog: Goran Mahovlic's recipe (see the header); the
  // rest stays at the vendor defaults. TX de-emphasis: POST 5 on 12 branches.
  ccfpga_serdes #(
      .PLL_FCNTRL           (PLL_FCNTRL),
      .PLL_MAIN_DIVSEL      (PLL_MAIN_DIVSEL),
      .PLL_OUT_DIVSEL       (PLL_OUT_DIVSEL),
      .RX_DATAPATH_SEL      (RX_DATAPATH_SEL),
      .TX_DATAPATH_SEL      (TX_DATAPATH_SEL),
      .ALIGN_MCOMMA_VALUE   (ALIGN_MCOMMA_VALUE),
      .ALIGN_PCOMMA_VALUE   (ALIGN_PCOMMA_VALUE),
      .ALIGN_COMMA_ENABLE   (ALIGN_COMMA_ENABLE),
      .ALIGN_COMMA_WORD     (ALIGN_COMMA_WORD),
      .PLL_SET_OP_LOCK      (1'b0),
      .PLL_EN_ADPLL_CTRL    (1'b1),
      .PLL_CONFIG_SEL       (1'b1),
      .PLL_REF_SEL          (1'b1),                // PLL: Goran's recipe
      .PLL_CI               (5'h1),
      .PLL_CP               (10'h50),
      .PLL_BISC_MODE        (3'h5),
      .PLL_BISC_CP_MIN      (5'h4),
      .PLL_BISC_CP_START    (5'h4),
      .PLL_BISC_TIMER_MAX   (4'hC),
      .PLL_BISC_CAL_SIGN    (1'b1),
      .PLL_BISC_CAL_AUTO    (1'b1),
      .PLL_BISC_CP_MAX      (5'h1E),
      .RX_EI_BIAS           (4'h4),                // RX electrical-idle detector on (RxElecIdle),
                                                   // as DS1001 and the BFM; CC_SERDES defaults to 0
      .RX_WAIT_CDR_LOCK     (1'b0),                // RX: Goran's recipe
      .RX_RESET_TIMER_PRESC (5'h4),
      .RX_RTERM_VCMSEL      (3'h3),
      .RX_EN_EQA            (1'b1),
      .RX_EQA_LOCK_CFG      (4'hC),
      .RX_AFE_PEAK          (5'h18),
      .RX_AFE_GAIN          (4'h0),
      .RX_AFE_VCMSEL        (3'h3),
      .RX_CDR_CKP           (8'h3E),
      .RX_CDR_CKI           (8'h00),
      .RX_CALIB_OVR         (1'b1),
      .RX_CALIB_VAL         (4'h0),
      .TX_CALIB_OVR         (1'b1),                // TX: Goran's recipe
      .TX_CALIB_VAL         (4'h0),
      .TX_SEL_PRE           (5'h0),
      .TX_SEL_POST          (5'h5),
      .TX_AMP               (5'd12),
      .TX_BRANCH_EN_PRE     (5'hC),
      .TX_BRANCH_EN_MAIN    (6'h3F),
      .TX_BRANCH_EN_POST    (5'hC),
      .TX_DC_ENABLE         (7'h2B),
      .TX_DC_OFFSET         (5'h8),
      .SERDES_ENABLE        (1'b1)
  ) u_serdes (
      .clk_ref_i            (clk_ref),
      .clk_reg_i            (1'b0),              // no regfile access: the parameters set them
      .clk_cfg_i            (1'b0),
      .clk_core_tx_i        (clk),
      .clk_core_rx_i        (clk),
      .clk_core_rx_o        (  /*LINT:OK*/),
      .reset_n_i            (rst_pipe_n),
      .reset_reg_n_i        (rst_pipe_n),
      .reset_core_tx_n_i    (reset_core_pll_n),
      .reset_core_rx_n_i    (reset_core_pll_n),
      .testmode_i           (1'b0),
      .scan_enable_i        (1'b0),
      .scan_in_i            (7'h0),
      .scan_out_o           (  /*LINT:OK*/),
      .loopback_i           (3'h0),
      .pll_reset_i          (pll_reset),
      .clk_core_pll_o       (clk),
      .reset_core_pll_n_o   (reset_core_pll_n),
      .refclk_sel_o         (  /*LINT:OK*/),
      .refclk_rterm_o       (  /*LINT:OK*/),
      .RX_SERIO_P_B         (ser_rxp),
      .RX_SERIO_N_B         (ser_rxn),
      .TX_SERIO_P_B         (ser_txp),
      .TX_SERIO_N_B         (ser_txn),
      .regfile_we_i         (1'b0),
      .regfile_en_i         (1'b0),
      .regfile_addr_i       (8'h0),
      .regfile_mask_i       (16'h0),
      .regfile_di_i         (16'h0),
      .regfile_do_o         (  /*LINT:OK*/),
      .regfile_rdy_o        (  /*LINT:OK*/),
      .cfg_en_i             (1'b0),
      .reset_cfg_i          (1'b0),
      .cfgfile_di_i         (16'h0),
      .cfgfile_valid_i      (1'b0),
      .cfgfile_addr_i       (8'h0),
      .tx_reset_i           (1'b0),
      .tx_pcs_reset_i       (1'b0),
      .tx_pma_reset_i       (1'b0),
      .tx_elec_idle_i       (tx.elec_idle),
      .tx_detect_rx_i       (tx.detect_rx),
      .tx_prbs_sel_i        (3'h0),
      .tx_prbs_force_err_i  (1'b0),
      .tx_powerdown_n_i     (1'b1),
      .tx_data_i            (tx.sym.data),
      .tx_char_is_k_i       (tx.sym.kcode),
      .tx_polarity_i        (1'b0),
      .tx_8b10b_en_i        (1'b1),
      .tx_8b10b_bypass_i    (8'h0),
      .tx_char_dispmode_i   (8'h0),
      .tx_char_dispval_i    (8'h0),
      .tx_buf_err_o         (  /*LINT:OK*/),
      .tx_resetdone_o       (tx_reset_done),
      .rx_detect_done_o     (rx_detect_done),
      .rx_present_o         (rx_present),
      .TERM_SERIO_O         (  /*LINT:OK*/),
      .rx_reset_i           (1'b0),
      .rx_pma_reset_i       (1'b0),
      .rx_eqa_reset_i       (1'b0),
      .rx_cdr_reset_i       (1'b0),
      .rx_pcs_reset_i       (1'b0),
      .rx_buf_reset_i       (rx_buf_reset),
      .rx_prbs_sel_i        (3'h0),
      .rx_prbs_cnt_reset_i  (1'b0),
      .rx_powerdown_n_i     (1'b1),
      .rx_en_ei_detector_i  (1'b1),
      .rx_comma_detect_en_i (1'b1),
      .rx_slide_i           (1'b0),
      .rx_polarity_i        (rx_polarity),
      .rx_8b10b_en_i        (1'b1),
      .rx_8b10b_bypass_i    (8'h0),
      .rx_mcomma_align_i    (rx_align),
      .rx_pcomma_align_i    (rx_align),
      .rx_prbs_err_o        (  /*LINT:OK*/),
      .rx_data_o            (rx.data),
      .rx_char_is_k_o       (rx.kcode),
      .rx_char_is_comma_o   (  /*LINT:OK*/),
      .rx_disp_err_o        (rx.disp_err),
      .rx_not_in_table_o    (rx.dec_err),
      .rx_buf_err_o         (rx_buf_err),
      .rx_byte_is_aligned_o (rx_aligned),
      .rx_byte_realign_o    (  /*LINT:OK*/),
      .rx_resetdone_o       (  /*LINT:OK*/),
      .rx_ei_en_o           (rx_elec_idle)
  );

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
