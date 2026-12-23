// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dll_if: between the Data Link Layer (dll_top) and the Transaction
//   Layer, on PCLK: credits, DLLPs, state and errors. The TLPs go beside it,
//   on two axis_if streams (dll_top, tl_top).
//
//   TLPs: 64-bit beats (dll_pkg). On the way out the DLL adds the sequence
//   number and LCRC, and keeps each TLP in its retry buffer until the link
//   partner Acks it. On the way in the DLL checks and strips both.
//
//   Credits: the TL counts those it gives the host, and the DLL sends them
//   in InitFC and UpdateFC. The host's credits arrive in the DLLPs received.
//
//   dl_state is the DLL's state for VC0: DL_Inactive, DL_Init (FC1, FC2),
//   DL_Active. TLPs flow only in DL_Active.
//==========================================================================

interface dll_if
  import pipe_pkg::*;
  import dll_pkg::*;
();

  // TL -> DLL: credits given to the host so far, [0] P and [1] NP.
  // credits_new pulses as they grow, when an UpdateFC is due.
  fc_cred_t  [1:0] credits;
  logic      [1:0] credits_new;

  fc_dllp_t        rx_dllp;  // DLL -> TL: a flow-control DLLP received

  dl_state_e       dl_state;  // DLL -> TL

  dl_err_t         dl_err;  // DLL -> TL: errors detected, for Device Status and error Messages
  dl_ev_t          dl_ev;  // DLL -> link_counters: Naks and duplicates

  logic            mps_256;  // TL -> DLL: the host set Max_Payload_Size 256 (REPLAY_TIMER), not 128
  logic            ext_synch;  // TL -> DLL -> MAC: Link Control's Extended Synch, for the LTSSM

  // Error injection (PLUS_ERR_INJ): the host's control word, TL -> DLL, and
  // a pulse DLL -> TL for each TLP corrupted
  err_inj_t        err_inj;
  logic            inj_made;

  modport dll(
      input credits, credits_new,
      input mps_256, ext_synch,
      input err_inj,
      output rx_dllp,
      output dl_state,
      output dl_err, dl_ev,
      output inj_made
  );
  modport tl(
      output credits, credits_new,
      output mps_256, ext_synch,
      output err_inj,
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
