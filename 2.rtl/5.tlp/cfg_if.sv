// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   cfg_if: the status sideband from the TL to the SOC and the user: our ID, what the
//   host has enabled, the MSI request.
//==========================================================================

interface cfg_if
  import tl_pkg::*;
();

  // Sideband from the PCIE core (TL) to the SOC CSRs: the core ID, captured
  // from every Type 0 Configuration Write (UG477 cfg_bus_number,
  // cfg_device_number, cfg_function_number), the Completer ID of each
  // Completion the EP sends
  pcie_id_t       id;

  // MSI (UG477 cfg_interrupt_*): the SOC raises int_req and holds it until
  // int_rdy, a one-PCLK pulse when the TL starts the MSI MWr. The TL sends
  // it only while msi_en (MSI Enable) and Bus Master Enable are set, after
  // every TLP the SOC sent before
  logic           msi_en;  // cfg_interrupt_msienable
  logic           bme;  // Bus Master Enable (UG477 cfg_command[2])
  logic           int_req;  // cfg_interrupt
  logic           int_rdy;  // cfg_interrupt_rdy

  // The Command and Device Control registers, as UG477 gives them, for a
  // requester (DMA): it needs Bus Master Enable, and splits its requests at
  // Max_Payload_Size (writes) and Max_Read_Request_Size (reads)
  command_t       command;  // cfg_command
  dev_ctl_t       dcommand;  // cfg_dcommand: max_payload [7:5], max_read_req [14:12]
  logic           cto_dis;  // Completion Timeout Disable (UG477 cfg_dcommand2[4])

  // A MemRd from TRN has gone to the link (a one-PCLK pulse), and its Tag:
  // a requester's Completion Timeout starts then (Base 2.8), not while the
  // TL holds the read (e.g. for Bus Master Enable). Ours, not UG477's
  logic           rd_sent;
  logic     [7:0] rd_tag;

  modport core(
      output id, msi_en, bme, int_rdy, command, dcommand, cto_dis, rd_sent, rd_tag,
      input int_req
  );
  modport soc(
      input id, msi_en, bme, int_rdy, command, dcommand, cto_dis, rd_sent, rd_tag,
      output int_req
  );
endinterface : cfg_if
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
