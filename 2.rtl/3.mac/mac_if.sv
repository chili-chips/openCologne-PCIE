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

  // MAC -> DLL: an SKP Ordered Set waits for a word with no packet in it; the
  // DLL leaves one free after the TLP going out (4.2.7.1, #42)
  logic skp_due;

  modport mac(input tx, tx_free, retrain, output rx, rx_err, link_up, ltssm_state, skp_due);
  modport dll(output tx, tx_free, retrain, input rx, rx_err, link_up, ltssm_state, skp_due);
endinterface

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
