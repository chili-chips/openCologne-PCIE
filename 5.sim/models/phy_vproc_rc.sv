// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   phy_vproc_rc: the phy_top socket with IFACE=pipe, the host at the PIPE.
//   It is the PHY side of pipe_if for our MAC, PCLK from the test bench: a
//   wrapper of openPCIE_BFM's 2.rtl/pipe_phy_core.sv (vip/openPCIE_BFM), which gives the
//   PIPE handshakes (PhyStatus, receiver detection) and electrical idle both
//   ways (NOSIG on the host's data). PIPE Reset# (pipe.reset_n: rst_pipe_n,
//   PERST#) resets it, as it resets phy_top's SerDes: phy_rdy drops, and with
//   it mac_rst_n (clk_rst_gen); a PERST# in the run reaches the MAC as on the chip
//==========================================================================

module phy_vproc_rc
  import pipe_pkg::*;
#(
    parameter int DATA_BYTES = 8
) (
    input  logic                    pclk,
    input  logic                    rst_n,
           pipe_if.phy              pipe,
    output logic                    phy_rdy,
    // the host, one symbol per element (openPCIE_BFM_pkg): host_rx with the
    // Receiver Errors this PHY reports (none: pipe_phy_core)
    input  openPCIE_BFM_pkg::vh_sym_t    [DATA_BYTES-1:0] host_tx,
    output openPCIE_BFM_pkg::vh_rx_sym_t [DATA_BYTES-1:0] host_rx
);
  assign pipe.pclk = pclk;

  // RxStatus of our one lane: pipe_phy_core's rx_status_lane, as PIPE has it
  // per lane. Plain bits; the interface's an enum (a cast: XSIM takes no
  // implicit one at a port)
  logic [0:0][2:0] rx_status;
  assign pipe.rx_status = rx_status_e'(rx_status[0]);

  pipe_phy_core #(
      .LANES        (1),
      .BYTES        (DATA_BYTES),
      .RDY_LAT      (15),
      .RCVRDET_LAT  (4)     // 128 ns: the SerDes BFM detects in 120 ns
  ) u_core (
      .pclk         (pclk),
      .rst_n        (rst_n && pipe.reset_n),
      .phy_rdy      (phy_rdy),

      .mac_reset    (!pipe.reset_n),
      .powerdown    (pipe.power_down),
      .rate         (1'b0),               // Gen1 only
      .tx_detect_rx (pipe.tx_detect_rx),
      .tx_elec_idle (pipe.tx_elec_idle),
      .tx_data      (pipe.tx.data),
      .tx_datak     (pipe.tx.kcode),

      .phy_status   (pipe.phy_status),
      .rx_status    (),                   // one for all lanes: unused
      .rx_status_lane (rx_status),
      .rx_valid     (pipe.rx_valid),
      .rx_elec_idle (pipe.rx_elec_idle),
      .rx_data      (pipe.rx.data),
      .rx_datak     (pipe.rx.kcode),

      .rcvr_present (1'b1),
      .host_rx      (host_rx),
      .host_tx      (host_tx)
  );
endmodule : phy_vproc_rc

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 21, 2026
// -----------------------------------------------------------------------------
