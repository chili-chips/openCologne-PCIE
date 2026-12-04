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
//   dma_csr: LitePCIe's registers in BAR0 0x8000-0xFFFF, in hardware, so
//   LitePCIe's Linux driver and litepcie_util run unchanged against our
//   csr.h (the generated LiteX layout plus 0x8000). The host's MemWr and
//   MemRd to that window come here (dma_rx_split); a MemRd gets its CplD
//   back on tx (to dma_tx). 32-bit registers, as the driver reads and
//   writes them: Byte Enables are not honoured (LiteX), a request of more
//   than one DW reads or writes the registers that follow.
//
//     BAR0    bank         registers (offset in the bank)
//     0x8000  ctrl         reset 0x00 (no effect), scratch 0x04, bus_errors 0x08
//     0x9000  pcie_phy     link_status 0x00, msi_enable 0x04, msix_enable 0x08,
//                          bus_master_enable 0x0C, max_request_size 0x10,
//                          max_payload_size 0x14
//     0x9800  pcie_msi     enable 0x00, clear 0x04, vector 0x08
//     0xB800  identifier   one byte a word, a NUL-ended string
//     0xC000  pcie_dma0    writer_* 0x00-0x1C, reader_* 0x20-0x3C, loopback 0x40
//
//   bus_errors: the Reader's errors, three counters that stop at 255: [7:0]
//   Completion Timeouts, [15:8] failed Completions (Unsupported Request,
//   Completer Abort, poisoned), [23:16] Unexpected Completions. 0: all is
//   well. A write clears them.
//
//   MSI: LitePCIe's single-vector LitePCIeMSI. irqs[0] is the Reader's,
//   irqs[1] the Writer's (the driver's PCIE_DMA0_READER/WRITER_INTERRUPT).
//   vector latches them while enabled, until cleared; one MSI is asked
//   (msi_req, held until msi_rdy) while any enabled IRQ waits.
//==========================================================================

module dma_csr
  import tl_pkg::*;
  import trn_pkg::*;
(
    input  logic            clk,
    input  logic            rst_n,
    input  pcie_id_t        completer_id,

    // what pcie_phy shows
    input  logic            link_up,
    input  logic            msi_enabled,    // MSI Enable (config space)
    input  logic            bme,
    input  logic     [12:0] mrrs_bytes,
    input  logic     [12:0] mps_bytes,

    trn_rx_if.dst           rx,             // requests to BAR0 0x8000-0xFFFF
    trn_tx_if.src           tx,             // their CplDs

    // pcie_dma0: the Writer's table and engine, then the Reader's
    output logic     [31:0] w_value_hi,
    output logic     [31:0] w_value_lo,
    output logic            w_we_stb,
    output logic            w_loop_prog_n,
    output logic            w_reset_stb,
    output logic            w_enable,
    input  logic     [31:0] w_loop_status,
    input  logic     [ 8:0] w_level,
    input  logic            w_idle,
    output logic     [31:0] r_value_hi,
    output logic     [31:0] r_value_lo,
    output logic            r_we_stb,
    output logic            r_loop_prog_n,
    output logic            r_reset_stb,
    output logic            r_enable,
    input  logic     [31:0] r_loop_status,
    input  logic     [ 8:0] r_level,
    input  logic            r_idle,
    output logic            loopback,
    input  cpl_err_t        cpl_err,        // a pulse an error, into bus_errors
    input  logic            unexpected,

    // MSI
    input  logic     [1:0]  irqs,           // [0] Reader, [1] Writer: a pulse per descriptor done
    output logic            msi_req,
    input  logic            msi_rdy
);

  // the identifier: what the driver prints at probe, NUL-ended
  localparam int                ID_N = 42;                                            // its length
  localparam logic [8*ID_N-1:0] ID   = "openCologne-PCIE: LitePCIe DMA on GateMate";

  // ---- Registers ------------------------------------------------------------

  logic [31:0] scratch;
  logic [31:0] msi_enable;
  logic [31:0] msi_vector;
  logic [ 1:0] msi_pend;
  logic [31:0] clear_pulse;
  logic [ 7:0] n_timeout;  // bus_errors
  logic [ 7:0] n_failed;
  logic [ 7:0] n_unexp;

  // the identifier with its first byte in [7:0], NULs after it
  function automatic logic [511:0] id_bytes();
    logic [511:0] v;
    v = '0;
    for (int i = 0; i < ID_N; i++) begin
      v[8*i+:8] = ID[8*(ID_N-1-i)+:8];
    end
    return v;
  endfunction
  localparam logic [511:0] ID_BYTES = id_bytes();

  // a register by its offset in the window (BAR0 address [14:0])
  function automatic logic [31:0] rd_reg(input logic [14:0] off);
    logic [31:0] v;
    logic [ 8:0] r;
    v = 32'h0;
    r = off[10:2];
    unique case (off[14:11])
      4'd0: begin  // ctrl
        if (r == 9'd1) begin
          v = scratch;
        end
        if (r == 9'd2) begin
          v = {8'd0, n_unexp, n_failed, n_timeout};
        end
      end
      4'd2: begin  // pcie_phy
        unique case (r)
          9'd0:    v = {31'd0, link_up};  // rate 0 (2.5 GT/s), width 0 (x1), LTSSM not shown
          9'd1:    v = {31'd0, msi_enabled};
          9'd3:    v = {31'd0, bme};
          9'd4:    v = {19'd0, mrrs_bytes};
          9'd5:    v = {19'd0, mps_bytes};
          default: v = 32'h0;
        endcase
      end
      4'd3: begin  // pcie_msi
        if (r == 9'd0) begin
          v = msi_enable;
        end
        if (r == 9'd2) begin
          v = msi_vector;
        end
      end
      4'd7: begin  // identifier
        if (r[8:6] == 3'd0) begin
          v = {24'd0, ID_BYTES[{r[5:0], 3'b000}+:8]};
        end
      end
      4'd8: begin  // pcie_dma0
        unique case (r)
          9'd0:    v = {30'd0, w_idle, w_enable};
          9'd1:    v = w_value_hi;
          9'd2:    v = w_value_lo;
          9'd4:    v = {31'd0, w_loop_prog_n};
          9'd5:    v = w_loop_status;
          9'd6:    v = {23'd0, w_level};
          9'd8:    v = {30'd0, r_idle, r_enable};
          9'd9:    v = r_value_hi;
          9'd10:   v = r_value_lo;
          9'd12:   v = {31'd0, r_loop_prog_n};
          9'd13:   v = r_loop_status;
          9'd14:   v = {23'd0, r_level};
          9'd16:   v = {31'd0, loopback};
          default: v = 32'h0;
        endcase
      end
      default: v = 32'h0;
    endcase
    return v;
  endfunction

  // ---- Requests in, CplDs out -----------------------------------------------

  typedef enum logic [2:0] {
    Q_H01  = 3'd0,  // DW0, DW1
    Q_H2   = 3'd1,  // DW2 and the first payload DW
    Q_WR   = 3'd2,  // more MemWr DWs: two a beat, written one a clock
    Q_DROP = 3'd3,  // the rest of a TLP not taken
    Q_C0   = 3'd4,  // the CplD: beat 0, DW0 and DW1
    Q_C1   = 3'd5,  // beat 1, DW2 and the first register
    Q_CLO  = 3'd6,  // a beat's first register
    Q_CHI  = 3'd7   // its second one, and the beat
  } q_state_e;

  q_state_e        st;
  trn_dat_t        beat;  // first DW in [31:0]
  dw0_t            q_dw0;
  dw1_req_t        q_dw1;
  logic     [14:0] q_off;  // the next register
  logic     [10:0] q_left;  // DWs still to write, or to put into the CplD
  logic            q_hi;  // Q_WR: the beat's second DW is next
  logic     [ 6:0] q_la;  // the CplD's Lower Address
  logic            wr_en;
  logic     [14:0] wr_off;
  logic     [31:0] wr_val;
  logic            take;

  assign beat = trn_dw_swap(rx.dat);

  // the CplD: its header, then the registers from q_off on, read one a clock
  // into rd_q. Its beats go out from flip-flops (timing: the register mux, the
  // TL's Tx side and their routing do not share a clock)
  dw0_t            c_dw0;
  dw1_cpl_t        c_dw1;
  dw2_cpl_t        c_dw2;
  logic     [ 1:0] c_lo;
  logic     [31:0] rd_q;  // the register at q_off a clock ago, as on the wire
  logic     [31:0] lo_q;  // a beat's first register
  logic     [63:0] o_dat;  // first DW in [31:0]
  logic            o_sof;
  logic            o_eof;
  logic            o_vld;
  logic            o_go;  // the output register is free, or is read now

  always_comb begin
    // the first enabled byte; Byte Count: whole DWs after the first (as the driver reads)
    c_lo               = q_dw1.first_be[0] ? 2'd0 : q_dw1.first_be[1] ? 2'd1 :
                         q_dw1.first_be[2] ? 2'd2 : q_dw1.first_be[3] ? 2'd3 : 2'd0;
    c_dw0 = '0;
    c_dw0.fmt = TLP_FMT_3DW_DATA;
    c_dw0.tlp_type = TLP_TYPE_CPL;
    c_dw0.tc = q_dw0.tc;
    c_dw0.attr = q_dw0.attr;
    c_dw0.length = tlp_len_t'(q_left);
    c_dw1 = '0;
    c_dw1.completer_id = completer_id;
    c_dw1.cpl_status = CPL_SC;
    c_dw1.byte_count = 12'({q_left, 2'b00}) - 12'(c_lo);
    c_dw2 = '0;
    c_dw2.requester_id = q_dw1.requester_id;
    c_dw2.tag = q_dw1.tag;
    c_dw2.lower_addr = q_la;
  end

  assign tx.dat = trn_dw_swap(o_dat);
  assign tx.sof = o_vld & o_sof;
  assign tx.eof = o_vld & o_eof;
  assign tx.vld = o_vld;
  assign o_go   = ~o_vld | tx.rdy;

  // no new request before the CplD's last beat is out
  assign rx.rdy = ((st == Q_H01) & ~o_vld) | (st == Q_H2) | (st == Q_DROP) | ((st == Q_WR) & q_hi);
  assign take   = rx.vld & rx.rdy;

  // the register writes: one a clock
  always_comb begin
    wr_en  = 1'b0;
    wr_off = q_off;
    wr_val = dw_byte_swap(beat[63:32]);
    if (rx.vld) begin
      unique case (st)
        Q_H2: begin
          wr_en  = tlp_has_data(q_dw0);
          wr_off = beat[14:0];  // DW2: the address
          wr_val = dw_byte_swap(beat[63:32]);
        end
        Q_WR: begin
          wr_en  = (q_left != '0);
          wr_val = dw_byte_swap(q_hi ? beat[63:32] : beat[31:0]);
        end
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st     <= Q_H01;
      q_dw0  <= '0;
      q_dw1  <= '0;
      q_off  <= '0;
      q_left <= '0;
      q_hi   <= 1'b0;
      q_la   <= '0;
      rd_q   <= '0;
      lo_q   <= '0;
      o_dat  <= '0;
      o_sof  <= 1'b0;
      o_eof  <= 1'b0;
      o_vld  <= 1'b0;
    end
    else begin
      rd_q <= dw_byte_swap(rd_reg(q_off));
      if (tx.rdy) begin
        o_vld <= 1'b0;
      end
      unique case (st)
        Q_H01: begin
          if (take) begin
            q_dw0 <= dw0_t'(beat[31:0]);
            q_dw1 <= dw1_req_t'(beat[63:32]);
            st    <= rx.eof ? Q_H01 : Q_H2;
          end
        end
        Q_H2: begin
          if (take) begin
            q_off <= beat[14:0] + (tlp_has_data(q_dw0) ? 15'd4 : 15'd0);
            q_la  <= {beat[6:2], c_lo};
            if (q_dw0.fmt[0]) begin  // a 4-DW header: not for a 32-bit BAR
              st <= rx.eof ? Q_H01 : Q_DROP;
            end
            else if (tlp_has_data(q_dw0)) begin  // MemWr: its first DW is written now
              q_left <= tlp_length_dw(q_dw0) - 11'd1;
              q_hi   <= 1'b0;
              st     <= rx.eof ? Q_H01 : Q_WR;
            end
            else begin  // MemRd: the CplD
              q_left <= tlp_length_dw(q_dw0);
              st     <= Q_C0;
            end
          end
        end
        Q_WR: begin
          if (rx.vld) begin
            if (q_left != '0) begin
              q_off  <= q_off + 15'd4;
              q_left <= q_left - 11'd1;
            end
            q_hi <= ~q_hi;
            if (q_hi && rx.eof) begin
              st <= Q_H01;
            end
          end
        end
        Q_C0: begin  // the output register is free: rx.rdy waited for it
          o_dat <= {c_dw1, c_dw0};
          o_sof <= 1'b1;
          o_eof <= 1'b0;
          o_vld <= 1'b1;
          st    <= Q_C1;
        end
        Q_C1: begin  // rd_q: the first register, q_off stands until it is taken
          if (o_go) begin
            o_dat  <= {rd_q, c_dw2};
            o_sof  <= 1'b0;
            o_eof  <= (q_left == 11'd1);
            o_vld  <= 1'b1;
            q_left <= q_left - 11'd1;
            q_off  <= q_off + 15'd4;
            st     <= (q_left == 11'd1) ? Q_H01 : Q_CLO;
            q_hi   <= 1'b0;  // the next register is not in rd_q yet
          end
        end
        Q_CLO: begin
          q_hi <= 1'b1;
          if (q_hi) begin
            lo_q  <= rd_q;
            q_off <= q_off + 15'd4;
            q_hi  <= 1'b0;
            st    <= Q_CHI;
          end
        end
        Q_CHI: begin
          q_hi <= 1'b1;
          if (q_hi && o_go) begin
            o_dat  <= {(q_left == 11'd1) ? 32'h0 : rd_q, lo_q};
            o_eof  <= (q_left <= 11'd2);
            o_vld  <= 1'b1;
            q_left <= q_left - 11'd2;
            q_off  <= q_off + 15'd4;
            q_hi   <= 1'b0;
            st     <= (q_left <= 11'd2) ? Q_H01 : Q_CLO;
          end
        end
        Q_DROP: begin
          if (take && rx.eof) begin
            st <= Q_H01;
          end
        end
        default: st <= Q_H01;
      endcase
    end
  end

  // ---- Register writes -------------------------------------------------------

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      scratch       <= 32'h1234_5678;
      msi_enable    <= '0;
      clear_pulse   <= '0;
      w_value_hi    <= '0;
      w_value_lo    <= '0;
      w_we_stb      <= 1'b0;
      w_loop_prog_n <= 1'b0;
      w_reset_stb   <= 1'b0;
      w_enable      <= 1'b0;
      r_value_hi    <= '0;
      r_value_lo    <= '0;
      r_we_stb      <= 1'b0;
      r_loop_prog_n <= 1'b0;
      r_reset_stb   <= 1'b0;
      r_enable      <= 1'b0;
      loopback      <= 1'b0;
    end
    else begin
      clear_pulse <= '0;
      w_we_stb    <= 1'b0;
      w_reset_stb <= 1'b0;
      r_we_stb    <= 1'b0;
      r_reset_stb <= 1'b0;
      if (wr_en) begin
        unique case (wr_off[14:11])
          4'd0: begin
            if (wr_off[10:2] == 9'd1) begin
              scratch <= wr_val;
            end
          end
          4'd3: begin
            if (wr_off[10:2] == 9'd0) begin
              msi_enable <= wr_val;
            end
            if (wr_off[10:2] == 9'd1) begin
              clear_pulse <= wr_val;
            end
          end
          4'd8: begin
            unique case (wr_off[10:2])
              9'd0:    w_enable <= wr_val[0];
              9'd1:    w_value_hi <= wr_val;
              9'd2:    w_value_lo <= wr_val;
              9'd3:    w_we_stb <= 1'b1;
              9'd4:    w_loop_prog_n <= wr_val[0];
              9'd7:    w_reset_stb <= wr_val[0];
              9'd8:    r_enable <= wr_val[0];
              9'd9:    r_value_hi <= wr_val;
              9'd10:   r_value_lo <= wr_val;
              9'd11:   r_we_stb <= 1'b1;
              9'd12:   r_loop_prog_n <= wr_val[0];
              9'd15:   r_reset_stb <= wr_val[0];
              9'd16:   loopback <= wr_val[0];
              default: ;
            endcase
          end
          default: ;
        endcase
      end
    end
  end

  // ---- bus_errors --------------------------------------------------------------

  logic  err_clr;
  assign err_clr = wr_en & (wr_off[14:11] == 4'd0) & (wr_off[10:2] == 9'd2);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      n_timeout <= '0;
      n_failed  <= '0;
      n_unexp   <= '0;
    end
    else if (err_clr) begin
      n_timeout <= '0;
      n_failed  <= '0;
      n_unexp   <= '0;
    end
    else begin
      if (cpl_err.timeout && (n_timeout != '1)) begin
        n_timeout <= n_timeout + 8'd1;
      end
      if ((cpl_err.ur || cpl_err.ca || cpl_err.poisoned) && (n_failed != '1)) begin
        n_failed <= n_failed + 8'd1;
      end
      if (unexpected && (n_unexp != '1)) begin
        n_unexp <= n_unexp + 8'd1;
      end
    end
  end

  // ---- MSI: LitePCIeMSI ----------------------------------------------------------

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      msi_vector <= '0;
      msi_pend   <= '0;
    end
    else begin
      msi_vector <= msi_enable & ((msi_vector & ~clear_pulse) | {30'd0, irqs});
      msi_pend   <= msi_rdy ? (irqs & msi_enable[1:0]) : ((msi_pend | irqs) & msi_enable[1:0]);
    end
  end

  assign msi_req = (msi_pend != '0);

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
