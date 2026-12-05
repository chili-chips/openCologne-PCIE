// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   fc_credit: flow control (2.6.1): the host's credit limits, from InitFC and
//   UpdateFC, what we have used of them, and the credits we give the host.
//==========================================================================

module fc_credit
  import tl_pkg::*;
  import dll_pkg::*;
(
    input  logic           clk,
    input  logic           rst_n,
    input  logic           rx_rst_n,
    input  logic           dl_inactive,
    input  fc_dllp_t       rx_dllp,
    output fc_tx_t   [2:0] tx_fc,
    input  fc_rel_t        consume,
    input  fc_rel_t        rel_a,        // a TLP has left the receive queues: its credits are free
    input  fc_rel_t        rel_b,
    output fc_cred_t [1:0] alloc,        // credits given to the host so far, P and NP (2.6.1.2)
    output logic     [1:0] alloc_new     // a pulse as they grow: the DLL owes an UpdateFC
);

  // 0 = infinite: such a count never moves, and needs no UpdateFC (2.6.1)
  localparam fc_cred_t [1:0] INIT = {INIT_NPH, INIT_NPD, INIT_PH, INIT_PD};

  logic fc_dllp;
  logic fc_init;
  logic fc_update;

  assign fc_dllp = rx_dllp.valid
                 & (rx_dllp.packet_type != DLLP_OTHER)
                 & (rx_dllp.update_type != FC_RSVD);
  assign fc_init = (rx_dllp.packet_type == DLLP_INITFC1) | (rx_dllp.packet_type == DLLP_INITFC2);
  assign fc_update = (rx_dllp.packet_type == DLLP_UPDATEFC);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      tx_fc <= '0;
    end
    else if (dl_inactive) begin
      tx_fc <= '0;
    end
    else begin
      if (fc_dllp && fc_init && !tx_fc[rx_dllp.update_type].init) begin
        tx_fc[rx_dllp.update_type].limit    <= rx_dllp.cred;
        tx_fc[rx_dllp.update_type].inf_hdr  <= (rx_dllp.cred.hdr == 8'd0);
        tx_fc[rx_dllp.update_type].inf_data <= (rx_dllp.cred.data == 12'd0);
        tx_fc[rx_dllp.update_type].init     <= 1'b1;
      end
      else if (fc_dllp && fc_update && tx_fc[rx_dllp.update_type].init) begin
        if (!tx_fc[rx_dllp.update_type].inf_hdr) begin
          tx_fc[rx_dllp.update_type].limit.hdr <= rx_dllp.cred.hdr;
        end
        if (!tx_fc[rx_dllp.update_type].inf_data) begin
          tx_fc[rx_dllp.update_type].limit.data <= rx_dllp.cred.data;
        end
      end
      if (consume.valid) begin
        tx_fc[consume.fc_class].consumed.hdr <= tx_fc[consume.fc_class].consumed.hdr + 8'd1;
        tx_fc[consume.fc_class].consumed.data <= tx_fc[consume.fc_class].consumed.data +
            consume.data;
      end
    end
  end

  for (genvar c = 0; c < 2; c++) begin : g_alloc  // FC_P, FC_NP
    logic hit_a, hit_b;
    fc_cred_t inc;
    assign hit_a    = rel_a.valid & (rel_a.fc_class == fc_class_e'(c));
    assign hit_b    = rel_b.valid & (rel_b.fc_class == fc_class_e'(c));
    assign inc.hdr  = 8'(hit_a) + 8'(hit_b);
    assign inc.data = (hit_a ? rel_a.data : 12'd0) + (hit_b ? rel_b.data : 12'd0);

    always_ff @(posedge clk or negedge rx_rst_n) begin
      if (!rx_rst_n) begin
        alloc[c]     <= INIT[c];
        alloc_new[c] <= 1'b0;
      end
      else begin
        alloc_new[c] <= (INIT[c] != '0) & (hit_a | hit_b);
        if (INIT[c].hdr != 8'd0) begin
          alloc[c].hdr <= alloc[c].hdr + inc.hdr;
        end
        if (INIT[c].data != 12'd0) begin
          alloc[c].data <= alloc[c].data + inc.data;
        end
      end
    end
  end

endmodule : fc_credit

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 21, 2026
// -----------------------------------------------------------------------------
