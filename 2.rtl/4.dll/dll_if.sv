// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
//                   Copyright (C) 2026 Chili.CHIPS
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1. Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
//
// 3. Neither the name of the copyright holder nor the names of its
// contributors may be used to endorse or promote products derived
// from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
// IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
// TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
// PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//
//              https://opensource.org/license/bsd-3-clause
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
  tlp_beat_t       rx_tlp;

  fc_dllp_t        rx_dllp;  // DLL -> TL: a flow-control DLLP received

  dl_state_e       dl_state;  // DLL -> TL

  dl_err_t         dl_err;  // DLL -> TL: an error detected, a one-PCLK pulse
  dl_ev_t          dl_ev;  // DLL -> link_counters: Naks and duplicates, a pulse each

  logic            mps_256;  // TL -> DLL: the host set Max_Payload_Size 256 (REPLAY_TIMER), not 128

  modport dll(
      input tx_tlp,
      input credits, credits_new,
      input mps_256,
      output tx_tlp_ready, rx_tlp,
      output rx_dllp,
      output dl_state,
      output dl_err, dl_ev
  );
  modport tl(
      output tx_tlp,
      output credits, credits_new,
      output mps_256,
      input tx_tlp_ready, rx_tlp,
      input rx_dllp,
      input dl_state,
      input dl_err, dl_ev
  );
endinterface

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
