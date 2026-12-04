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

interface cfg_if
  import tl_pkg::*;
();

  // Sideband from the PCIE core (TL) to the SOC CSRs: the core ID, captured
  // from every Type 0 Configuration Write (UG477 cfg_bus_number,
  // cfg_device_number, cfg_function_number), the Completer ID of each
  // Completion the EP sends
  pcie_id_t id;

  // MSI (UG477 cfg_interrupt_*): the SOC raises int_req and holds it until
  // int_rdy, a one-PCLK pulse when the TL starts the MSI MWr. The TL sends
  // it only while msi_en (MSI Enable) and Bus Master Enable are set, after
  // every TLP the SOC sent before
  logic     msi_en;  // cfg_interrupt_msienable
  logic     bme;  // Bus Master Enable (UG477 cfg_command[2])
  logic     int_req;  // cfg_interrupt
  logic     int_rdy;  // cfg_interrupt_rdy

  // The Command and Device Control registers, as UG477 gives them, for a
  // requester (DMA): it needs Bus Master Enable, and splits its requests at
  // Max_Payload_Size (writes) and Max_Read_Request_Size (reads)
  command_t command;  // cfg_command
  dev_ctl_t dcommand;  // cfg_dcommand: max_payload [7:5], max_read_req [14:12]
  logic     cto_dis;  // Completion Timeout Disable (UG477 cfg_dcommand2[4])

  modport core(output id, msi_en, bme, int_rdy, command, dcommand, cto_dis, input int_req);
  modport soc(input id, msi_en, bme, int_rdy, command, dcommand, cto_dis, output int_req);
endinterface
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
