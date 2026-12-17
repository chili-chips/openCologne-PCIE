// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   trn_tx: TLPs from the SOC's AXI-Stream to the TL (trn_tx_if), with the DWs swapped.
//==========================================================================

module trn_tx
  import trn_pkg::*;
(
    axis_if.slave s_axis_tx,
    trn_tx_if.src trn_tx,     // TLPs to the TL

    input  logic  clk,
    input  logic  core_rst_n
);


  logic [TRN_DATA_W-1:0] beat_tdata;
  logic                  beat_tvalid;
  logic                  beat_tlast;

  logic                  trn_pkt_started;
  logic                  beat_rdy;

  logic  axi_beat_live;
  assign axi_beat_live = s_axis_tx.tvalid & s_axis_tx.tready;

  assign trn_tx.dat    = trn_dw_swap(beat_tdata);

  assign trn_tx.sof    = beat_tvalid & ~trn_pkt_started;

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      trn_pkt_started <= 1'b0;
    end
    else begin
      if (trn_tx.sof && trn_tx.vld && trn_tx.rdy && !trn_tx.eof) begin
        trn_pkt_started <= 1'b1;
      end
      else if (trn_pkt_started && trn_tx.eof && trn_tx.vld) begin
        trn_pkt_started <= 1'b0;
      end
    end
  end

  assign trn_tx.eof = beat_tlast;

  // s_axis_tx.tkeep and tuser are not read. The TL takes the length from
  // the header and supports no TX qualifier (see trn_compat).
  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      beat_tdata  <= {TRN_DATA_W{1'b0}};
      beat_tvalid <= 1'b0;
      beat_tlast  <= 1'b0;
      beat_rdy    <= 1'b0;
    end
    else begin
      beat_tdata  <= s_axis_tx.tdata;
      beat_tvalid <= s_axis_tx.tvalid;
      beat_tlast  <= s_axis_tx.tlast;
      beat_rdy    <= axi_beat_live;
    end
  end

  assign trn_tx.vld = beat_rdy;

endmodule : trn_tx
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        May 24, 2024
// -----------------------------------------------------------------------------
