// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   trn_rx: TLPs from the TL (trn_rx_if) to the SOC's AXI-Stream, with the DWs
//   swapped; a beat is held when the SOC is not ready.
//==========================================================================

module trn_rx
  import axis_pkg::*;
  import trn_pkg::*;
(
    axis_if.master m_axis_rx,
    trn_rx_if.dst  trn_rx,     // TLPs from the TL

    input  logic   clk,
    input  logic   core_rst_n
);

  logic     rx_tlast;

  trn_dat_t rx_dat_swapped;
  trn_dat_t rx_dat_prev;

  logic     data_hold;
  logic     data_prev;

  logic     rx_eof_prev;
  logic     rx_vld_prev;

  // a TLP always starts whole: DL_Down resets the TL RX and trn_rx on the
  // same edge, and the TL holds a TLP at its first beat until rdy

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      rx_dat_prev <= '0;
      rx_vld_prev <= 1'b0;
      rx_eof_prev <= 1'b0;
    end
    else begin
      if (trn_rx.rdy) begin
        rx_dat_prev <= rx_dat_swapped;
        rx_vld_prev <= trn_rx.vld;
        rx_eof_prev <= trn_rx.eof;
      end
    end
  end

  assign rx_dat_swapped = trn_dw_swap(trn_rx.dat);

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      m_axis_rx.tdata <= {TRN_DATA_W{1'b0}};
    end
    else begin
      if (!data_hold) begin
        if (data_prev) begin
          m_axis_rx.tdata <= rx_dat_prev;
        end
        else begin
          m_axis_rx.tdata <= rx_dat_swapped;
        end
      end
    end
  end

  assign data_hold = (~m_axis_rx.tready & m_axis_rx.tvalid);

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      data_prev <= 1'b0;
    end
    else begin
      data_prev <= data_hold;
    end
  end

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      m_axis_rx.tvalid <= 1'b0;
      rx_tlast         <= 1'b0;
    end
    else begin
      if (!data_hold) begin
        if (data_prev) begin
          m_axis_rx.tvalid <= rx_vld_prev;
          rx_tlast         <= rx_eof_prev;
        end
        else begin
          m_axis_rx.tvalid <= trn_rx.vld;
          rx_tlast         <= trn_rx.eof;
        end
      end
    end
  end

  assign m_axis_rx.tlast = rx_tlast;

  // the SOC reads tdata, tvalid and tlast only: no tkeep, and no tuser (BAR
  // hit, poisoned, ECRC error) from TRN RX
  assign m_axis_rx.tkeep = KEEP_ALL;
  assign m_axis_rx.tuser = '0;

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      trn_rx.rdy <= 1'b0;
    end
    else begin
      if (m_axis_rx.tvalid) begin
        trn_rx.rdy <= m_axis_rx.tready;
      end
      else begin
        trn_rx.rdy <= 1'b1;
      end
    end
  end

endmodule : trn_rx
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        May 24, 2024
// -----------------------------------------------------------------------------
