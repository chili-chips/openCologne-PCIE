// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   aer_cap: the Advanced Error Reporting Extended Capability at 100h (PCIe
//   2.1, 7.10), and the error flow of Figure 6-2 (6.2.5) with AER. It tells
//   the host which error happened, not only its class.
//
//   Registers (config_space reads them through rdata when hit):
//     100h  header: ID 0001h, version 1h, next 000h (the last)
//     104h  Uncorrectable Error Status, RW1CS: the 7 errors we detect
//     108h  ... Mask, read-only 0: nothing masked (the spec default)
//     10Ch  ... Severity, read-only: the spec defaults
//     110h  Correctable Error Status, RW1CS: the 6 errors we detect
//     114h  ... Mask, read-only: Advisory Non-Fatal masked (the default)
//     118h  Capabilities and Control: First Error Pointer only, no ECRC
//     11Ch-128h  Header Log: not kept, reads 0
//   Our choice, to save gates: the spec has Masks and Severity read-write
//   (RWS) and a Header Log. Here a write to them changes nothing.
//
//   Sticky: rst_n is mac_rst_n (PERST#, clk_rst_gen), not dl_up. Status and
//   First Error Pointer stay over a link down and a Hot Reset, so the host
//   can read what took the link down (7.4, RW1CS and ROS).
//
//   Errors come in as one-clock pulses, sorted by config_space:
//     ue   uncorrectable errors
//     anf  the uncorrectable errors of an Advisory Non-Fatal case
//          (6.2.3.2.4): non-fatal, so they go the correctable way
//     ce   correctable errors
//   Out: the Device Status bits to set (det_*), the Messages to send (send_*).
//==========================================================================

module aer_cap
  import tl_pkg::*;
(
    input  logic               clk,
    input  logic               rst_n,          // mac_rst_n: sticky

    input  tl_cfg_acc_t        acc,
    output logic               hit,            // the access is to 100h-12Bh
    output logic        [31:0] rdata,

    input  aer_ue_t            ue,
    input  aer_ue_t            anf,
    input  aer_ce_t            ce,

    input  dev_ctl_t           dev_ctl,        // the reporting enables
    input  logic               serr_en,        // Command: SERR# Enable

    output logic               det_cor,        // Device Status: Correctable Error Detected
    output logic               det_nonfatal,   // ... Non-Fatal
    output logic               det_fatal,      // ... Fatal
    output logic               send_cor,       // ERR_COR
    output logic               send_nonfatal,  // ERR_NONFATAL
    output logic               send_fatal      // ERR_FATAL
);

  // ---- What we implement, and the fixed registers --------------------------

  localparam logic [31:0] AER_HDR = {12'h000, 4'h1, 16'h0001};
  localparam logic [9:0] R_AER_END = 10'h04A;  // 128h: the Header Log's last DW

  // the errors we detect: their Status bits; all others read 0
  localparam aer_ue_t UE_IMPL = '{
      dl_protocol: 1'b1,
      poisoned: 1'b1,
      cpl_timeout: 1'b1,
      unexp_cpl: 1'b1,
      overflow: 1'b1,
      malformed: 1'b1,
      ur: 1'b1,
      default: '0
  };
  localparam aer_ce_t CE_IMPL = '{
      receiver: 1'b1,
      bad_tlp: 1'b1,
      bad_dllp: 1'b1,
      replay_rollover: 1'b1,
      replay_timeout: 1'b1,
      advisory: 1'b1,
      default: '0
  };

  // Masks and Severity at their defaults (7.10.3, 7.10.4, 7.10.6). Severity:
  // Fatal for DL Protocol, Surprise Down, FC Protocol, Receiver Overflow,
  // Malformed TLP and Internal; a bit we lack keeps its default too.
  localparam aer_ue_t UE_MASK = '0;
  localparam aer_ue_t UE_SEV = '{
      dl_protocol: 1'b1,
      surprise_down: 1'b1,
      fc_protocol: 1'b1,
      overflow: 1'b1,
      malformed: 1'b1,
      internal: 1'b1,
      default: '0
  };
  // Advisory Non-Fatal masked, the spec's default (a bit of its own: Icarus 14
  // reads no member of a struct parameter)
  localparam bit ANF_MASKED = 1'b1;
  localparam aer_ce_t CE_MASK = '{advisory: ANF_MASKED, default: '0};

  // ---- Figure 6-2, with AER ------------------------------------------------

  // An Advisory case is one only while its severity is Non-Fatal
  // (6.2.4.3). Fatal, it goes the uncorrectable way.
  aer_ue_t ue_all;  // every uncorrectable error, by its own severity
  aer_ue_t ue_adv;  // the Advisory ones
  aer_ue_t ue_log;  // what sets Uncorrectable Error Status
  aer_ue_t ue_rep;  // ... and is reported: not masked
  aer_ce_t ce_all;  // every correctable error, Advisory Non-Fatal included
  aer_ue_t adv_rep;  // the Advisory ones that send ERR_COR

  assign ue_all = ue | (anf & UE_SEV);
  assign ue_adv = anf & ~UE_SEV;

  always_comb begin
    ce_all          = ce;
    ce_all.advisory = |ue_adv;
  end

  // An Advisory error sets its uncorrectable bit only if Advisory Non-Fatal
  // is not masked (6.2.4.3)
  assign ue_log       = (ue_all | (ANF_MASKED ? '0 : ue_adv)) & UE_IMPL;
  assign ue_rep       = ue_log & ~UE_MASK;

  // Device Status: logged whatever the masks (7.8.5)
  assign det_fatal    = |(ue_all & UE_SEV);
  assign det_nonfatal = |(ue_all & ~UE_SEV);
  assign det_cor      = |ce_all;

  // Messages. A UR is reported only with UR Reporting Enable, or SERR#
  // Enable on the uncorrectable side (Figure 6-2).
  aer_ue_t ue_msg;

  always_comb begin
    ue_msg     = ue_all & ~UE_MASK;
    ue_msg.ur  = ue_msg.ur & (dev_ctl.ur_report_en | serr_en);
    adv_rep    = ue_adv & ~UE_MASK;
    adv_rep.ur = adv_rep.ur & dev_ctl.ur_report_en;
  end

  assign send_fatal    = (|(ue_msg & UE_SEV)) & (dev_ctl.fatal_report_en | serr_en);
  assign send_nonfatal = (|(ue_msg & ~UE_SEV)) & (dev_ctl.nonfatal_report_en | serr_en);
  assign send_cor      = ((|(ce & ~CE_MASK)) | ((|adv_rep) & ~ANF_MASKED)) & dev_ctl.corr_report_en;

  // ---- The registers -------------------------------------------------------

  aer_ue_t       ue_sta;
  aer_ce_t       ce_sta;
  logic    [4:0] fep;  // First Error Pointer: a bit of ue_sta
  logic          fep_valid;  // ... that is set (6.2.4.2)

  // the lowest bit set: the First Error Pointer of errors in the same clock
  function automatic logic [4:0] first_bit(input logic [31:0] v);
    first_bit = '0;
    for (int i = 31; i >= 0; i--) begin
      if (v[i]) begin
        first_bit = 5'(i);
      end
    end
  endfunction

  logic [31:0] ue_sta_dw;
  assign       ue_sta_dw = ue_sta;
  assign       fep_valid = ue_sta_dw[fep];

  logic  wr_ue;
  logic  wr_ce;
  assign wr_ue = acc.write & (acc.regnum == R_AER_UE);
  assign wr_ce = acc.write & (acc.regnum == R_AER_CE);

  // an error in the same clock as its clear stays set
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ue_sta <= '0;
      ce_sta <= '0;
      fep    <= '0;
    end
    else begin
      ue_sta <= (ue_sta & ~(wr_ue ? cfg_w1c(acc.wdata, acc.be, UE_IMPL) : '0)) | ue_log;
      ce_sta <= (ce_sta & ~(wr_ce ? cfg_w1c(acc.wdata, acc.be, CE_IMPL) : '0)) | (ce_all & CE_IMPL);
      if (!fep_valid && (ue_rep != '0)) begin
        fep <= first_bit(ue_rep);
      end
    end
  end

  assign hit = (acc.regnum >= R_AER) & (acc.regnum <= R_AER_END);

  always_comb begin
    rdata = '0;
    unique0 case (acc.regnum)
      R_AER:      rdata = AER_HDR;
      R_AER_UE:   rdata = ue_sta;
      R_AER_UE_M: rdata = UE_MASK;
      R_AER_UE_S: rdata = UE_SEV;
      R_AER_CE:   rdata = ce_sta;
      R_AER_CE_M: rdata = CE_MASK;
      R_AER_CTL:  rdata = {27'd0, fep};
    endcase
  end

endmodule : aer_cap

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
