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
//   dma_top: LitePCIe's DMA, one channel, as PLUS_DMA puts it into pcie_core,
//   on TRN between the TL and pio_bar2:
//
//     TL --rx_tl--> dma_rx_split --rx_dn--> pio_bar2 --> trn_bridge
//                    |  `--> dma_csr (BAR0 0x8000-0xFFFF): registers, MSI
//                    `-----> dma_tags (Completions) --> Reader
//     TL <--tx_tl-- dma_tx <--tx_dn-- pio_bar2 <-- trn_bridge
//                    ^-- MRd (dma_tags), MemWr (Writer), CplD (dma_csr)
//
//   - Reader: descriptor table -> MRds through dma_tags -> stream.
//   - Writer: stream -> MemWr, split at Max_Payload_Size.
//   - Loopback (pcie_dma0 loopback = 1, as litepcie_util dma_test sets it):
//     the Reader's stream into the Writer. With 0 the Reader's data is
//     dropped and the Writer gets none: no user streams here yet.
//   - MPS and MRRS from Device Control, clamped to what the buffers hold:
//     MPS PCIE_MPS_BYTES (the Writer), MRRS 512 bytes (a dma_tags buffer).
//   - MSI: LitePCIe's single vector (dma_csr), beside the firmware's MSI on
//     cfg_if.int_req. While it waits (MSI and Bus Master Enable on), dma_tx
//     starts no new MRd or MemWr: the TL sends an MSI only once its user TX
//     queue is empty, which a running DMA never leaves it.
//==========================================================================

module dma_top
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
#(
    parameter  int TAGS    = 4,                  // reads outstanding
    parameter  int MAX_DW  = 128,                // largest MRd: MRRS 512 bytes
    parameter  int MPS_MAX = PCIE_MPS_BYTES,     // largest MemWr, bytes
    parameter  int TO_W    = 18,                 // Completion Timeout: 17 to 25 ms (dma_tags)
    localparam int CW      = $clog2(MAX_DW) + 1
) (
    input  logic       clk,
    input  logic       rst_n,

    input  pcie_id_t   id,            // cfg.id: Requester and Completer ID
    input  logic       link_up,
    input  logic       msi_en,        // cfg.msi_en
    input  logic       bme,           // cfg.bme
    input  pcie_size_e max_payload,   // cfg.dcommand: Max_Payload_Size
    input  pcie_size_e max_read_req,  // and Max_Read_Request_Size
    output logic       msi_req,       // to cfg.int_req, held until msi_rdy
    input  logic       msi_rdy,       // cfg.int_rdy
    input  logic       cto_dis,       // Completion Timeout Disable (Device Control 2)
    output cpl_err_t   cpl_err,       // failed reads, to the Status registers
    output logic       rd_pend,       // reads outstanding: Transactions Pending

    trn_rx_if.dst      rx_tl,         // from the TL
    trn_rx_if.src      rx_dn,         // requests on: pio_bar2 / trn_bridge
    trn_tx_if.src      tx_tl,         // to the TL
    trn_tx_if.dst      tx_dn          // from pio_bar2 / trn_bridge
);

  localparam int LW = $clog2(256 + 1);  // a table level

  // ---- MPS and MRRS, in bytes ----------------------------------------------

  logic [12:0] mps_bytes;
  logic [12:0] mrrs_bytes;

  always_comb begin
    unique case (max_payload)
      SZ_128B: mps_bytes = 13'd128;
      default: mps_bytes = 13'(MPS_MAX);
    endcase
    unique case (max_read_req)
      SZ_128B: mrrs_bytes = 13'd128;
      SZ_256B: mrrs_bytes = 13'd256;
      default: mrrs_bytes = 13'(MAX_DW * 4);
    endcase
  end

  // ---- RX: Completions, register requests, the rest -------------------------

  trn_rx_if rx_cpl ();
  trn_rx_if rx_csr ();
  trn_tx_if tx_csr ();

  dma_rx_split u_rx_split (
      .clk    (clk),
      .rst_n  (rst_n),
      .rx     (rx_tl),
      .rx_req (rx_dn),
      .rx_cpl (rx_cpl),
      .rx_csr (rx_csr)
  );

  // ---- Registers and MSI ---------------------------------------------------

  logic [31:0] r_value_hi, r_value_lo, w_value_hi, w_value_lo;
  logic r_we_stb, r_loop_prog_n, r_reset_stb, r_enable;
  logic w_we_stb, w_loop_prog_n, w_reset_stb, w_enable;
  logic [31:0] r_loop_status, w_loop_status;
  logic [LW-1:0] r_level, w_level;
  logic r_idle, w_idle, r_irq, w_irq, loopback;
  logic unexpected;  // an Unexpected Completion

  dma_csr u_csr (
      .clk           (clk),
      .rst_n         (rst_n),
      .completer_id  (id),
      .link_up       (link_up),
      .msi_enabled   (msi_en),
      .bme           (bme),
      .mrrs_bytes    (mrrs_bytes),
      .mps_bytes     (mps_bytes),
      .rx            (rx_csr),
      .tx            (tx_csr),
      .w_value_hi    (w_value_hi),
      .w_value_lo    (w_value_lo),
      .w_we_stb      (w_we_stb),
      .w_loop_prog_n (w_loop_prog_n),
      .w_reset_stb   (w_reset_stb),
      .w_enable      (w_enable),
      .w_loop_status (w_loop_status),
      .w_level       (w_level),
      .w_idle        (w_idle),
      .r_value_hi    (r_value_hi),
      .r_value_lo    (r_value_lo),
      .r_we_stb      (r_we_stb),
      .r_loop_prog_n (r_loop_prog_n),
      .r_reset_stb   (r_reset_stb),
      .r_enable      (r_enable),
      .r_loop_status (r_loop_status),
      .r_level       (r_level),
      .r_idle        (r_idle),
      .loopback      (loopback),
      .cpl_err       (cpl_err),
      .unexpected    (unexpected),
      .irqs          ({w_irq, r_irq}),
      .msi_req       (msi_req),
      .msi_rdy       (msi_rdy)
  );

  // ---- Descriptor tables -----------------------------------------------------

  logic r_dvld, r_drdy, r_dirq, r_dlast, r_dfirst, r_ret, r_ret_first;
  logic w_dvld, w_drdy, w_dirq, w_dlast, w_dfirst, w_ret, w_ret_first;
  logic [31:0] r_daddr, w_daddr;
  logic [23:0] r_dlen, w_dlen;

  dma_table u_rtab (
      .clk           (clk),
      .rst_n         (rst_n),
      .value_hi      (r_value_hi),
      .value_lo      (r_value_lo),
      .we_stb        (r_we_stb),
      .loop_prog_n   (r_loop_prog_n),
      .reset_stb     (r_reset_stb),
      .loop_status   (r_loop_status),
      .level         (r_level),
      .desc_vld      (r_dvld),
      .desc_rdy      (r_drdy),
      .desc_addr     (r_daddr),
      .desc_len      (r_dlen),
      .desc_irq_dis  (r_dirq),
      .desc_last_dis (r_dlast),
      .desc_first    (r_dfirst),
      .retire        (r_ret),
      .retire_first  (r_ret_first)
  );

  dma_table u_wtab (
      .clk           (clk),
      .rst_n         (rst_n),
      .value_hi      (w_value_hi),
      .value_lo      (w_value_lo),
      .we_stb        (w_we_stb),
      .loop_prog_n   (w_loop_prog_n),
      .reset_stb     (w_reset_stb),
      .loop_status   (w_loop_status),
      .level         (w_level),
      .desc_vld      (w_dvld),
      .desc_rdy      (w_drdy),
      .desc_addr     (w_daddr),
      .desc_len      (w_dlen),
      .desc_irq_dis  (w_dirq),
      .desc_last_dis (w_dlast),
      .desc_first    (w_dfirst),
      .retire        (w_ret),
      .retire_first  (w_ret_first)
  );

  // ---- Reader ------------------------------------------------------------------

  logic q_vld, q_rdy, t_vld, t_rdy, t_last, t_err;
  logic [  31:0] q_addr;
  logic [CW-1:0] q_dw;
  logic [  63:0] t_dat;
  logic s_vld, s_rdy;
  logic [63:0] s_dat;
  logic mrd_vld, mrd_rdy;
  logic [  31:0] mrd_addr;
  logic [CW-1:0] mrd_dw;
  logic [   7:0] mrd_tag;

  dma_reader #(
      .TAGS   (TAGS),
      .MAX_DW (MAX_DW)
  ) u_reader (
      .clk           (clk),
      .rst_n         (rst_n),
      .enable        (r_enable),
      .clr           (r_reset_stb),
      .max_bytes     (mrrs_bytes),
      .idle          (r_idle),
      .desc_vld      (r_dvld),
      .desc_rdy      (r_drdy),
      .desc_addr     (r_daddr),
      .desc_len      (r_dlen),
      .desc_irq_dis  (r_dirq),
      .desc_last_dis (r_dlast),
      .desc_first    (r_dfirst),
      .retire        (r_ret),
      .retire_first  (r_ret_first),
      .irq           (r_irq),
      .req_vld       (q_vld),
      .req_rdy       (q_rdy),
      .req_addr      (q_addr),
      .req_dw        (q_dw),
      .t_vld         (t_vld),
      .t_rdy         (t_rdy),
      .t_dat         (t_dat),
      .t_last        (t_last),
      .t_err         (t_err),
      .src_vld       (s_vld),
      .src_rdy       (s_rdy),
      .src_dat       (s_dat),
      .src_first     (  /*LINT:OK*/),
      .src_last      (  /*LINT:OK*/)
  );

  logic  to_en;  // the Completion Timeout runs
  assign to_en = bme & ~cto_dis;

  dma_tags #(
      .TAGS   (TAGS),
      .MAX_DW (MAX_DW),
      .TO_W   (TO_W)
  ) u_tags (
      .clk        (clk),
      .rst_n      (rst_n),
      .id         (id),
      .to_en      (to_en),
      .req_vld    (q_vld),
      .req_rdy    (q_rdy),
      .req_addr   (q_addr),
      .req_dw     (q_dw),
      .mrd_vld    (mrd_vld),
      .mrd_rdy    (mrd_rdy),
      .mrd_addr   (mrd_addr),
      .mrd_dw     (mrd_dw),
      .mrd_tag    (mrd_tag),
      .cpl        (rx_cpl),
      .out_vld    (t_vld),
      .out_rdy    (t_rdy),
      .out_dat    (t_dat),
      .out_last   (t_last),
      .out_err    (t_err),
      .pend       (rd_pend),
      .cpl_err    (cpl_err),
      .unexpected (unexpected)
  );

  // ---- Loopback, Writer ------------------------------------------------------

  logic k_vld, k_rdy;
  logic wr_vld, wr_rdy, wd_vld, wd_rdy;
  logic [  31:0] wr_addr;
  logic [CW-1:0] wr_dw;
  logic [  63:0] wd_dat;

  assign k_vld = s_vld & loopback;
  assign s_rdy = loopback ? k_rdy : 1'b1;  // no loopback: the Reader's data dropped

  dma_writer #(
      .MAX_DW (MAX_DW)
  ) u_writer (
      .clk           (clk),
      .rst_n         (rst_n),
      .enable        (w_enable),
      .clr           (w_reset_stb),
      .max_bytes     (mps_bytes),
      .idle          (w_idle),
      .desc_vld      (w_dvld),
      .desc_rdy      (w_drdy),
      .desc_addr     (w_daddr),
      .desc_len      (w_dlen),
      .desc_irq_dis  (w_dirq),
      .desc_last_dis (w_dlast),
      .desc_first    (w_dfirst),
      .retire        (w_ret),
      .retire_first  (w_ret_first),
      .irq           (w_irq),
      .snk_vld       (k_vld),
      .snk_rdy       (k_rdy),
      .snk_dat       (s_dat),
      .wr_vld        (wr_vld),
      .wr_rdy        (wr_rdy),
      .wr_addr       (wr_addr),
      .wr_dw         (wr_dw),
      .wd_vld        (wd_vld),
      .wd_rdy        (wd_rdy),
      .wd_dat        (wd_dat)
  );

  // ---- TX ----------------------------------------------------------------------

  logic  pause;  // the DMA's MSI waits, and may go
  assign pause = msi_req & msi_en & bme;

  dma_tx #(
      .MAX_DW (MAX_DW)
  ) u_tx (
      .clk          (clk),
      .rst_n        (rst_n),
      .requester_id (id),
      .pause        (pause),
      .mrd_vld      (mrd_vld),
      .mrd_rdy      (mrd_rdy),
      .mrd_addr     (mrd_addr),
      .mrd_dw       (mrd_dw),
      .mrd_tag      (mrd_tag),
      .wr_vld       (wr_vld),
      .wr_rdy       (wr_rdy),
      .wr_addr      (wr_addr),
      .wr_dw        (wr_dw),
      .wd_vld       (wd_vld),
      .wd_rdy       (wd_rdy),
      .wd_dat       (wd_dat),
      .tx_csr       (tx_csr),
      .tx_tl        (tx_tl),
      .tx_dn        (tx_dn)
  );

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
