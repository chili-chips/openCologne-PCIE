// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_msi_doorbell: msi_doorbell (ON 1) on TRN, with a ready hw_pio below
//   and an MSI that is taken at once. 1-DW MemWrs, 3-DW and 4-DW headers,
//   to BAR0 0xF80-0xFFF and elsewhere, First DW BE 1111 or not, with MSI
//   Enable and Bus Master Enable on or off. Only a whole-DW write to the
//   doorbell with both on rings it: one MWr of that DW to BAR0_MSI_MARKER,
//   then one MSI (as the firmware, 3.sw/EP/main.c). Every write goes on to
//   the hw_pio below.
//==========================================================================

module tb_msi_doorbell
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
;
  logic clk = 1'b0, rst_n = 1'b0;
  always #(8 * 1ns / 2.0) clk = ~clk;

  logic msi_en, bme, msi_req, msi_rdy, pass;
  trn_rx_if rx_tl ();
  trn_rx_if rx_pio ();
  trn_tx_if tx_db ();

  msi_doorbell #(
      .ON(1'b1)
  ) dut (
      .clk         (clk),
      .rst_n       (rst_n),
      .completer_id(16'h0100),
      .msi_en      (msi_en),
      .bme         (bme),
      .msi_req     (msi_req),
      .msi_rdy     (msi_rdy),
      .pass        (pass),
      .rx_tl       (rx_tl),
      .rx_pio      (rx_pio),
      .tx_db       (tx_db)
  );

  assign rx_pio.rdy = 1'b1;
  assign tx_db.rdy = 1'b1;
  assign tx_db.free_words = '1;
  assign msi_rdy = msi_req;  // taken at once

  int errors = 0;
  int n_mwr = 0, n_msi = 0, n_pio = 0;  // the doorbell's MWrs, its MSIs, the TLPs on to hw_pio
  logic [31:0] mwr_dat;  // the last MWr's payload

  trn_dat_t tx_beat;  // first DW in [31:0]
  assign tx_beat = trn_dw_swap(tx_db.dat);

  always @(posedge clk) begin
    if (!rst_n) begin
      // before reset ends: the doorbell's flops are still random (+verilator+rand+reset+2)
    end
    else if (tx_db.vld && tx_db.rdy && tx_db.eof) begin
      n_mwr++;
      mwr_dat = tx_beat[63:32];
      if (tx_beat[31:0] != BAR0_MSI_MARKER) begin
        $display("[%0t] ERROR: the doorbell's MWr to %h, not BAR0_MSI_MARKER", $time, tx_beat[31:0]);
        errors++;
      end
    end
    if (rst_n && msi_req && msi_rdy) n_msi++;
    if (rst_n && rx_pio.vld && rx_pio.rdy && rx_pio.eof) n_pio++;
  end

  // a 1-DW MemWr on rx_tl: DW0 is dat[63:32] (trn_dw_swap)
  task automatic mwr(input bit four, input logic [31:0] addr, input logic [3:0] fbe, input logic [31:0] data);
    logic [31:0] h0, h1;
    h0 = {1'b0, four ? 2'b11 : 2'b10, 5'b00000, 14'd0, 10'd1};
    h1 = {16'h0000, 8'h00, 4'b0000, fbe};
    rx_tl.vld <= 1'b1;
    rx_tl.dat <= trn_dw_swap({h1, h0});
    rx_tl.eof <= 1'b0;
    do @(posedge clk); while (!rx_tl.rdy);
    rx_tl.dat <= four ? trn_dw_swap({addr, 32'h0}) : trn_dw_swap({data, addr});
    rx_tl.eof <= !four;
    do @(posedge clk); while (!rx_tl.rdy);
    if (four) begin
      rx_tl.dat <= trn_dw_swap({32'h0, data});
      rx_tl.eof <= 1'b1;
      do @(posedge clk); while (!rx_tl.rdy);
    end
    rx_tl.vld <= 1'b0;
    rx_tl.eof <= 1'b0;
    repeat (8) @(posedge clk);
  endtask

  // one write, and whether it must ring the doorbell
  task automatic one(input string what, input bit four, input logic [31:0] addr, input logic [3:0] fbe, input bit en,
                     input bit bm);
    int m0, s0, p0;
    logic [31:0] data;
    bit ring;
    data   = $urandom;
    msi_en = en;
    bme    = bm;
    m0     = n_mwr;
    s0     = n_msi;
    p0     = n_pio;
    ring   = (addr[11:7] == 5'h1F) && (fbe == 4'hF) && en && bm;
    mwr(four, addr, fbe, data);
    if ((n_mwr - m0) != int'(ring) || (n_msi - s0) != int'(ring) || (n_pio - p0) != 1 || (ring && mwr_dat != data)) begin
      $display("[%0t] ERROR: %s: %0d MWr, %0d MSI, %0d on to hw_pio; expected %0d, %0d, 1", $time, what, n_mwr - m0,
               n_msi - s0, n_pio - p0, ring, ring);
      errors++;
    end
  endtask

  initial begin
    rx_tl.vld     = 1'b0;
    rx_tl.eof     = 1'b0;
    rx_tl.dat     = '0;
    rx_tl.bar_hit = '0;
    rx_tl.cpl     = 1'b0;
    rx_tl.dma_csr = 1'b0;
    msi_en        = 1'b1;
    bme           = 1'b1;
    repeat (4) @(posedge clk);
    rst_n <= 1'b1;
    repeat (4) @(posedge clk);
    for (int four = 0; four < 2; four++) begin
      one("doorbell, BE 1111", four[0], 32'h0F80, 4'hF, 1, 1);
      one("doorbell at 0xFFC, BE 1111", four[0], 32'h0FFC, 4'hF, 1, 1);
      one("doorbell, BE 0011 (nit 8)", four[0], 32'h0F80, 4'h3, 1, 1);
      one("doorbell, BE 1000", four[0], 32'h0F84, 4'h8, 1, 1);
      one("doorbell, BE 0000", four[0], 32'h0F88, 4'h0, 1, 1);
      one("doorbell, MSI Enable off", four[0], 32'h0F80, 4'hF, 0, 1);
      one("doorbell, Bus Master Enable off", four[0], 32'h0F80, 4'hF, 1, 0);
      one("below the doorbell, BE 1111", four[0], 32'h0F7C, 4'hF, 1, 1);
    end
    repeat (20) @(posedge clk);
    $display("tb_msi_doorbell: %0d writes rang the doorbell", n_mwr);
    $display("=== SUMMARY: %0d errors ===", errors);
    if (errors == 0) $display("TEST PASSED");
    else $display("TEST FAILED");
    $finish;
  end
endmodule : tb_msi_doorbell

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 9, 2026
// -----------------------------------------------------------------------------
