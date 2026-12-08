// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   soc_user_model: the user's logic behind a hw_pio, for the 3-BAR test: a
//   memory on soc_if (slave) of WORDS 32-bit words, aliased over the address,
//   that answers each request after 0 to 3 clocks (rdy for one clock, rdat
//   on a read). In pcie_top in place of the tie-off, with `define
//   SOC_USER_MODEL (5.sim/Makefile, when top_pkg has a BARn_SOC_IF 1).
//==========================================================================

module soc_user_model #(
    parameter int WORDS = 1024
) (
    soc_if.SLV bus
);

  logic [31:0] mem[WORDS];
  int          wait_n = -1;

  initial begin
    for (int i = 0; i < WORDS; i++) mem[i] = '0;
  end

  always @(posedge bus.clk or negedge bus.arst_n) begin
    if (!bus.arst_n) begin
      bus.rdy  <= 1'b0;
      bus.rdat <= '0;
      wait_n = -1;
    end
    else if (bus.rdy) begin
      bus.rdy <= 1'b0;
    end
    else if (bus.vld) begin
      if (wait_n < 0) wait_n = int'($urandom_range(3));
      if (wait_n == 0) begin
        automatic int a = int'(bus.addr) % WORDS;
        for (int i = 0; i < 4; i++) begin
          if (bus.we[i]) mem[a][8*i+:8] <= bus.wdat[8*i+:8];
        end
        if (bus.we == '0) begin
          bus.rdat <= mem[a];
        end
        bus.rdy <= 1'b1;
        wait_n = -1;
      end
      else begin
        wait_n--;
      end
    end
  end

endmodule : soc_user_model

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 8, 2026
// -----------------------------------------------------------------------------
