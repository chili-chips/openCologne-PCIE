// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   trn_rx: TLPs from the TL to the SOC's AXI-Stream, through a register.
//   A beat is held while the SOC is not ready. The BAR hit goes along in
//   tuser (rx_tuser_t).
//==========================================================================

module trn_rx
  import axis_pkg::*;
  import trn_pkg::*;
(
    axis_if.master m_axis_rx,
    axis_if.slave  rx_tl,      // TLPs from the TL; tuser: core_rx_user_t

    input  logic   clk,
    input  logic   core_rst_n
);

  logic          rx_tlast;

  core_rx_user_t rx_tuser;  // the beat's flags from the TL

  trn_dat_t      rx_dat_prev;
  bar_hit_t      rx_hit_prev;
  bar_hit_t      rx_hit;  // the BAR hit of the beat on m_axis_rx
  rx_tuser_t     soc_tuser;  // ... in m_axis_rx's tuser

  logic          data_hold;
  logic          data_prev;

  logic          rx_eof_prev;
  logic          rx_vld_prev;

  // A TLP always starts whole. DL_Down resets the TL RX and trn_rx on the
  // same edge, and the TL holds a TLP at its first beat until rdy.

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      rx_dat_prev <= '0;
      rx_hit_prev <= '0;
      rx_vld_prev <= 1'b0;
      rx_eof_prev <= 1'b0;
    end
    else begin
      if (rx_tl.tready) begin
        rx_dat_prev <= rx_tl.tdata;
        rx_hit_prev <= rx_tuser.bar_hit;
        rx_vld_prev <= rx_tl.tvalid;
        rx_eof_prev <= rx_tl.tlast;
      end
    end
  end

  assign rx_tuser = core_rx_user_t'(rx_tl.tuser);

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      m_axis_rx.tdata <= {TRN_DATA_W{1'b0}};
      rx_hit          <= '0;
    end
    else begin
      if (!data_hold) begin
        if (data_prev) begin
          m_axis_rx.tdata <= rx_dat_prev;
          rx_hit          <= rx_hit_prev;
        end
        else begin
          m_axis_rx.tdata <= rx_tl.tdata;
          rx_hit          <= rx_tuser.bar_hit;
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
          m_axis_rx.tvalid <= rx_tl.tvalid;
          rx_tlast         <= rx_tl.tlast;
        end
      end
    end
  end

  assign m_axis_rx.tlast = rx_tlast;

  // tuser: the BAR hit. err_fwd is 0, as trn_compat's trn_rerrfwd; no ECRC.
  // tkeep: all bytes. The SOC itself reads neither.
  assign m_axis_rx.tkeep = KEEP_ALL;
  always_comb begin
    soc_tuser         = '0;
    soc_tuser.bar_hit = rx_hit;
  end
  assign m_axis_rx.tuser = soc_tuser;

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      rx_tl.tready <= 1'b0;
    end
    else begin
      if (m_axis_rx.tvalid) begin
        rx_tl.tready <= m_axis_rx.tready;
      end
      else begin
        rx_tl.tready <= 1'b1;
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
