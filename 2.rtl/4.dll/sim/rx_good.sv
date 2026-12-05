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
    input  tlp_rx_t    rx,
    output logic       valid,
    output logic       first,
    output logic       last,
    output pipe_data_t data
);

  logic [65:0] in  [$];  // first, last, data of the TLP coming in
  logic [65:0] out [$];

  initial {valid, first, last, data} = '0;

  always @(posedge clk) begin
    {valid, first, last, data} <= '0;
    if (out.size() != 0) begin
      valid               <= 1'b1;
      {first, last, data} <= out.pop_front();
    end
    if (rx.valid) begin
      if (rx.first) in.delete();
      in.push_back({rx.first, rx.last, rx.data});
    end
    if (rx.ok) while (in.size() != 0) out.push_back(in.pop_front());
  end

endmodule : rx_good

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
