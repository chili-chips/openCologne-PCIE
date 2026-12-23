// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   rx_good: for the benches: the DLL's TLPs, once it has found them good, as a
//   stream of words without gaps. In the design that is the TL's part (tlp_rx).
//==========================================================================

module rx_good
  import pipe_pkg::*;
  import dll_pkg::*;
(
    input  logic       clk,
    axis_if.slave      rx,           // tuser: ok
    input  logic       dl_inactive,  // a link down cuts a TLP without tlast
    output logic       valid,
    output logic       first,
    output logic       last,
    output pipe_data_t data
);

  logic [65:0] in  [$];  // first, last, data of the TLP coming in
  logic [65:0] out [$];

  bit sop = 1;  // the next word is a TLP's first: the one after tlast

  assign rx.tready = 1'b1;
  initial {valid, first, last, data} = '0;

  always @(posedge clk) begin
    {valid, first, last, data} <= '0;
    if (out.size() != 0) begin
      valid               <= 1'b1;
      {first, last, data} <= out.pop_front();
    end
    if (dl_inactive) sop = 1;
    if (rx.tvalid) begin
      if (sop) in.delete();
      in.push_back({sop, rx.tlast, rx.tdata});
      sop = rx.tlast;
    end
    if (rx.tuser[0]) while (in.size() != 0) out.push_back(in.pop_front());
  end

endmodule : rx_good

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
