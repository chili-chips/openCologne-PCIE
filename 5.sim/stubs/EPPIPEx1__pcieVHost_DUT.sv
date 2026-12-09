// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   EPPIPEx1__pcieVHost_DUT: the EP model, in place of the EP DUT, a pcieVHost in
//   EP mode at VProc node 1, with the PIPE ports the real EP has. An option
//   next to the EP RTL + firmware, kept on purpose: it proves the test bench
//   and the host on their own (make EP=model, the default for now).
//==========================================================================

module EPPIPEx1__pcieVHost_DUT
#(parameter int DataWidth = 64  // 8, 16, 32 or 64 only
)
(
   // Clocks and reset
   input                     rst_n,
   input                     pclk,

   // PCIE PIPE data, one symbol per element (openPCIE_BFM_pkg): electrical
   // idle is NOSIG (K flag, 0xFF) per symbol
   output openPCIE_BFM_pkg::vh_sym_t [DataWidth/8-1:0] tx,
   input  openPCIE_BFM_pkg::vh_sym_t [DataWidth/8-1:0] rx
);

  // the plain link: no PHY reports a Receiver Error to the model (err 0)
  openPCIE_BFM_pkg::vh_rx_sym_t [DataWidth/8-1:0] ep_rx;

  for (genvar s = 0; s < DataWidth / 8; s++) begin : g_sym
    assign ep_rx[s] = {1'b0, rx[s]};
  end

//--------------------------------------------------------------
// The EP model: a pcieVHost in EP mode at VProc node 1. Its other ports,
// left open here, are the link at the PIPE, Data Link and Transaction
// layers as the EP sees it: tb.g_ep_model.dut.bfm_pcie is the EP's decoder page of a
// dump (see vip/openPCIE_BFM/2.rtl/PIPEx1__pcieVHost.sv)
//--------------------------------------------------------------

  PIPEx1__pcieVHost #(
    .NodeNum                           (1),
    .EndPoint                          (1'b1),
    .DataWidth                         (DataWidth),
    .DllBytes                          (DataWidth/8)
  ) bfm_pcie
  (
    .pclk                              (pclk),
    .nreset                            (rst_n),
    .PerstN                            (),

    .Tx                                (tx),
    .Rx                                (ep_rx),

    .pipe_dn_pclk                      (),
    .pipe_dn_data                      (),
    .pipe_dn_datak                     (),
    .pipe_up_pclk                      (),
    .pipe_up_data                      (),
    .pipe_up_datak                     (),

    .dll_clk                           (pclk),
    .dll_rx_data                       (),
    .dll_rx_tlp_valid                  (),
    .dll_rx_tlp_first                  (),
    .dll_rx_tlp_last                   (),
    .dll_rx_hdr_credit                 (),
    .dll_rx_data_credit                (),
    .dll_rx_update_type                (),
    .dll_rx_packet_type                (),
    .dll_rx_dllp_valid                 (),
    .dllp_clk                          (),
    .dllp_dn_data                      (),
    .dllp_dn_valid                     (),
    .dllp_up_data                      (),
    .dllp_up_valid                     (),

    .tx_clk                            (),
    .tx_tlp_data                       (),
    .tx_tlp_sop                        (),
    .tx_tlp_eop                        (),
    .tx_tlp_valid                      (),
    .tx_peer_data                      (),
    .tx_peer_sop                       (),
    .tx_peer_eop                       (),
    .tx_peer_valid                     (),
    .rx_clk                            (),
    .rx_tlp_data                       (),
    .rx_tlp_sop                        (),
    .rx_tlp_eop                        (),
    .rx_tlp_valid                      (),
    .rx_peer_data                      (),
    .rx_peer_sop                       (),
    .rx_peer_eop                       (),
    .rx_peer_valid                     ()
   );

endmodule : EPPIPEx1__pcieVHost_DUT

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
