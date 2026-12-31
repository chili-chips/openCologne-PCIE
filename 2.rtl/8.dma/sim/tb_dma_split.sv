// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_split: dma_top's RX side, requests on their way down (rx_dn).
//   Random MRd and MWr, 3-DW and 4-DW headers, random Requester IDs, with
//   gaps on rx_tl and random tready on rx_dn. The DMA stays idle.
//   Checked on every TLP down:
//   - it arrives whole and unchanged;
//   - dn_req, the read flag that ends the DMA's turn on TX, is set on the
//     first beat of a MRd only, never on a MWr.
//==========================================================================

module tb_dma_split
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import dma_pkg::*;
  import rnd_pkg::*;
;

  localparam int CLK_PERIOD = 10;
  localparam pcie_id_t EP_ID = '{bus: 8'h05, device: 5'd0, func: 3'd0};

  int unsigned seed = 1;
  int          n_tlps = 2000;

  logic clk = 1'b0;
  logic rst_n = 1'b0;

  always #(CLK_PERIOD / 2 * 1ns) clk = ~clk;

  cfg_if cfg ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(core_rx_user_t))) rx_tl ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(core_rx_user_t))) rx_dn ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) tx_tl ();
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) tx_dn ();
  axis_if #(.DATA_W(DMA_WORD_W)) dma_src ();
  axis_if #(.DATA_W(DMA_WORD_W)) dma_snk ();

  // Sideband: Bus Master Enable clear, so the DMA never starts
  assign cfg.id       = EP_ID;
  assign cfg.msi_en   = 1'b0;
  assign cfg.bme      = 1'b0;
  assign cfg.int_rdy  = 1'b0;
  assign cfg.command  = '0;
  assign cfg.dcommand = '0;
  assign cfg.cto_dis  = 1'b0;
  assign cfg.rd_sent  = 1'b0;
  assign cfg.rd_drop  = 1'b0;
  assign cfg.wr_drop  = '0;
  assign cfg.rd_tag   = '0;
  assign cfg.fc_nph   = 8'h7F;
  assign cfg.nph_in   = 1'b0;

  assign tx_tl.tready = 1'b1;
  assign tx_dn.tvalid = 1'b0;
  assign tx_dn.tdata  = '0;
  assign tx_dn.tkeep  = '1;
  assign tx_dn.tuser  = '0;
  assign tx_dn.tlast  = 1'b0;

  // the user's streams: idle, the DMA never starts
  assign dma_src.tready = 1'b1;
  assign dma_snk.tvalid = 1'b0;
  assign dma_snk.tdata  = '0;
  assign dma_snk.tkeep  = '1;
  assign dma_snk.tuser  = '0;
  assign dma_snk.tlast  = 1'b1;

  dma_top dut (
      .clk        (clk),
      .rst_n      (rst_n),
      .mac_rst_n  (rst_n),
      .cfg        (cfg),
      .link_up    (1'b1),
      .msi        (  /*LINT:OK*/),
      .cpl_err    (  /*LINT:OK*/),
      .rd_pend    (  /*LINT:OK*/),
      .link_cnt   ('0),
      .rx_tl      (rx_tl),
      .rx_dn      (rx_dn),
      .tx_tl      (tx_tl),
      .tx_dn      (tx_dn),
      .tx_tl_free ('1),
      .tx_dn_free (  /*LINT:OK*/),
      .dma_src    (dma_src),
      .dma_snk    (dma_snk)
  );

  typedef logic [31:0] dws_t[$];

  dws_t exp_tlp[$];  // the TLPs sent, in order
  int   errors = 0;
  int   n_rd = 0, n_wr = 0, n_seen = 0;

  // A request: Fmt, Type 00000 (Memory), Length; DW1 the Requester ID
  function automatic dws_t new_tlp();
    dws_t        d;
    bit          wr = 1'(urnd() % 2);
    bit          four = 1'(urnd() % 2);
    int          len = 1 + int'(urnd() % 8);
    logic [15:0] req_id = 16'(urnd());  // bus bit 6 at random: DW1 bit 30
    d.push_back({1'b0, wr, four, 5'b00000, 8'h00, 6'd0, 10'(len)});
    d.push_back({req_id, 8'(urnd()), (len == 1) ? 4'h0 : 4'hF, 4'hF});
    if (four) d.push_back(32'h0000_0001);
    d.push_back(urnd() & ~32'h3);
    if (wr) begin
      for (int k = 0; k < len; k++) d.push_back(urnd());
    end
    return d;
  endfunction

  // ---- rx_tl: a request, beat by beat; DW0 in [31:0] ----------------------
  initial begin
    rx_tl.tvalid = 1'b0;
    rx_tl.tlast  = 1'b0;
    rx_tl.tdata  = '0;
    rx_tl.tkeep  = '1;
    rx_tl.tuser  = '0;  // a request to BAR0, not for the DMA's registers
    void'($value$plusargs("seed=%d", seed));  // urnd reads it too
    void'($value$plusargs("tlps=%d", n_tlps));
    repeat (4) @(posedge clk);
    rst_n <= 1'b1;
    repeat (4) @(posedge clk);
    for (int n = 0; n < n_tlps; n++) begin
      automatic dws_t d = new_tlp();
      exp_tlp.push_back(d);
      if (d[0][30]) n_wr++;
      else n_rd++;
      for (int k = 0; k < d.size(); k += 2) begin
        while ((urnd() % 4) == 0) begin  // a gap
          rx_tl.tvalid <= 1'b0;
          @(posedge clk);
        end
        rx_tl.tdata  <= {(k + 1 < d.size()) ? d[k+1] : 32'h0, d[k]};
        rx_tl.tlast  <= (k + 2 >= d.size());
        rx_tl.tvalid <= 1'b1;
        do @(posedge clk); while (!rx_tl.tready);
      end
      rx_tl.tvalid <= 1'b0;
      rx_tl.tlast  <= 1'b0;
    end
    repeat (50) @(posedge clk);
    if (n_seen != n_tlps || exp_tlp.size() != 0) begin
      $error("%0d TLPs down of %0d sent", n_seen, n_tlps);
      errors++;
    end
    $display("tb_dma_split: seed %0d, %0d MRd, %0d MWr down", seed, n_rd, n_wr);
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

  // ---- rx_dn: whole, unchanged, dn_req on a read's first beat -------------
  logic [31:0] got[$];

  always @(posedge clk) begin
    rx_dn.tready <= (urnd() % 3) != 0;
    if (rst_n && rx_dn.tvalid && rx_dn.tready) begin
      if (got.size() == 0) begin
        automatic logic [31:0] h0 = rx_dn.tdata[31:0];
        if (dut.dn_req !== ~h0[30]) begin
          $error("dn_req %b on a %s, DW0 %h DW1 %h: expected %b", dut.dn_req, h0[30] ? "MWr" : "MRd",
                 h0, rx_dn.tdata[63:32], ~h0[30]);
          errors++;
        end
      end
      else if (dut.dn_req !== 1'b0) begin
        $error("dn_req set inside a TLP, at DW %0d", got.size());
        errors++;
      end
      got.push_back(rx_dn.tdata[31:0]);
      got.push_back(rx_dn.tdata[63:32]);
      if (rx_dn.tlast) begin
        automatic dws_t e;
        if (exp_tlp.size() != 0) e = exp_tlp.pop_front();
        if (got.size() != 2 * ((e.size() + 1) / 2)) begin
          $error("TLP %0d down: %0d DWs, expected %0d", n_seen, got.size(), e.size());
          errors++;
        end
        else begin
          for (int k = 0; k < e.size(); k++) begin
            if (got[k] !== e[k]) begin
              $error("TLP %0d down: DW %0d %h, expected %h", n_seen, k, got[k], e[k]);
              errors++;
              break;
            end
          end
        end
        got.delete();
        n_seen++;
      end
    end
  end

endmodule : tb_dma_split
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 22, 2026
// -----------------------------------------------------------------------------
