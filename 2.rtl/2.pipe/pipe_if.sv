// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   pipe_if: the PIPE interface between the MAC (in pcie_core) and the PHY
//   (phy_top), one lane, DATA_BYTES symbols per PCLK. PIPE ("PHY Interface
//   for PCI Express", Intel) splits the Physical Layer in two: the MAC above
//   does link training (LTSSM), scrambling and framing; the PHY below does
//   8b/10b, serialization and clock recovery. The PHY also makes the clock:
//   PCLK is a PHY output, and the MAC side runs on it.
//==========================================================================

interface pipe_if
  import pipe_pkg::*;
();

  // MAC -> PHY
  logic         reset_n;  // PIPE Reset#
  power_state_e power_down;
  logic         tx_detect_rx;  // receiver detection (in P1)
  logic         tx_elec_idle;
  logic         rx_polarity;  // invert the received bits
  pipe_sym_t    tx;  // TxData and TxDataK

  // PHY -> MAC
  logic         pclk;
  logic         rx_valid;
  logic         phy_status;
  rx_status_e   rx_status;
  logic         rx_elec_idle;
  pipe_sym_t    rx;  // RxData and RxDataK
  // Not PIPE, which has it in RxStatus: the RX elastic buffer over- or
  // underflowed, held until its reset. For the link counters
  logic         rx_buf_err;
  // Not PIPE either: with tx, a symbol to send as an invalid 8b/10b code (error
  // injection, top_pkg PLUS_ERR_INJ; else 0)
  pipe_flags_t  tx_bad;

  modport mac(
      output reset_n, power_down, tx_detect_rx, tx_elec_idle, rx_polarity,
      output tx, tx_bad,
      input pclk, rx_valid, phy_status, rx_status, rx_elec_idle, rx, rx_buf_err
  );
  modport phy(
      input reset_n, power_down, tx_detect_rx, tx_elec_idle, rx_polarity,
      input tx, tx_bad,
      output pclk, rx_valid, phy_status, rx_status, rx_elec_idle, rx, rx_buf_err
  );
endinterface : pipe_if

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
