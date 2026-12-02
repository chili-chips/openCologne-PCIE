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
//   dma_rx_split: TRN RX from the TL, split in two. Completions (Cpl, CplD,
//   CplLk, CplDLk) go to the DMA (dma_tags); requests go on to pio_bar2 and
//   trn_bridge, as before. The first beat's DW0 picks the way, and the whole
//   TLP follows it. With the DMA in, no Completion reaches the SOC: the EP
//   firmware sends no reads.
//==========================================================================

module dma_rx_split
  import tl_pkg::*;
  import trn_pkg::*;
(
    input  logic  clk,
    input  logic  rst_n,

    trn_rx_if.dst rx,      // from the TL
    trn_rx_if.src rx_req,  // requests: to pio_bar2 / trn_bridge
    trn_rx_if.src rx_cpl   // Completions: to dma_tags
);

  logic mid;  // inside a TLP: its first beat has moved
  logic sel_q;  // its way: 1 to the DMA
  logic is_cpl;  // the first beat's TLP is a Completion
  logic sel;
  dw0_t dw0;

  assign dw0         = dw0_t'(rx.dat[63:32]);  // TRN: DW0 in [63:32]
  assign is_cpl      = (dw0.tlp_type == TLP_TYPE_CPL) | (dw0.tlp_type == TLP_TYPE_CPL_LK);
  assign sel         = mid ? sel_q : is_cpl;

  assign rx_req.dat  = rx.dat;
  assign rx_req.eof  = rx.eof;
  assign rx_req.bar2 = rx.bar2;
  assign rx_req.vld  = rx.vld & ~sel;
  assign rx_cpl.dat  = rx.dat;
  assign rx_cpl.eof  = rx.eof;
  assign rx_cpl.bar2 = 1'b0;
  assign rx_cpl.vld  = rx.vld & sel;
  assign rx.rdy      = sel ? rx_cpl.rdy : rx_req.rdy;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mid   <= 1'b0;
      sel_q <= 1'b0;
    end
    else if (rx.vld && rx.rdy) begin
      mid   <= ~rx.eof;
      sel_q <= sel;
    end
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
