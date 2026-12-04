// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   mac_top: the MAC, between the PIPE and the DLL: mac_rx and mac_tx move the
//   symbols, ltssm says what they do.
//==========================================================================

module mac_top
  import top_pkg::*;
  import pipe_pkg::*;
  import mac_pkg::*;
#(
    // Detect.Quiet and Detect.Active timeout, in us: top_pkg's, 12 ms by the
    // spec. A test bench of two of these MACs may shorten it: both start
    // electrically idle, so neither leaves Detect.Quiet before the timeout.
    parameter int DETECT_TIMEOUT_US = MAC_DETECT_TIMEOUT_US
) (
    input  logic rst_n,

    pipe_if.mac  pipe,   // PIPE, MAC side (Reset# comes from the parent)
    mac_if.mac   mac     // to and from the DLL, and the link state
);

  // mac_rx <-> ltssm <-> mac_tx
  rx_os_t  os;
  logic    idle;
  logic    skp;
  logic    pkt_en;
  tx_sel_e tx_sel;
  ts_num_t tx_num;
  logic    dis_scr;
  logic    descramble;
  logic    sent;

  assign descramble         = ~dis_scr;
  assign pipe.tx_compliance = '0;  // no Polling.Compliance

  mac_rx u_rx (
      .clk        (pipe.pclk),
      .rst_n      (rst_n),
      .pipe_rx    (pipe.rx),
      .rx_status  (pipe.rx_status),
      .descramble (descramble),
      .pkt_en     (pkt_en),
      .rx         (mac.rx),
      .rx_err     (mac.rx_err),
      .os         (os),
      .idle       (idle),
      .skp        (skp)
  );

  ltssm #(
      .DETECT_TIMEOUT_US (DETECT_TIMEOUT_US)
  ) u_ltssm (
      .clk          (pipe.pclk),
      .rst_n        (rst_n),
      .phy_status   (pipe.phy_status),
      .rx_status    (pipe.rx_status),
      .rx_elec_idle (pipe.rx_elec_idle),
      .rx_valid     (pipe.rx_valid),
      .power_down   (pipe.power_down),
      .tx_detect_rx (pipe.tx_detect_rx),
      .tx_elec_idle (pipe.tx_elec_idle),
      .rx_polarity  (pipe.rx_polarity),
      .os           (os),
      .idle         (idle),
      .skp          (skp),
      .pkt_en       (pkt_en),
      .tx_sel       (tx_sel),
      .tx_num       (tx_num),
      .dis_scr      (dis_scr),
      .sent         (sent),
      .retrain      (mac.retrain),
      .state        (mac.ltssm_state),
      .link_up      (mac.link_up)
  );

  mac_tx u_tx (
      .clk     (pipe.pclk),
      .rst_n   (rst_n),
      .sel     (tx_sel),
      .num     (tx_num),
      .dis_scr (dis_scr),
      .tx      (mac.tx),
      .tx_free (mac.tx_free),
      .pipe_tx (pipe.tx),
      .sent    (sent),
      .skp_due (mac.skp_due)
  );

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
