// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   mac_rx_watch: is the receiver still alive in L0? If not, the LTSSM goes
//   to Recovery, which trains the receiver anew (#48). Without it, an EP gone
//   deaf waits for the host to act.
//
//   In L0, "lost" goes high after
//   - 2 us without RxValid. PIPE 7.1, RxValid: symbol lock and valid data.
//     PCIe 2.1, 4.2.4.6: loss of Symbol lock is a Link Error, and Link Errors
//     may take the LTSSM from L0 to Recovery. The 2 us are our choice
//   - 128 us without a SKP Ordered Set, for a receiver that says "valid" but
//     gets nothing useful, or a host that has gone away. PCIe 2.1, Table 4-6:
//     a port may then infer Electrical Idle, and 4.2.6.5: with no EIOS before
//     it, it may go to Recovery. The host schedules one every 1180 to 1538
//     symbols (4.2.7.3), 6 us, and a TLP of 4 KB delays it by 16 us
//
//   Both are optional in the spec. Outside L0 it does nothing: there, Link
//   Errors must not change the LTSSM's state (4.2.4.6), and each state has its
//   timeout.
//
//   A SKP Ordered Set is COM and then at least one SKP: a repeater on the way
//   may have taken out the others (4.2.7).
//==========================================================================

module mac_rx_watch
  import pipe_pkg::*;
#(
    parameter int CYCLE_TIME = 32  // PCLK, ns
) (
    input  logic        clk,
    input  logic        rst,

    input  logic        l0,        // the LTSSM in L0
    input  logic        rx_valid,  // PIPE RxValid
    input  pipe_flags_t com,       // the received word's COM symbols
    input  pipe_flags_t skp,       // ... its SKP symbols

    output logic        lost       // until L0 is left
);

  // powers of 2, so the top bit says it: 2.05 us and 131 us at 31.25 MHz
  localparam int VALID_W = $clog2(2_000 / CYCLE_TIME);
  localparam int SKP_W   = $clog2(128_000 / CYCLE_TIME);

  logic [VALID_W:0] valid_cnt;  // clocks without RxValid
  logic [  SKP_W:0] skp_cnt;  // clocks without a SKP Ordered Set
  logic             com_last;  // the word before ended in COM
  logic             skp_os;

  always_comb begin
    skp_os = com_last & skp[0];
    for (int b = 1; b < DATA_BYTES; b++) begin
      skp_os |= com[b-1] & skp[b];
    end
  end

  always_ff @(posedge clk or posedge rst) begin
    if (rst) begin
      valid_cnt <= '0;
      skp_cnt   <= '0;
      com_last  <= 1'b0;
      lost      <= 1'b0;
    end
    else begin
      com_last <= com[DATA_BYTES-1];

      if (~l0 | rx_valid) begin
        valid_cnt <= '0;
      end
      else if (~valid_cnt[VALID_W]) begin
        valid_cnt <= valid_cnt + 1'b1;
      end

      if (~l0 | skp_os) begin
        skp_cnt <= '0;
      end
      else if (~skp_cnt[SKP_W]) begin
        skp_cnt <= skp_cnt + 1'b1;
      end

      lost <= l0 & (lost | valid_cnt[VALID_W] | skp_cnt[SKP_W]);
    end
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
