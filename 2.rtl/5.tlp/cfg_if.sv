// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   cfg_if: status sideband from the TL to the SOC and the user. It carries
//   our ID, what the host has enabled, and the MSI request.
//==========================================================================

interface cfg_if
  import dll_pkg::*;  // fc_hdr_t
  import tl_pkg::*;
();

  // Our ID, captured from every Type 0 CfgWr to function 0 (UG477
  // cfg_bus_number, cfg_device_number, cfg_function_number): the Completer ID
  // of our Completions.
  pcie_id_t id;

  // MSI (UG477 cfg_interrupt_*). The SOC holds int_req until int_rdy, a
  // pulse when the TL starts the MSI MWr, after every TLP the SOC sent
  // before. Without MSI Enable and Bus Master Enable, int_rdy comes at once.
  // Without Bus Master Enable alone the MSI waits, pending, until it is set
  // again; without MSI Enable no MSI goes. After its source's data was
  // dropped (wr_drop), int_rdy comes at once and no MSI goes (cpl_gen).
  logic     msi_en;  // cfg_interrupt_msienable
  logic     bme;  // Bus Master Enable (UG477 cfg_command[2])
  logic     int_req;  // cfg_interrupt
  logic     int_rdy;  // cfg_interrupt_rdy

  // Command and Device Control, as in UG477, for a requester (the DMA): Bus
  // Master Enable, Max_Payload_Size, Max_Read_Request_Size
  command_t command;  // cfg_command
  dev_ctl_t dcommand;  // cfg_dcommand: max_payload [7:5], max_read_req [14:12]
  logic     cto_dis;  // Completion Timeout Disable (UG477 cfg_dcommand2[4])

  // Ours, not UG477's: a non-posted request from TRN (the DMA's MRd) went to
  // the link, a one-PCLK pulse with its Tag. Its Completion Timeout starts
  // here (2.8), not while the TL holds it. rd_drop with it: the TL dropped
  // it without Bus Master Enable, so it never reached the link.
  logic     rd_sent;
  logic     rd_drop;
  tlp_tag_t rd_tag;

  // Ours: the TL dropped a user's MemWr without Bus Master Enable, a
  // one-PCLK pulse, by source. It never reached the link (dma_csr counts
  // it). That source's next MSI goes too (cpl_gen).
  tx_src_t  wr_drop;

  // Non-posted header credits the user may still use: UG477 fc_nph with
  // fc_sel 100b (Transmit Credits Available Space). Above 0: a request written
  // now never waits for a credit in the TL. 80h-FFh negative, 7Fh infinite.
  fc_hdr_t  fc_nph;

  // Ours, not UG477's: a non-posted request from TRN went into the TX buffer,
  // a one-PCLK pulse a clock after its first beat. fc_nph counts it 2 clocks
  // later. The TL decodes it from its own flops, so the user need not.
  logic     nph_in;

  modport core(
      output id, msi_en, bme, int_rdy, command, dcommand, cto_dis, rd_sent, rd_drop, rd_tag, fc_nph,
      nph_in, wr_drop,
      input int_req
  );
  modport soc(
      input id, msi_en, bme, int_rdy, command, dcommand, cto_dis, rd_sent, rd_drop, rd_tag, fc_nph,
      nph_in, wr_drop,
      output int_req
  );

  // inputs only: a block beside the TL (dma_top). Its MSI request joins
  // int_req in pcie_core
  modport mon(
      input id, msi_en, bme, int_rdy, command, dcommand, cto_dis, rd_sent, rd_drop, rd_tag, fc_nph,
      nph_in, wr_drop
  );
endinterface : cfg_if
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
