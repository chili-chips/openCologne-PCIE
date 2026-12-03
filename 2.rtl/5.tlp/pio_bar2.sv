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
//   pio_bar2: Burst PIO in hardware (PLUS_BAR2_BURSTPIO). BAR2 is block RAM,
//   2^BAR2_SIZE_BITS bytes; MemWr and MemRd to it are served here, at one
//   64-bit beat a clock, with no CPU. It sits on TRN between the TL and
//   trn_bridge:
//
//     TL --trn_rx--> [BAR2 TLPs end here]    --rx_br--> trn_bridge (all others)
//     TL <--trn_tx-- [our CplDs, or bridge's] <--tx_br-- trn_bridge
//
//   - MemWr: every payload DW is written, First and Last DW Byte Enables
//     honoured (byte enable i: bits [31-8i -: 8], big-endian on TRN). The TL
//     has dropped a poisoned MemWr already.
//   - MemRd: one CplD per block of Max_Payload_Size the read touches (128 or
//     256 bytes: an Endpoint's Read Completion Boundary is 128, and a CplD may
//     span several, 2.3.1.1), Byte Count and Lower Address as in
//     Base Specification 2.2.9 and 2.3.1.1. A read past the end of BAR2
//     wraps to its start.
//   - The RAM is two banks, even and odd DWs, so each beat writes or reads two
//     neighbouring DWs at any DW address.
//   - trn_bridge does not wait on trn_tx.rdy: it sends a TLP whole once it
//     starts. Before its CplDs, pio_bar2 shows trn_bridge no TX room
//     (free_words 0), which pauses the SOC at its next TLP boundary, waits
//     for the bridge's TLP in flight to end, then takes the TX side until
//     the last CplD of the read. trn_bridge (openPCIE) is not changed.
//   - A MemRd stops further BAR2 TLPs (rdy low) until its last CplD is sent;
//     other TLPs keep flowing to trn_bridge.
//==========================================================================

module pio_bar2
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
(
    input  logic       clk,
    input  logic       rst_n,         // core_rst_n

    input  pcie_id_t   completer_id,  // the core ID (cfg_if)
    input  pcie_size_e max_payload,   // Max_Payload_Size, as the host set it

    trn_rx_if.dst      rx_tl,         // TLPs from the TL
    trn_rx_if.src      rx_br,         // to trn_bridge: all but BAR2
    trn_tx_if.src      tx_tl,         // TLPs to the TL
    trn_tx_if.dst      tx_br          // from trn_bridge
);

  localparam int         DAW      = BAR2_SIZE_BITS - 2;                   // DW address in BAR2
  localparam int         RAW      = DAW - 1;                              // row address of a bank

  // TX room for a CplD: as trn_tx_throttle, a largest TLP and 4 beats in flight
  localparam trn_words_t FREE_MIN = trn_words_t'(TRN_TLP_MAX_BEATS + 4);

  typedef logic [DAW-1:0] dw_addr_t;
  typedef logic [RAW-1:0] row_t;

  // First and last enabled byte of a DW's Byte Enables; none counts as 0
  function automatic logic [1:0] be_lo(input logic [3:0] be);
    return be[0] ? 2'd0 : be[1] ? 2'd1 : be[2] ? 2'd2 : be[3] ? 2'd3 : 2'd0;
  endfunction

  // BE[0] alone, or none, both give 0: only BE[3:1] matter
  function automatic logic [1:0] be_hi(input logic [3:1] be);
    return be[3] ? 2'd3 : be[2] ? 2'd2 : be[1] ? 2'd1 : 2'd0;
  endfunction

  // ---- RX: BAR2 TLPs here, all others to trn_bridge ----------------------------

  trn_dat_t  rx_beat;  // first DW in [31:0]
  logic      rx_rdy;  // takes a BAR2 beat
  logic      rx_take;
  hdr_dw01_t rx_dw01;
  hdr_dw23_t rx_dw23;

  assign rx_beat    = trn_dw_swap(rx_tl.dat);
  assign rx_dw01    = hdr_dw01_t'(rx_beat);
  assign rx_dw23    = hdr_dw23_t'(rx_beat);

  assign rx_br.dat  = rx_tl.dat;
  assign rx_br.eof  = rx_tl.eof;
  assign rx_br.vld  = rx_tl.vld & ~rx_tl.bar2;
  assign rx_br.bar2 = 1'b0;
  assign rx_tl.rdy  = rx_tl.bar2 ? rx_rdy : rx_br.rdy;

  assign rx_take    = rx_tl.vld & rx_tl.bar2 & rx_rdy;

  // where in the TLP the beat is
  typedef enum logic [1:0] {
    RX_H01  = 2'd0,  // header DW0, DW1
    RX_H23  = 2'd1,  // DW2 and DW3 (4DW), or DW2 and the first payload DW
    RX_DATA = 2'd2   // payload
  } rx_pos_e;

  rx_pos_e           rx_pos;

  // the TLP's header
  logic              h_wr;  // MemWr
  logic              h_4dw;
  tlp_dw_cnt_t       h_len;  // payload DWs, 1 .. 1024
  logic        [3:0] h_fbe;
  logic        [3:0] h_lbe;
  pcie_id_t          h_rid;
  logic        [7:0] h_tag;
  logic        [2:0] h_tc;
  logic        [1:0] h_attr;

  dw_addr_t          rx_addr;  // the DW address of beat 1
  assign rx_addr = h_4dw ? rx_dw23.dw3.addr_lo.addr[DAW-1:0] : rx_dw23.dw2.addr_lo.addr[DAW-1:0];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_pos <= RX_H01;
      h_wr   <= 1'b0;
      h_4dw  <= 1'b0;
      h_len  <= '0;
      h_fbe  <= '0;
      h_lbe  <= '0;
      h_rid  <= '0;
      h_tag  <= '0;
      h_tc   <= '0;
      h_attr <= '0;
    end
    else if (rx_take) begin
      if (rx_tl.eof) begin
        rx_pos <= RX_H01;
      end
      else if (rx_pos == RX_H01) begin
        rx_pos <= RX_H23;
      end
      else begin
        rx_pos <= RX_DATA;
      end

      if (rx_pos == RX_H01) begin
        h_wr   <= rx_dw01.dw0.fmt[1];
        h_4dw  <= rx_dw01.dw0.fmt[0];
        h_len  <= {rx_dw01.dw0.length == '0, rx_dw01.dw0.length};
        h_fbe  <= rx_dw01.dw1.req.first_be;
        h_lbe  <= rx_dw01.dw1.req.last_be;
        h_rid  <= rx_dw01.dw1.req.requester_id;
        h_tag  <= rx_dw01.dw1.req.tag;
        h_tc   <= rx_dw01.dw0.tc;
        h_attr <= rx_dw01.dw0.attr;
      end
    end
  end

  // ---- MemWr: two DWs a beat, A (first) at w_base, B at w_base + 1 ---------------

  dw_addr_t          wa;  // DW address of the next payload beat's first DW
  tlp_dw_cnt_t       w_left;  // payload DWs still to come
  logic              w_first;  // the next DW is the first of the TLP

  logic              w_beat;  // a beat with payload
  dw_addr_t          w_base;
  logic        [3:0] w_be_a;
  logic        [3:0] w_be_b;

  always_comb begin
    w_beat = 1'b0;
    w_base = wa;
    w_be_a = '0;
    w_be_b = '0;
    if (rx_take && h_wr) begin
      if (rx_pos == RX_H23 && !h_4dw) begin
        // 3DW: the first payload DW is in [63:32], B of the slot below
        w_beat = 1'b1;
        w_base = rx_addr - dw_addr_t'(1);
        w_be_b = h_fbe;
      end
      else if (rx_pos == RX_DATA) begin
        w_beat = 1'b1;
        w_be_a = (w_left == '0) ? 4'h0
               : w_first ? h_fbe
               : (w_left == tlp_dw_cnt_t'(1)) ? h_lbe : 4'hF;
        w_be_b = (w_left < tlp_dw_cnt_t'(2)) ? 4'h0 : (w_left == tlp_dw_cnt_t'(2)) ? h_lbe : 4'hF;
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wa      <= '0;
      w_left  <= '0;
      w_first <= 1'b0;
    end
    else if (rx_take && h_wr) begin
      if (rx_pos == RX_H23) begin
        wa      <= h_4dw ? rx_addr : rx_addr + dw_addr_t'(1);
        w_left  <= h_4dw ? h_len : h_len - tlp_dw_cnt_t'(1);
        w_first <= h_4dw;
      end
      else if (rx_pos == RX_DATA) begin
        wa      <= wa + dw_addr_t'(2);
        w_left  <= (w_left < tlp_dw_cnt_t'(2)) ? '0 : w_left - tlp_dw_cnt_t'(2);
        w_first <= 1'b0;
      end
    end
  end

  // the write, one clock later: A and B always land in different banks
  row_t        wr_row0;
  row_t        wr_row1;
  logic [31:0] wr_dat0;
  logic [31:0] wr_dat1;
  logic [ 3:0] wr_be0;
  logic [ 3:0] wr_be1;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_be0 <= '0;
      wr_be1 <= '0;
    end
    else begin
      wr_be0 <= ~w_beat ? 4'h0 : w_base[0] ? w_be_b : w_be_a;
      wr_be1 <= ~w_beat ? 4'h0 : w_base[0] ? w_be_a : w_be_b;
    end
  end

  always_ff @(posedge clk) begin
    wr_row0 <= w_base[DAW-1:1] + row_t'(w_base[0]);
    wr_row1 <= w_base[DAW-1:1];
    wr_dat0 <= w_base[0] ? rx_beat[63:32] : rx_beat[31:0];
    wr_dat1 <= w_base[0] ? rx_beat[31:0] : rx_beat[63:32];
  end

  // ---- the RAM: even DWs in bank 0, odd DWs in bank 1 ------------------------

  logic        rd_en;
  row_t        rd_row0;
  row_t        rd_row1;
  logic [31:0] rd_dat0;
  logic [31:0] rd_dat1;

  logic [31:0] bank0   [2**RAW];
  logic [31:0] bank1   [2**RAW];

  // write, else read (GateMate block RAM has no read-first): a MemRd is
  // served only after the MemWr before it is written
  always_ff @(posedge clk) begin
    if (|wr_be0) begin
      for (int i = 0; i < 4; i++) begin
        if (wr_be0[i]) begin
          bank0[wr_row0][31-8*i-:8] <= wr_dat0[31-8*i-:8];
        end
      end
    end
    else if (rd_en) begin
      rd_dat0 <= bank0[rd_row0];
    end
  end

  always_ff @(posedge clk) begin
    if (|wr_be1) begin
      for (int i = 0; i < 4; i++) begin
        if (wr_be1[i]) begin
          bank1[wr_row1][31-8*i-:8] <= wr_dat1[31-8*i-:8];
        end
      end
    end
    else if (rd_en) begin
      rd_dat1 <= bank1[rd_row1];
    end
  end

  // ---- MemRd: CplDs, one per Max_Payload_Size block ----------------------------------

  typedef enum logic [2:0] {
    C_IDLE = 3'd0,  // BAR2 TLPs flow in
    C_HOLD = 3'd1,  // pause trn_bridge, wait for its TLP in flight to end
    C_PREP = 3'd2,  // the next CplD's header
    C_WAIT = 3'd3,  // TX room
    C_SEND = 3'd4   // its beats
  } cpl_state_e;

  cpl_state_e         c_st;

  // the read: what is left of it
  dw_addr_t           c_s;  // DW address of the next CplD's first DW
  tlp_dw_cnt_t        c_left;  // DWs
  logic        [12:0] c_bc;  // Byte Count, 1 .. 4096
  logic        [ 1:0] c_lo;  // first byte in the first DW
  logic               c_first;  // the next CplD is the first

  // the CplD being sent
  logic        [ 6:0] c_n;  // its DWs, 1 .. 64
  logic        [ 5:0] c_last;  // its last beat
  logic        [ 5:0] c_j;  // the beat on tx_tl
  logic               c_swap;  // a DW pair starts at an odd address: bank 1 first
  dw0_t               c_h0;
  dw1_cpl_t           c_h1;
  dw2_cpl_t           c_h2;

  logic        [ 1:0] hold_cnt;
  logic               br_mid;  // trn_bridge is inside a TLP
  logic               own;  // our CplDs on tx_tl

  logic               c_go;  // a MemRd's last header beat
  logic               c_beat;  // a CplD beat goes
  logic               mps_256;  // CplDs up to 256 bytes, not 128
  logic        [ 6:0] c_room;  // DWs to the end of the block
  logic        [ 6:0] c_n_next;
  logic        [ 1:0] m_lo;
  logic        [ 1:0] m_hi;
  logic        [12:0] m_bc;

  assign rx_rdy   = (c_st == C_IDLE);
  assign c_go     = rx_take & ~h_wr & (rx_pos == RX_H23);
  assign c_beat   = (c_st == C_SEND) & tx_tl.rdy;
  assign rd_en    = c_beat;

  assign mps_256  = (PCIE_MPS_BYTES == 256) & (max_payload != SZ_128B);
  assign c_room   = mps_256
                  ? 7'd64 - {1'b0, c_s[5:0]}
                  : 7'd32 - {2'b00, c_s[4:0]};
  assign c_n_next = (c_left < tlp_dw_cnt_t'(c_room)) ? c_left[6:0]              : c_room;

  // Byte Count of the whole read (2.3.1.1); a zero-length read counts 1
  assign m_lo     = (h_fbe == '0)               ? 2'd0              : be_lo(h_fbe);
  assign m_hi     = (h_len == tlp_dw_cnt_t'(1)) ? be_hi(h_fbe[3:1]) : be_hi(h_lbe[3:1]);
  assign m_bc     = {h_len, 2'b00} - 13'(m_lo) - 13'(2'd3 - m_hi);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      c_st     <= C_IDLE;
      c_s      <= '0;
      c_left   <= '0;
      c_bc     <= '0;
      c_lo     <= '0;
      c_first  <= 1'b0;
      c_n      <= '0;
      c_last   <= '0;
      c_j      <= '0;
      c_swap   <= 1'b0;
      c_h0     <= '0;
      c_h1     <= '0;
      c_h2     <= '0;
      rd_row0  <= '0;
      rd_row1  <= '0;
      hold_cnt <= '0;
      own      <= 1'b0;
    end
    else begin
      unique case (c_st)
        C_IDLE: begin
          hold_cnt <= '0;
          if (c_go) begin
            c_s     <= rx_addr;
            c_left  <= h_len;
            c_bc    <= m_bc;
            c_lo    <= m_lo;
            c_first <= 1'b1;
            c_st    <= C_HOLD;
          end
        end

        // trn_bridge sees no room from the first clock here: a TLP it starts
        // still shows up on tx_br by the third
        C_HOLD: begin
          if (hold_cnt != 2'd3) begin
            hold_cnt <= hold_cnt + 2'd1;
          end
          else if (!br_mid && !tx_br.vld) begin
            own  <= 1'b1;
            c_st <= C_PREP;
          end
        end

        C_PREP: begin
          c_n               <= c_n_next;
          c_last            <= 6'((c_n_next + 7'd4) >> 1) - 6'd1;
          c_j               <= '0;
          c_swap            <= ~c_s[0];
          rd_row0           <= c_s[DAW-1:1];
          rd_row1           <= c_s[DAW-1:1] - row_t'({~c_s[0]});
          c_h0              <= '0;
          c_h0.fmt          <= TLP_FMT_3DW_DATA;
          c_h0.tlp_type     <= TLP_TYPE_CPL;
          c_h0.tc           <= h_tc;
          c_h0.attr         <= h_attr;
          c_h0.length       <= tlp_len_t'(c_n_next);
          c_h1              <= '0;
          c_h1.completer_id <= completer_id;
          c_h1.cpl_status   <= CPL_SC;
          c_h1.byte_count   <= c_bc[11:0];
          c_h2              <= '0;
          c_h2.requester_id <= h_rid;
          c_h2.tag          <= h_tag;
          c_h2.lower_addr   <= {c_s[4:0], c_first ? c_lo : 2'd0};
          c_st              <= C_WAIT;
        end

        C_WAIT: begin
          if (tx_tl.rdy && tx_tl.free_words >= FREE_MIN) begin
            c_st <= C_SEND;
          end
        end

        C_SEND: begin
          if (c_beat) begin
            c_j     <= c_j + 6'd1;
            rd_row0 <= rd_row0 + row_t'(1);
            rd_row1 <= rd_row1 + row_t'(1);
            if (c_j == c_last) begin
              c_s     <= c_s + dw_addr_t'(c_n);
              c_left  <= c_left - tlp_dw_cnt_t'(c_n);
              c_bc    <= c_bc - {4'd0, c_n, 2'b00} + (c_first ? 13'(c_lo) : 13'd0);
              c_first <= 1'b0;
              if (c_left == tlp_dw_cnt_t'(c_n)) begin
                own  <= 1'b0;
                c_st <= C_IDLE;
              end
              else begin
                c_st <= C_PREP;
              end
            end
          end
        end

        default: c_st <= C_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      br_mid <= 1'b0;
    end
    else if (tx_br.vld) begin
      br_mid <= ~tx_br.eof;
    end
  end

  // ---- TX: trn_bridge's TLPs, or our CplDs ------------------------------------

  trn_dat_t c_beat_dat;  // first DW in [31:0]

  always_comb begin
    if (c_j == '0) begin
      c_beat_dat = {c_h1, c_h0};
    end
    else begin
      c_beat_dat[31:0]  = (c_j == 6'd1) ? c_h2 : c_swap ? rd_dat1 : rd_dat0;
      c_beat_dat[63:32] = c_swap ? rd_dat0 : rd_dat1;
    end
  end

  assign tx_tl.dat        = own ? trn_dw_swap(c_beat_dat)            : tx_br.dat;
  assign tx_tl.sof        = own ? (c_st == C_SEND) & (c_j == '0)     : tx_br.sof;
  assign tx_tl.eof        = own ? (c_st == C_SEND) & (c_j == c_last) : tx_br.eof;
  assign tx_tl.vld        = own ? (c_st == C_SEND)                   : tx_br.vld;

  assign tx_br.rdy        = tx_tl.rdy & ~own;
  assign tx_br.free_words = (c_st == C_IDLE) ? tx_tl.free_words : '0;

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 1, 2026
// -----------------------------------------------------------------------------
