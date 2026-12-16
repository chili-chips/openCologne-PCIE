// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   mac_if: between the MAC (mac_top) and the Data Link Layer
//   (dll_top), on PCLK. The DLL hands the MAC its framed symbols to send;
//   the MAC hands up the descrambled symbols it received. Both carry a K flag
//   per symbol (STP, SDP and END are K symbols). The MAC also reports its
//   link state; the parent decides from it when the DLL may start.
//==========================================================================

interface mac_if
  import pipe_pkg::*;
  import mac_pkg::*;
();

  pipe_sym_t tx;  // DLL -> MAC
  logic tx_free;  // ... holds no packet: a SKP Ordered Set may go in its place
  pipe_sym_t rx;  // MAC -> DLL
  // MAC -> DLL, with rx: a Receiver Error in the word (the PHY's RxStatus
  // 8b/10b decode or disparity error, PCIe 2.1 4.2.1.3); the DLL drops the
  // packet it is in and Naks a TLP (3.5.3.1)
  logic rx_err;

  // MAC -> parent: the link state
  logic link_up;  // high from L0 on, until Detect: through Recovery, and Configuration from it
  ltssm_state_e ltssm_state;

  // DLL -> MAC: go from L0 to Recovery (REPLAY_NUM rolled over), held until
  // the LTSSM leaves L0
  logic retrain;

  // DLL -> MAC: Link Control's Extended Synch, from the TL: 1024 TS1 in
  // Recovery.RcvrLock (4.2.6.4.1)
  logic ext_synch;

  // MAC -> DLL: an SKP Ordered Set waits for a word with no packet in it; the
  // DLL leaves one free after the TLP going out (4.2.7.1, #42)
  logic skp_due;

  // DLL -> MAC, with tx: a symbol to send as an invalid 8b/10b code (error
  // injection, top_pkg PLUS_ERR_INJ; else 0)
  pipe_flags_t tx_bad;

  modport mac(
      input tx, tx_free, tx_bad, retrain, ext_synch,
      output rx, rx_err, link_up, ltssm_state, skp_due
  );
  modport dll(
      output tx, tx_free, tx_bad, retrain, ext_synch,
      input rx, rx_err, link_up, ltssm_state, skp_due
  );
endinterface : mac_if

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
