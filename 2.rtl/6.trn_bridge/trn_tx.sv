// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   trn_tx: TLPs from the SOC's AXI-Stream to the TL, through a register.
//==========================================================================

module trn_tx
  import trn_pkg::*;
(
    axis_if.slave  s_axis_tx,
    axis_if.master tx_tl,      // TLPs to the TL

    input  logic   clk,
    input  logic   core_rst_n
);

  logic [TRN_DATA_W-1:0] beat_tdata;
  logic                  beat_tlast;
  logic                  beat_rdy;

  logic  axi_beat_live;
  assign axi_beat_live = s_axis_tx.tvalid & s_axis_tx.tready;

  assign tx_tl.tdata   = beat_tdata;
  assign tx_tl.tlast   = beat_tlast;

  // s_axis_tx.tkeep and tuser are not read. The TL takes the length from
  // the header and supports no TX qualifier (see trn_compat).
  assign tx_tl.tkeep   = '1;
  assign tx_tl.tuser   = '0;

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      beat_tdata <= {TRN_DATA_W{1'b0}};
      beat_tlast <= 1'b0;
      beat_rdy   <= 1'b0;
    end
    else begin
      beat_tdata <= s_axis_tx.tdata;
      beat_tlast <= s_axis_tx.tlast;
      beat_rdy   <= axi_beat_live;
    end
  end

  assign tx_tl.tvalid = beat_rdy;

endmodule : trn_tx
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        May 24, 2024
// -----------------------------------------------------------------------------
