// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dll_if: between the Data Link Layer (dll_top) and the
//   Transaction Layer, on PCLK. Two kinds of traffic cross it:
//
//   - TLPs, in DATA_BYTES-wide beats with first/last flags, and a flag for a
//     last beat that holds only one DW (tx_tlp.half). The DLL adds the
//     sequence number and LCRC on the way out and keeps each TLP in its
//     retry buffer until the link partner acknowledges it (tx_tlp_ready low
//     while the buffer is full, and while a TLP comes in); on the way in it checks and strips them.
//   - Flow-control credits. The TL counts those it gives the host, and the DLL
//     sends them, in InitFC and UpdateFC. Those the host gives us come as the
//     fields of the DLLPs received: a TLP may only be sent when there are some.
//
//   dl_state is the DLL's state for VC0: DL_Inactive, DL_Init (FC1, FC2),
//   DL_Active. TLPs flow only in DL_Active. dl_err: the errors the DLL
//   detects, for the TL's Device Status and error Messages.
//==========================================================================

interface dll_if
  import pipe_pkg::*;
  import dll_pkg::*;
();

  // TL -> DLL: TLPs
  tlp_beat_t       tx_tlp;
  logic            tx_tlp_ready;  // DLL -> TL: the retry buffer has room

  // TL -> DLL: the credits given to the host so far, [0] P and [1] NP, and a
  // pulse as they grow: an UpdateFC is due
  fc_cred_t  [1:0] credits;
  logic      [1:0] credits_new;

  // DLL -> TL: TLPs
  tlp_rx_t         rx_tlp;

  fc_dllp_t        rx_dllp;  // DLL -> TL: a flow-control DLLP received

  dl_state_e       dl_state;  // DLL -> TL

  dl_err_t         dl_err;  // DLL -> TL: an error detected, a one-PCLK pulse
  dl_ev_t          dl_ev;  // DLL -> link_counters: Naks and duplicates, a pulse each

  logic            mps_256;  // TL -> DLL: the host set Max_Payload_Size 256 (REPLAY_TIMER), not 128
  logic            ext_synch;  // TL -> DLL -> MAC: Link Control's Extended Synch, for the LTSSM

  // Error injection (top_pkg PLUS_ERR_INJ; else unused): TL -> DLL the host's
  // control word, DLL -> TL a pulse for each TLP corrupted
  err_inj_t        err_inj;
  logic            inj_made;

  modport dll(
      input tx_tlp,
      input credits, credits_new,
      input mps_256, ext_synch,
      input err_inj,
      output tx_tlp_ready, rx_tlp,
      output rx_dllp,
      output dl_state,
      output dl_err, dl_ev,
      output inj_made
  );
  modport tl(
      output tx_tlp,
      output credits, credits_new,
      output mps_256, ext_synch,
      output err_inj,
      input tx_tlp_ready, rx_tlp,
      input rx_dllp,
      input dl_state,
      input dl_err, dl_ev,
      input inj_made
  );
endinterface : dll_if

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
