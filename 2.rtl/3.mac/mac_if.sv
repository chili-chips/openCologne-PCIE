// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   mac_if: between the MAC (mac_top) and the Data Link Layer (dll_top), on
//   PCLK.
//
//   Data: framed symbols down, descrambled symbols up, each with a K flag per
//   symbol (STP, SDP and END are K symbols).
//
//   Link state: the MAC reports it; the DLL starts from it (dll_top), and the
//   link counters count it.
//==========================================================================

interface mac_if
  import pipe_pkg::*;
  import mac_pkg::*;
();

  pipe_sym_t    tx;  // DLL -> MAC
  logic         tx_free;  // ... holds no packet: a SKP Ordered Set may go in its place
  pipe_sym_t    rx;  // MAC -> DLL
  // MAC -> DLL, with rx: a Receiver Error in the word, an 8b/10b decode or
  // disparity error (PCIe 2.1 4.2.1.3). The DLL drops the packet and Naks a TLP
  // (3.5.3.1)
  logic         rx_err;

  // MAC -> DLL and link counters: the link state
  logic         link_up;  // LinkUp, from L0 on (ltssm tells when it ends)
  ltssm_state_e ltssm_state;

  // DLL -> MAC: go from L0 to Recovery (REPLAY_NUM rolled over). Held until
  // the LTSSM leaves L0
  logic         retrain;

  // DLL -> MAC: Link Control's Extended Synch, from the TL (ltssm)
  logic         ext_synch;

  // MAC -> DLL: an SKP Ordered Set waits for a word with no packet in it. The
  // DLL leaves one free after the TLP going out (4.2.7.1, #42)
  logic         skp_due;

  // DLL -> MAC, with tx: a symbol to send as an invalid code (pipe_pkg INJ_CODE10)
  pipe_flags_t  tx_bad;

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
