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
//   dma_rx_split: TRN RX from the TL, split three ways, each TLP whole:
//
//     - Completions (Cpl, CplD, CplLk, CplDLk) to the DMA (dma_tags);
//     - 3-DW Memory requests to BAR0 0x8000-0xFFFF (address bit 15) to
//       LitePCIe's registers (dma_csr);
//     - every other request on to pio_bar2 and trn_bridge, as before.
//
//   The address is in the second beat, so the first beat waits in a one-beat
//   hold until the second is there; then the TLP goes its way. Every TLP has
//   two beats at least (3 DWs). A 4-DW header goes on to the firmware. With
//   the DMA in, no Completion reaches the SOC: the EP firmware sends no reads.
//==========================================================================

module dma_rx_split
  import tl_pkg::*;
  import trn_pkg::*;
(
    input  logic  clk,
    input  logic  rst_n,

    trn_rx_if.dst rx,      // from the TL
    trn_rx_if.src rx_req,  // requests: to pio_bar2 / trn_bridge
    trn_rx_if.src rx_cpl,  // Completions: to dma_tags
    trn_rx_if.src rx_csr   // requests to BAR0 0x8000-0xFFFF: to dma_csr
);

  typedef enum logic [1:0] {
    W_REQ = 2'd0,
    W_CPL = 2'd1,
    W_CSR = 2'd2
  } way_e;

  // the hold: one beat
  logic     h_vld;
  logic     h_first;  // the TLP's first beat
  trn_dat_t h_dat;
  logic     h_eof;
  logic     h_bar2;
  way_e     way_q;  // the TLP's way, from its second beat on

  dw0_t     h_dw0;
  dw2_t     rx_dw2;
  logic     is_cpl;
  logic     is_csr;
  way_e     way;
  logic     o_vld;  // the held beat may go
  logic     o_rdy;
  logic     o_go;

  assign h_dw0 = dw0_t'(h_dat[63:32]);  // TRN: DW0 in [63:32]
  assign rx_dw2 = dw2_t'(rx.dat[63:32]);  // the second beat: DW2 in [63:32]
  assign is_cpl = (h_dw0.tlp_type == TLP_TYPE_CPL) | (h_dw0.tlp_type == TLP_TYPE_CPL_LK);
  assign is_csr = ~h_bar2 & ~h_dw0.fmt[0] & (h_dw0.tlp_type == TLP_TYPE_MEM)
                & rx_dw2.addr_lo.addr[13];  // address bit 15

  always_comb begin
    way = way_q;
    if (h_first) begin
      if (is_cpl) begin
        way = W_CPL;
      end
      else if (is_csr) begin
        way = W_CSR;
      end
      else begin
        way = W_REQ;
      end
    end
  end

  // a first beat goes once the second is there (a Completion at once)
  assign o_vld       = h_vld & (~h_first | is_cpl | rx.vld);
  assign o_rdy       = (way == W_CPL) ? rx_cpl.rdy : (way == W_CSR) ? rx_csr.rdy : rx_req.rdy;
  assign o_go        = o_vld & o_rdy;
  assign rx.rdy      = ~h_vld | o_go;

  assign rx_req.dat  = h_dat;
  assign rx_req.eof  = h_eof;
  assign rx_req.bar2 = h_bar2;
  assign rx_req.vld  = o_vld & (way == W_REQ);
  assign rx_cpl.dat  = h_dat;
  assign rx_cpl.eof  = h_eof;
  assign rx_cpl.bar2 = 1'b0;
  assign rx_cpl.vld  = o_vld & (way == W_CPL);
  assign rx_csr.dat  = h_dat;
  assign rx_csr.eof  = h_eof;
  assign rx_csr.bar2 = 1'b0;
  assign rx_csr.vld  = o_vld & (way == W_CSR);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      h_vld   <= 1'b0;
      h_first <= 1'b1;
      h_dat   <= '0;
      h_eof   <= 1'b0;
      h_bar2  <= 1'b0;
      way_q   <= W_REQ;
    end
    else begin
      if (o_go) begin
        way_q   <= way;
        h_first <= h_eof;  // the next beat starts a TLP
      end
      if (rx.vld && rx.rdy) begin
        h_vld  <= 1'b1;
        h_dat  <= rx.dat;
        h_eof  <= rx.eof;
        h_bar2 <= rx.bar2;
      end
      else if (o_go) begin
        h_vld <= 1'b0;
      end
    end
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
