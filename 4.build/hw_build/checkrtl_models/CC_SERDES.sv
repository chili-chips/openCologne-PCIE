// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// checkrtl_model: the SerDes clocks; the clock of each pin; its resets follow PLL_RESET_I

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   GateMate CC_SERDES in plain RTL, for the checkrtl phase of run-lint.sh only.
//   As a black box, PLL_CLK_O is a clock of no known source, the pins it has
//   are not checked, and TX_RESET_DONE_O is a reset of its own. Here:
//
//   - Three clocks the block makes, which no fabric pin carries, come from a
//     black box (checkrtl_serdes_analog, below): the ADPLL's data path clock
//     (PLL_CLK_O), the reference clock from the SER_CLK pads, and the recovered
//     RX clock (RX_CLK_O). The line's data, idle and receiver-present levels
//     come from it too.
//   - TX_CLK_I samples the TX data path pins (DS1001 Table 2.26).
//   - TX_DETECT_RX_I: 2 TX_CLK_I flops, 2 reference clock flops, the detection
//     on the reference clock, out through 2 RX_CLK_I flops and the port flop,
//     as the openSERDES_BFM model (ccfpga_serdes.BFM.sv, rx_detect_*).
//   - RX_EI_EN_O comes from a reference clock flop (as the BFM's rx_ei_out).
//     RX_EN_EI_DETECTOR_I: an RX_CLK_I flop, then 2 reference clock flops.
//   - The RX control pins (RX_POLARITY_I, RX_MCOMMA_ALIGN_I,
//     RX_PCOMMA_ALIGN_I, RX_COMMA_DETECT_EN_I, RX_SLIDE_I, RX_8B10B_EN_I,
//     RX_8B10B_BYPASS_I, RX_PRBS_SEL_I, RX_PRBS_CNT_RESET_I) are sampled on
//     RX_CLK_I, then each crosses into the recovered clock through 2 flops of
//     its own. DS1001 gives a clock only for RX_SLIDE_I (Table 2.50: "must be
//     synchron with RX_CLK_O"); here it is sampled on RX_CLK_I as the others.
//   - RX_POWER_DOWN_N_I has no flop: it goes straight to the analog front
//     end (an input of the analog black box, of no clock).
//   - The RX PCS before the elastic buffer runs on the recovered clock. The
//     elastic buffer takes the word to RX_CLK_I (DS1001 2.5.6.8), here a
//     synchronizer module of 2 flops: the RX outputs are RX_CLK_I flops.
//     RX_BUF_BYPASS changes the buffer's mode, not the clock: the outputs
//     stay RX_CLK_I flops, and RX_BUF_ERR_O still works.
//   - Resets: every reset pin is asynchronous (DS1001 Table 2.22) and
//     asserts a reset synchronizer of the clock it resets. PLL_RESET_I
//     resets the ADPLL, which keeps both data paths in reset until it locks
//     (DS1001 2.5.3): released on PLL_CLK_O, then synchronized again on
//     TX_CLK_I and RX_CLK_I. The TX resets and TX_RESET_DONE_O: TX_CLK_I.
//     Each RX reset, RX_BUF_RESET_I too, and RX_RESET_DONE_O: RX_CLK_I (the
//     reset times count RX_CLK_I clocks: DS1001 Tables 2.38, 2.57).
//     RX_BUF_RESET_I clears RX_BUF_ERR_O through its synchronizer.
//   - The recovered and reference clock flops have power-up values, no
//     reset: no fabric reset is synchronous to them.
//
//   Not modeled, as they change no clock and no reset in this design: the
//   register file (REGFILE_*, all on REGFILE_CLK_I: REGFILE_DO_O and
//   REGFILE_RDY_O are 0 here), LOOPBACK_I (a static clock select: in PMA
//   loopback the TX buffer writes on the recovered clock, in PCS loopback
//   RX_CLK_O is the TX clock), the 8b/10b coding, the PRBS generator and
//   checker's patterns, the comma search itself, the reset timers, the
//   parameters (every one of the stub is here, so an instance sets them as on
//   the chip).
//==========================================================================

module CC_SERDES #(
    parameter [4:0] RX_BUF_RESET_TIME = 3,
    parameter [4:0] RX_PCS_RESET_TIME = 3,
    parameter [4:0] RX_RESET_TIMER_PRESC = 0,
    parameter [0:0] RX_RESET_DONE_GATE = 0,
    parameter [4:0] RX_CDR_RESET_TIME = 3,
    parameter [4:0] RX_EQA_RESET_TIME = 3,
    parameter [4:0] RX_PMA_RESET_TIME = 3,
    parameter [0:0] RX_WAIT_CDR_LOCK = 1,
    parameter [0:0] RX_CALIB_EN = 0,
    parameter [0:0] RX_CALIB_OVR = 0,
    parameter [3:0] RX_CALIB_VAL = 0,
    parameter [2:0] RX_RTERM_VCMSEL = 4,
    parameter [0:0] RX_RTERM_PD = 0,
    parameter [7:0] RX_EQA_CKP_LF = 8'hA3,
    parameter [7:0] RX_EQA_CKP_HF = 8'hA3,
    parameter [7:0] RX_EQA_CKP_OFFSET = 8'h01,
    parameter [0:0] RX_EN_EQA = 0,
    parameter [3:0] RX_EQA_LOCK_CFG = 0,
    parameter [4:0] RX_TH_MON1 = 8,
    parameter [3:0] RX_EN_EQA_EXT_VALUE = 0,
    parameter [4:0] RX_TH_MON2 = 8,
    parameter [4:0] RX_TAPW = 8,
    parameter [4:0] RX_AFE_OFFSET = 8,
    parameter [15:0] RX_EQA_CONFIG = 16'h01C0,
    parameter [4:0] RX_AFE_PEAK = 16,
    parameter [3:0] RX_AFE_GAIN = 8,
    parameter [2:0] RX_AFE_VCMSEL = 4,
    parameter [7:0] RX_CDR_CKP = 8'hF8,
    parameter [7:0] RX_CDR_CKI = 0,
    parameter [6:0] RX_CDR_TRANS_TH = 7'h08,
    parameter [7:0] RX_CDR_LOCK_CFG = 8'hD5,
    parameter [14:0] RX_CDR_FREQ_ACC = 0,
    parameter [15:0] RX_CDR_PHASE_ACC = 0,
    parameter [1:0] RX_CDR_SET_ACC_CONFIG = 0,
    parameter [0:0] RX_CDR_FORCE_LOCK = 0,
    parameter [9:0] RX_ALIGN_MCOMMA_VALUE = 10'h283,
    parameter [0:0] RX_MCOMMA_ALIGN_OVR = 0,
    parameter [0:0] RX_MCOMMA_ALIGN = 0,
    parameter [9:0] RX_ALIGN_PCOMMA_VALUE = 10'h17C,
    parameter [0:0] RX_PCOMMA_ALIGN_OVR = 0,
    parameter [0:0] RX_PCOMMA_ALIGN = 0,
    parameter [1:0] RX_ALIGN_COMMA_WORD = 0,
    parameter [9:0] RX_ALIGN_COMMA_ENABLE = 10'h3FF,
    parameter [1:0] RX_SLIDE_MODE = 0,
    parameter [0:0] RX_COMMA_DETECT_EN_OVR = 0,
    parameter [0:0] RX_COMMA_DETECT_EN = 0,
    parameter [1:0] RX_SLIDE = 0,
    parameter [0:0] RX_EYE_MEAS_EN = 0,
    parameter [14:0] RX_EYE_MEAS_CFG = 0,
    parameter [5:0] RX_MON_PH_OFFSET = 0,
    parameter [3:0] RX_EI_BIAS = 0,
    parameter [3:0] RX_EI_BW_SEL = 4,
    parameter [0:0] RX_EN_EI_DETECTOR_OVR = 0,
    parameter [0:0] RX_EN_EI_DETECTOR = 0,
    parameter [0:0] RX_DATA_SEL = 0,
    parameter [0:0] RX_BUF_BYPASS = 0,
    parameter [0:0] RX_CLKCOR_USE = 0,
    parameter [5:0] RX_CLKCOR_MIN_LAT = 32,
    parameter [5:0] RX_CLKCOR_MAX_LAT = 39,
    parameter [9:0] RX_CLKCOR_SEQ_1_0 = 10'h1F7,
    parameter [9:0] RX_CLKCOR_SEQ_1_1 = 10'h1F7,
    parameter [9:0] RX_CLKCOR_SEQ_1_2 = 10'h1F7,
    parameter [9:0] RX_CLKCOR_SEQ_1_3 = 10'h1F7,
    parameter [0:0] RX_PMA_LOOPBACK = 0,
    parameter [0:0] RX_PCS_LOOPBACK = 0,
    parameter [1:0] RX_DATAPATH_SEL = 3,
    parameter [0:0] RX_PRBS_OVR = 0,
    parameter [2:0] RX_PRBS_SEL = 0,
    parameter [0:0] RX_LOOPBACK_OVR = 0,
    parameter [0:0] RX_PRBS_CNT_RESET = 0,
    parameter [0:0] RX_POWER_DOWN_OVR = 0,
    parameter [0:0] RX_POWER_DOWN_N = 0,
    parameter [0:0] RX_RESET_OVR = 0,
    parameter [0:0] RX_RESET = 0,
    parameter [0:0] RX_PMA_RESET_OVR = 0,
    parameter [0:0] RX_PMA_RESET = 0,
    parameter [0:0] RX_EQA_RESET_OVR = 0,
    parameter [0:0] RX_EQA_RESET = 0,
    parameter [0:0] RX_CDR_RESET_OVR = 0,
    parameter [0:0] RX_CDR_RESET = 0,
    parameter [0:0] RX_PCS_RESET_OVR = 0,
    parameter [0:0] RX_PCS_RESET = 0,
    parameter [0:0] RX_BUF_RESET_OVR = 0,
    parameter [0:0] RX_BUF_RESET = 0,
    parameter [0:0] RX_POLARITY_OVR = 0,
    parameter [0:0] RX_POLARITY = 0,
    parameter [0:0] RX_8B10B_EN_OVR = 0,
    parameter [0:0] RX_8B10B_EN = 0,
    parameter [7:0] RX_8B10B_BYPASS = 0,
    parameter [0:0] RX_BYTE_REALIGN = 0,
    parameter [0:0] RX_DBG_EN = 0,
    parameter [3:0] RX_DBG_SEL = 0,
    parameter [0:0] RX_DBG_MODE = 0,
    parameter [5:0] RX_DBG_SRAM_DELAY = 6'h05,
    parameter [9:0] RX_DBG_ADDR = 0,
    parameter [0:0] RX_DBG_RE = 0,
    parameter [0:0] RX_DBG_WE = 0,
    parameter [19:0] RX_DBG_DATA = 0,
    parameter [4:0] TX_SEL_PRE = 0,
    parameter [4:0] TX_SEL_POST = 0,
    parameter [4:0] TX_AMP = 15,
    parameter [4:0] TX_BRANCH_EN_PRE = 0,
    parameter [5:0] TX_BRANCH_EN_MAIN = 6'h3F,
    parameter [4:0] TX_BRANCH_EN_POST = 0,
    parameter [2:0] TX_TAIL_CASCODE = 4,
    parameter [6:0] TX_DC_ENABLE = 63,
    parameter [4:0] TX_DC_OFFSET = 0,
    parameter [4:0] TX_CM_RAISE = 0,
    parameter [4:0] TX_CM_THRESHOLD_0 = 14,
    parameter [4:0] TX_CM_THRESHOLD_1 = 16,
    parameter [4:0] TX_SEL_PRE_EI = 0,
    parameter [4:0] TX_SEL_POST_EI = 0,
    parameter [4:0] TX_AMP_EI = 15,
    parameter [4:0] TX_BRANCH_EN_PRE_EI = 0,
    parameter [5:0] TX_BRANCH_EN_MAIN_EI = 6'h3F,
    parameter [4:0] TX_BRANCH_EN_POST_EI = 0,
    parameter [2:0] TX_TAIL_CASCODE_EI = 4,
    parameter [6:0] TX_DC_ENABLE_EI = 63,
    parameter [4:0] TX_DC_OFFSET_EI = 0,
    parameter [4:0] TX_CM_RAISE_EI = 0,
    parameter [4:0] TX_CM_THRESHOLD_0_EI = 14,
    parameter [4:0] TX_CM_THRESHOLD_1_EI = 16,
    parameter [4:0] TX_SEL_PRE_RXDET = 0,
    parameter [4:0] TX_SEL_POST_RXDET = 0,
    parameter [4:0] TX_AMP_RXDET = 15,
    parameter [4:0] TX_BRANCH_EN_PRE_RXDET = 0,
    parameter [5:0] TX_BRANCH_EN_MAIN_RXDET = 6'h3F,
    parameter [4:0] TX_BRANCH_EN_POST_RXDET = 0,
    parameter [2:0] TX_TAIL_CASCODE_RXDET = 4,
    parameter [6:0] TX_DC_ENABLE_RXDET = 63,
    parameter [4:0] TX_DC_OFFSET_RXDET = 0,
    parameter [4:0] TX_CM_RAISE_RXDET = 0,
    parameter [4:0] TX_CM_THRESHOLD_0_RXDET = 14,
    parameter [4:0] TX_CM_THRESHOLD_1_RXDET = 16,
    parameter [0:0] TX_CALIB_EN = 0,
    parameter [0:0] TX_CALIB_OVR = 0,
    parameter [3:0] TX_CALIB_VAL = 0,
    parameter [7:0] TX_CM_REG_KI = 8'h80,
    parameter [0:0] TX_CM_SAR_EN = 0,
    parameter [0:0] TX_CM_REG_EN = 1,
    parameter [4:0] TX_PMA_RESET_TIME = 3,
    parameter [4:0] TX_PCS_RESET_TIME = 3,
    parameter [0:0] TX_PCS_RESET_OVR = 0,
    parameter [0:0] TX_PCS_RESET = 0,
    parameter [0:0] TX_PMA_RESET_OVR = 0,
    parameter [0:0] TX_PMA_RESET = 0,
    parameter [0:0] TX_RESET_OVR = 0,
    parameter [0:0] TX_RESET = 0,
    parameter [1:0] TX_PMA_LOOPBACK = 0,
    parameter [0:0] TX_PCS_LOOPBACK = 0,
    parameter [1:0] TX_DATAPATH_SEL = 3,
    parameter [0:0] TX_PRBS_OVR = 0,
    parameter [2:0] TX_PRBS_SEL = 0,
    parameter [0:0] TX_PRBS_FORCE_ERR = 0,
    parameter [0:0] TX_LOOPBACK_OVR = 0,
    parameter [0:0] TX_POWER_DOWN_OVR = 0,
    parameter [0:0] TX_POWER_DOWN_N = 0,
    parameter [0:0] TX_ELEC_IDLE_OVR = 0,
    parameter [0:0] TX_ELEC_IDLE = 0,
    parameter [0:0] TX_DETECT_RX_OVR = 0,
    parameter [0:0] TX_DETECT_RX = 0,
    parameter [0:0] TX_POLARITY_OVR = 0,
    parameter [0:0] TX_POLARITY = 0,
    parameter [0:0] TX_8B10B_EN_OVR = 0,
    parameter [0:0] TX_8B10B_EN = 0,
    parameter [0:0] TX_DATA_OVR = 0,
    parameter [2:0] TX_DATA_CNT = 0,
    parameter [0:0] TX_DATA_VALID = 0,
    parameter [0:0] PLL_EN_ADPLL_CTRL = 0,
    parameter [0:0] PLL_CONFIG_SEL = 0,
    parameter [0:0] PLL_SET_OP_LOCK = 0,
    parameter [0:0] PLL_ENFORCE_LOCK = 0,
    parameter [0:0] PLL_DISABLE_LOCK = 0,
    parameter [0:0] PLL_LOCK_WINDOW = 1,
    parameter [0:0] PLL_FAST_LOCK = 1,
    parameter [0:0] PLL_SYNC_BYPASS = 0,
    parameter [0:0] PLL_PFD_SELECT = 0,
    parameter [0:0] PLL_REF_BYPASS = 0,
    parameter [0:0] PLL_REF_SEL = 0,
    parameter [0:0] PLL_REF_RTERM = 1,
    parameter [5:0] PLL_FCNTRL = 58,
    parameter [5:0] PLL_MAIN_DIVSEL = 27,
    parameter [1:0] PLL_OUT_DIVSEL = 0,
    parameter [4:0] PLL_CI = 3,
    parameter [9:0] PLL_CP = 80,
    parameter [3:0] PLL_AO = 0,
    parameter [2:0] PLL_SCAP = 0,
    parameter [1:0] PLL_FILTER_SHIFT = 2,
    parameter [2:0] PLL_SAR_LIMIT = 2,
    parameter [10:0] PLL_FT = 512,
    parameter [0:0] PLL_OPEN_LOOP = 0,
    parameter [0:0] PLL_SCAP_AUTO_CAL = 1,
    parameter [2:0] PLL_BISC_MODE = 4,
    parameter [3:0] PLL_BISC_TIMER_MAX = 15,
    parameter [0:0] PLL_BISC_OPT_DET_IND = 0,
    parameter [0:0] PLL_BISC_PFD_SEL = 0,
    parameter [0:0] PLL_BISC_DLY_DIR = 0,
    parameter [2:0] PLL_BISC_COR_DLY = 1,
    parameter [0:0] PLL_BISC_CAL_SIGN = 0,
    parameter [0:0] PLL_BISC_CAL_AUTO = 1,
    parameter [4:0] PLL_BISC_CP_MIN = 4,
    parameter [4:0] PLL_BISC_CP_MAX = 18,
    parameter [4:0] PLL_BISC_CP_START = 12,
    parameter [4:0] PLL_BISC_DLY_PFD_MON_REF = 0,
    parameter [4:0] PLL_BISC_DLY_PFD_MON_DIV = 2,
    parameter [0:0] SERDES_ENABLE = 0,
    parameter [0:0] SERDES_AUTO_INIT = 0,
    parameter [0:0] SERDES_TESTMODE = 0
) (
    input  logic [63:0] TX_DATA_I,
    input  logic        TX_RESET_I,
    input  logic        TX_PCS_RESET_I,
    input  logic        TX_PMA_RESET_I,
    input  logic        PLL_RESET_I,
    input  logic        TX_POWER_DOWN_N_I,
    input  logic        TX_POLARITY_I,
    input  logic [ 2:0] TX_PRBS_SEL_I,
    input  logic        TX_PRBS_FORCE_ERR_I,
    input  logic        TX_8B10B_EN_I,
    input  logic [ 7:0] TX_8B10B_BYPASS_I,
    input  logic [ 7:0] TX_CHAR_IS_K_I,
    input  logic [ 7:0] TX_CHAR_DISPMODE_I,
    input  logic [ 7:0] TX_CHAR_DISPVAL_I,
    input  logic        TX_ELEC_IDLE_I,
    input  logic        TX_DETECT_RX_I,
    input  logic [ 2:0] LOOPBACK_I,
    input  logic        TX_CLK_I,
    input  logic        RX_CLK_I,
    input  logic        RX_RESET_I,
    input  logic        RX_PMA_RESET_I,
    input  logic        RX_EQA_RESET_I,
    input  logic        RX_CDR_RESET_I,
    input  logic        RX_PCS_RESET_I,
    input  logic        RX_BUF_RESET_I,
    input  logic        RX_POWER_DOWN_N_I,
    input  logic        RX_POLARITY_I,
    input  logic [ 2:0] RX_PRBS_SEL_I,
    input  logic        RX_PRBS_CNT_RESET_I,
    input  logic        RX_8B10B_EN_I,
    input  logic [ 7:0] RX_8B10B_BYPASS_I,
    input  logic        RX_EN_EI_DETECTOR_I,
    input  logic        RX_COMMA_DETECT_EN_I,
    input  logic        RX_SLIDE_I,
    input  logic        RX_MCOMMA_ALIGN_I,
    input  logic        RX_PCOMMA_ALIGN_I,
    input  logic        REGFILE_CLK_I,
    input  logic        REGFILE_WE_I,
    input  logic        REGFILE_EN_I,
    input  logic [ 7:0] REGFILE_ADDR_I,
    input  logic [15:0] REGFILE_DI_I,
    input  logic [15:0] REGFILE_MASK_I,
    output logic [63:0] RX_DATA_O,
    output logic [ 7:0] RX_NOT_IN_TABLE_O,
    output logic [ 7:0] RX_CHAR_IS_COMMA_O,
    output logic [ 7:0] RX_CHAR_IS_K_O,
    output logic [ 7:0] RX_DISP_ERR_O,
    output logic        TX_DETECT_RX_DONE_O,
    output logic        TX_DETECT_RX_PRESENT_O,
    output logic        TX_BUF_ERR_O,
    output logic        TX_RESET_DONE_O,
    output logic        RX_PRBS_ERR_O,
    output logic        RX_BUF_ERR_O,
    output logic        RX_BYTE_IS_ALIGNED_O,
    output logic        RX_BYTE_REALIGN_O,
    output logic        RX_RESET_DONE_O,
    output logic        RX_EI_EN_O,
    output logic        RX_CLK_O,
    output logic        PLL_CLK_O,
    output logic [15:0] REGFILE_DO_O,
    output logic        REGFILE_RDY_O
);

  // ---- The clocks and the line ------------------------------------------------------------
  logic        pll_clk;  // the ADPLL's data path clock
  logic        ser_clk;  // the reference clock (SER_CLK pads)
  logic        rec_clk;  // the recovered RX clock
  logic [79:0] line;  // the deserialized symbols
  logic        line_idle;  // electrical idle on the RX pads
  logic        line_present;  // a receiver on the TX pads
  logic        tx_slip;  // the TX buffer over- or underflows (the PMA's clock)

  checkrtl_serdes_analog u_analog (
      .PLL_CLK  (pll_clk),
      .SER_CLK  (ser_clk),
      .REC_CLK  (rec_clk),
      .LINE     (line),
      .IDLE     (line_idle),
      .PRESENT  (line_present),
      .TX_SLIP  (tx_slip),
      .RX_PD_N  (RX_POWER_DOWN_N_I)
  );

  assign PLL_CLK_O = pll_clk;
  assign RX_CLK_O  = rec_clk;

  // the register file is not modeled
  assign REGFILE_DO_O  = 16'h0;
  assign REGFILE_RDY_O = 1'b0;

  // ---- Resets ------------------------------------------------------------------------------
  // Each asynchronous reset asserts a reset synchronizer of the clock it
  // resets, and is released on that clock (the timers and the reset FSMs
  // left out):
  // - PLL_RESET_I: the ADPLL; it keeps both data paths in reset until it
  //   locks (DS1001 2.5.3): core_rst_n, released on PLL_CLK_O, then
  //   synchronized again on TX_CLK_I and on RX_CLK_I.
  // - TX_RESET_I, TX_PCS_RESET_I, TX_PMA_RESET_I: the TX path on TX_CLK_I;
  //   TX_RESET_DONE_O is a TX_CLK_I flop.
  // - RX_RESET_I and the RX part resets, RX_BUF_RESET_I too: one synchronizer
  //   each on RX_CLK_I (DS1001 Tables 2.38, 2.57: the reset times count
  //   RX_CLK_I clocks); RX_RESET_DONE_O is an RX_CLK_I flop.
  localparam int NRX = 6;
  localparam int RX_BUF = 5;  // RX_BUF_RESET_I's index in rx_rst_in
  logic [1:0]     core_q;
  logic           core_rst_n;
  logic           tx_rst;
  logic [1:0]     tx_done_q;
  logic [NRX-1:0] rx_rst_in;
  logic [NRX-1:0] rx_seq_s1, rx_seq_s2;
  logic           rx_done_q;

  always_ff @(posedge pll_clk or posedge PLL_RESET_I) begin
    if (PLL_RESET_I) core_q <= 2'b00;
    else core_q <= {core_q[0], 1'b1};
  end
  assign core_rst_n = core_q[1];

  // the core reset, synchronized on each data path clock
  logic [1:0] tx_core_q, rx_core_q;
  logic       tx_core_rst_n, rx_core_rst_n;

  always_ff @(posedge TX_CLK_I or negedge core_rst_n) begin
    if (!core_rst_n) tx_core_q <= 2'b00;
    else tx_core_q <= {tx_core_q[0], 1'b1};
  end
  assign tx_core_rst_n = tx_core_q[1];

  always_ff @(posedge RX_CLK_I or negedge core_rst_n) begin
    if (!core_rst_n) rx_core_q <= 2'b00;
    else rx_core_q <= {rx_core_q[0], 1'b1};
  end
  assign rx_core_rst_n = rx_core_q[1];

  // TX: the TX reset pins assert their synchronizer on TX_CLK_I, so
  // TX_RESET_DONE_O falls some TX_CLK_I clocks after them; the core reset
  // clears it at once (DS1001 2.5.3)
  logic tx_done;
  assign tx_rst = TX_RESET_I | TX_PCS_RESET_I | TX_PMA_RESET_I;
  always_ff @(posedge TX_CLK_I or posedge tx_rst) begin
    if (tx_rst) tx_done_q <= 2'b00;
    else tx_done_q <= {tx_done_q[0], 1'b1};
  end
  always_ff @(posedge TX_CLK_I or negedge tx_core_rst_n) begin
    if (!tx_core_rst_n) tx_done <= 1'b0;
    else tx_done <= tx_done_q[1];
  end
  assign TX_RESET_DONE_O = tx_done;

  // RX: each RX reset pin on RX_CLK_I; the core reset comes in as data
  assign rx_rst_in = {RX_BUF_RESET_I, RX_PCS_RESET_I, RX_CDR_RESET_I, RX_EQA_RESET_I,
                      RX_PMA_RESET_I, RX_RESET_I};

  genvar gi;
  for (gi = 0; gi < NRX; gi++) begin : g_rx_seq
    always_ff @(posedge RX_CLK_I or posedge rx_rst_in[gi]) begin
      if (rx_rst_in[gi]) begin
        rx_seq_s1[gi] <= 1'b0;
        rx_seq_s2[gi] <= 1'b0;
      end
      else begin
        rx_seq_s1[gi] <= 1'b1;
        rx_seq_s2[gi] <= rx_seq_s1[gi];
      end
    end
  end

  always_ff @(posedge RX_CLK_I or negedge rx_core_rst_n) begin
    if (!rx_core_rst_n) rx_done_q <= 1'b0;
    else rx_done_q <= &rx_seq_s2;
  end
  assign RX_RESET_DONE_O = rx_done_q;

  // ---- TX: TX_CLK_I samples the data path pins -------------------------------------------
  // They leave the fabric for the pads; kept, so the checker sees them sampled
  (* keep *) logic [63:0] tx_data_q;
  (* keep *) logic [ 7:0] tx_k_q, tx_dispmode_q, tx_dispval_q, tx_bypass_q;
  (* keep *) logic [ 2:0] tx_prbs_q;
  (* keep *) logic        tx_en_q, tx_err_q, tx_pd_n_q, tx_pol_q, tx_ei_q;
  logic                   tx_buf_err;

  always_ff @(posedge TX_CLK_I) begin
    tx_data_q     <= TX_DATA_I;
    tx_k_q        <= TX_CHAR_IS_K_I;
    tx_dispmode_q <= TX_CHAR_DISPMODE_I;
    tx_dispval_q  <= TX_CHAR_DISPVAL_I;
    tx_bypass_q   <= TX_8B10B_BYPASS_I;
    tx_en_q       <= TX_8B10B_EN_I;
    tx_prbs_q     <= TX_PRBS_SEL_I;
    tx_err_q      <= TX_PRBS_FORCE_ERR_I;
    tx_pd_n_q     <= TX_POWER_DOWN_N_I;
    tx_pol_q      <= TX_POLARITY_I;
    tx_ei_q       <= TX_ELEC_IDLE_I;
  end

  // TX_BUF_ERR_O: sticky on TX_CLK_I
  always_ff @(posedge TX_CLK_I or negedge tx_core_rst_n) begin
    if (!tx_core_rst_n) tx_buf_err <= 1'b0;
    else tx_buf_err <= tx_buf_err | tx_slip;
  end
  assign TX_BUF_ERR_O = tx_buf_err;

  // ---- Receiver detection: TX_CLK_I, the reference clock, RX_CLK_I -----------------------
  logic [1:0] det_tx_q;  // TX_CLK_I
  logic [2:0] det_ref_q = 3'b000;  // the reference clock: 2 sync flops, the edge
  logic       det_done = 1'b0;
  logic       det_present = 1'b0;
  logic [1:0] det_done_q, det_present_q;  // RX_CLK_I sync
  logic       det_done_o, det_present_o;

  always_ff @(posedge TX_CLK_I or negedge tx_core_rst_n) begin
    if (!tx_core_rst_n) det_tx_q <= 2'b00;
    else det_tx_q <= {det_tx_q[0], TX_DETECT_RX_I};
  end

  // the detection's timing is left out: done follows the request's rise
  always_ff @(posedge ser_clk) begin
    det_ref_q <= {det_ref_q[1:0], det_tx_q[1]};
    if (det_ref_q[1] && !det_ref_q[2]) begin
      det_done    <= 1'b1;
      det_present <= line_present;
    end
  end

  always_ff @(posedge RX_CLK_I or negedge rx_core_rst_n) begin
    if (!rx_core_rst_n) begin
      det_done_q    <= 2'b00;
      det_present_q <= 2'b00;
      det_done_o    <= 1'b0;
      det_present_o <= 1'b0;
    end
    else begin
      det_done_q    <= {det_done_q[0], det_done};
      det_present_q <= {det_present_q[0], det_present};
      det_done_o    <= det_done_q[1];
      det_present_o <= det_present_q[1];
    end
  end
  assign TX_DETECT_RX_DONE_O    = det_done_o;
  assign TX_DETECT_RX_PRESENT_O = det_present_o;

  // ---- Electrical idle: the reference clock ----------------------------------------------
  logic ei_q = 1'b1;
  logic ei_en_ci;  // RX_EN_EI_DETECTOR_I on RX_CLK_I
  logic ei_en_s;  // and on the reference clock

  always_ff @(posedge RX_CLK_I or negedge rx_core_rst_n) begin
    if (!rx_core_rst_n) ei_en_ci <= 1'b0;
    else ei_en_ci <= RX_EN_EI_DETECTOR_I;
  end

  checkrtl_serdes_buf_sync u_ei_en_sync (
      .clk (ser_clk),
      .d   (ei_en_ci),
      .q   (ei_en_s)
  );

  always_ff @(posedge ser_clk) begin
    ei_q <= ei_en_s & (RX_EI_BIAS != 4'd0) & line_idle;
  end
  assign RX_EI_EN_O = ei_q;

  // ---- RX control pins: RX_CLK_I, then 2 recovered clock flops each ---------------------
  localparam int CTLW = 1 + 1 + 1 + 1 + 1 + 1 + 8 + 3 + 1;
  logic [CTLW-1:0] ctl_ci, ctl_rec;

  always_ff @(posedge RX_CLK_I or negedge rx_core_rst_n) begin
    if (!rx_core_rst_n) ctl_ci <= '0;
    else
      ctl_ci <= {RX_POLARITY_I, RX_MCOMMA_ALIGN_I, RX_PCOMMA_ALIGN_I, RX_COMMA_DETECT_EN_I,
                 RX_SLIDE_I, RX_8B10B_EN_I, RX_8B10B_BYPASS_I, RX_PRBS_SEL_I, RX_PRBS_CNT_RESET_I};
  end

  // One synchronizer per pin, as the macro. It then combines several of them
  // (the comma controls): quasi-static enables, inside the macro, so the
  // cdcbus findings this gives are waived (run-lint-waivers.txt)
  for (genvar i = 0; i < CTLW; i++) begin : g_ctl_sync
    checkrtl_serdes_buf_sync u_sync (
        .clk (rec_clk),
        .d   (ctl_ci[i]),
        .q   (ctl_rec[i])
    );
  end

  // ---- RX PCS: the recovered clock -------------------------------------------------------
  logic        rx_pol_q;
  logic        rx_mcomma_q;
  logic        rx_pcomma_q;
  logic        rx_det_en_q;
  logic        rx_slide_q;
  logic        rx_dec_en_q;
  logic [ 7:0] rx_bypass_q;
  logic [ 2:0] rx_prbs_q;
  logic        rx_prbs_rst_q;

  assign {rx_pol_q, rx_mcomma_q, rx_pcomma_q, rx_det_en_q, rx_slide_q, rx_dec_en_q, rx_bypass_q,
          rx_prbs_q, rx_prbs_rst_q} = ctl_rec;
  logic [79:0] rx_word = 80'h0;  // [63:0] data, [71:64] K, [79:72] comma
  logic [ 7:0] rx_nit = 8'h00;  // not in table
  logic [ 7:0] rx_disp = 8'h00;  // disparity errors
  logic        rx_aligned = 1'b0;
  logic        rx_realign = 1'b0;
  logic        rx_prbs_err = 1'b0;
  logic        rx_buf_slip = 1'b0;  // the elastic buffer over- or underflows

  always_ff @(posedge rec_clk) begin
    // the symbols, by the controls: which function of them is left out
    rx_word       <= line ^ {80{rx_pol_q}};
    rx_nit        <= {8{rx_dec_en_q}} & ~rx_bypass_q & line[79:72];
    rx_disp       <= {8{rx_dec_en_q}} & ~rx_bypass_q & line[71:64];
    rx_aligned    <= rx_det_en_q & ((rx_mcomma_q | rx_pcomma_q) ? ^line : rx_aligned) & ~rx_slide_q;
    rx_realign    <= rx_det_en_q & (rx_mcomma_q | rx_pcomma_q) & ~rx_aligned;
    rx_prbs_err   <= (rx_prbs_q != 3'b000) & ~rx_prbs_rst_q & ^line;
    rx_buf_slip   <= ^line[7:0];
  end

  // ---- The elastic buffer: to RX_CLK_I --------------------------------------------------
  // a FIFO, which takes the word across whole: here one synchronizer for all
  // of it (checkrtl_serdes_buf_sync, below)
  localparam int RXW = 80 + 8 + 8 + 4;
  logic [RXW-1:0] rx_rec, rx_s2, rx_out;
  logic           rx_buf_err;

  assign rx_rec = {rx_buf_slip, rx_prbs_err, rx_realign, rx_aligned, rx_disp, rx_nit, rx_word};

  checkrtl_serdes_buf_sync #(
      .W (RXW)
  ) u_buf (
      .clk (RX_CLK_I),
      .d   (rx_rec),
      .q   (rx_s2)
  );

  always_ff @(posedge RX_CLK_I or negedge rx_core_rst_n) begin
    if (!rx_core_rst_n) rx_out <= '0;
    else rx_out <= rx_s2;
  end

  // RX_BUF_ERR_O: sticky until the buffer's reset, an asynchronous reset
  // (its RX_CLK_I synchronizer above)
  always_ff @(posedge RX_CLK_I or negedge rx_seq_s2[RX_BUF]) begin
    if (!rx_seq_s2[RX_BUF]) rx_buf_err <= 1'b0;
    else rx_buf_err <= rx_buf_err | rx_s2[RXW-1];
  end

  // RX_BUF_BYPASS changes the buffer's mode, not the clock: the outputs stay
  // RX_CLK_I flops, and RX_BUF_ERR_O still works
  logic [RXW-1:0] rx_o;
  logic           rx_buf_err_o;
  assign rx_o         = rx_out;
  assign rx_buf_err_o = rx_buf_err;

  assign RX_DATA_O            = rx_o[63:0];
  assign RX_CHAR_IS_K_O       = rx_o[71:64];
  assign RX_CHAR_IS_COMMA_O   = rx_o[79:72];
  assign RX_NOT_IN_TABLE_O    = rx_o[87:80];
  assign RX_DISP_ERR_O        = rx_o[95:88];
  assign RX_BYTE_IS_ALIGNED_O = rx_o[96];
  assign RX_BYTE_REALIGN_O    = rx_o[97];
  assign RX_PRBS_ERR_O        = rx_o[98];
  assign RX_BUF_ERR_O         = rx_buf_err_o;

endmodule

// 2 flops of the reading clock: the synchronizer of one control pin, and a
// stand-in for the elastic buffer's crossing. A module
// named *_sync is a synchronizer to checkrtl, and its output one signal, as
// the FIFO delivers the word whole
(* keep_hierarchy *)
module checkrtl_serdes_buf_sync #(
    parameter int W = 1
) (
    input  logic         clk,
    input  logic [W-1:0] d,
    output logic [W-1:0] q
);
  logic [W-1:0] s1;
  always_ff @(posedge clk) begin
    s1 <= d;
    q  <= s1;
  end
endmodule

// The analog part: the ADPLL, the pads, the CDR. A black box: each clock
// output is a clock of its own, the others are levels of no clock
(* blackbox *)
module checkrtl_serdes_analog (
    output logic        PLL_CLK,
    output logic        SER_CLK,
    output logic        REC_CLK,
    output logic [79:0] LINE,
    output logic        IDLE,
    output logic        PRESENT,
    output logic        TX_SLIP,
    input  logic        RX_PD_N  // RX_POWER_DOWN_N_I: no flop, straight to the analog front end
);
endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
