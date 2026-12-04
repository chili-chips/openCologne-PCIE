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
//   dma_tags: the DMA Reader's tags and Completion reassembly, a port of
//   LitePCIe's TLP controller (litepcie/tlp/controller.py, BSD-2).
//
//   - A read request gets the lowest free of TAGS tags and goes out as an
//     MRd (mrd_*). It waits while all tags are in use.
//   - Completions (cpl, from the RX demux) land in the buffer of their tag,
//     MAX_DW DWs each, in the order they arrive. A request split at the
//     host's RCB comes back in several CplDs; CplDs of different tags may
//     interleave (2.4.1). Each tag owns its buffer, so cpl.rdy stays 1.
//   - The data leaves in request order (out_*), oldest tag first, as soon as
//     it is there. Host byte A+k is in out_dat[8k+7:8k].
//   - A request whose Completion is not Successful (or poisoned) ends with
//     one beat, out_err and out_last set. So does one not completed in time
//     (2.8): 2 to 3 times 2^TO_W clocks, 17 to 25 ms at 31.25 MHz. Data
//     that came for it before may have gone out already.
//   - A Completion must fit an outstanding request: our Requester ID, the
//     tag, and for data the Byte Count, Lower Address and Length of the
//     part due next. If not, it is an Unexpected Completion (2.3.2),
//     dropped, and the request waits on.
//   - A late Completion, of a request given up, must not meet the next one
//     with its tag. So a tag's upper bits (gen, in the 5 bits a Requester
//     has without Extended Tags) change each time a request on it fails.
//   - cpl_err and unexpected pulse for these. Requests that time out in the same
//     clock pulse once.
//   - Requests are 8-byte aligned and an even number of DWs, as LitePCIe's
//     Splitter makes them on a 64-bit datapath: every CplD then starts on a
//     DW pair.
//
//   Two banks, even and odd DWs, so a beat writes two DWs at any DW
//   position.
//==========================================================================

module dma_tags
  import tl_pkg::*;
  import trn_pkg::*;
#(
    parameter  int TAGS   = 4,                   // requests outstanding
    parameter  int MAX_DW = 128,                 // largest request: MRRS 512 bytes
    parameter  int TO_W   = 18,                  // Completion Timeout, see above
    localparam int TW     = $clog2(TAGS),
    localparam int GW     = 5 - TW,              // a tag: gen, then the buffer's number
    localparam int RW     = $clog2(MAX_DW / 2),  // a row: two DWs
    localparam int CW     = $clog2(MAX_DW) + 1   // a DW count, 0 .. MAX_DW
) (
    input  logic              clk,
    input  logic              rst_n,
    input  pcie_id_t          id,         // our Requester ID
    input  logic              to_en,      // the Completion Timeout runs

    // read requests, from the Reader
    input  logic              req_vld,
    output logic              req_rdy,
    input  logic     [  31:0] req_addr,
    input  logic     [CW-1:0] req_dw,     // 2 .. MAX_DW, even

    // the MRd to send, with its tag
    output logic              mrd_vld,
    input  logic              mrd_rdy,
    output logic     [  31:0] mrd_addr,
    output logic     [CW-1:0] mrd_dw,
    output logic     [   7:0] mrd_tag,

    trn_rx_if.dst             cpl,        // Completions only

    // the data, in request order
    output logic              out_vld,
    input  logic              out_rdy,
    output logic     [63:0]   out_dat,
    output logic              out_last,   // the request's last beat
    output logic              out_err,    // the request failed: no data in this beat

    output logic              pend,       // requests outstanding
    output cpl_err_t          cpl_err,    // a pulse each
    output logic              unexpected  // a pulse: a Completion that fits no request, dropped
);

  typedef logic [TW-1:0] tag_t;
  typedef logic [CW-1:0] cnt_t;
  typedef logic [RW:0] row_t;  // 0 .. MAX_DW/2

  // ---- The tags -----------------------------------------------------------

  logic [TAGS-1:0] live;  // a request is outstanding
  logic [TAGS-1:0] done;  // all its data is in, or it failed
  logic [TAGS-1:0] err;  // it failed
  cnt_t len[TAGS];  // its DWs
  cnt_t got[TAGS];  // its DWs in the buffer
  cnt_t left[TAGS];  // its DWs still due: len - got, in flip-flops (timing)
  logic [4:0] la[TAGS];  // Lower Address [6:2] of its next DW
  logic [GW-1:0] gen[TAGS];  // the tag's upper bits
  logic [1:0] age[TAGS];  // ticks since it went out

  tag_t free_tag;
  logic any_free;
  logic issue;

  always_comb begin
    any_free = 1'b0;
    free_tag = '0;
    for (int t = TAGS - 1; t >= 0; t--) begin
      if (!live[t]) begin
        any_free = 1'b1;
        free_tag = tag_t'(t);
      end
    end
  end

  assign mrd_vld  = req_vld & any_free;
  assign req_rdy  = mrd_rdy & any_free;
  assign mrd_addr = req_addr;
  assign mrd_dw   = req_dw;
  assign mrd_tag  = 8'({gen[free_tag], free_tag});
  assign issue    = req_vld & req_rdy;

  // the tags in request order: at most TAGS live, so it never overflows
  tag_t        q     [TAGS];
  tag_t        q_wr;
  tag_t        q_rd;
  logic [TW:0] q_cnt;

  // ---- Completions in ------------------------------------------------------

  typedef enum logic [1:0] {
    C_H01  = 2'd0,  // DW0, DW1
    C_H2   = 2'd1,  // DW2 and the first payload DW
    C_DATA = 2'd2,  // two payload DWs a beat
    C_DROP = 2'd3   // the rest of a Completion not taken
  } cpl_state_e;

  cpl_state_e        c_st;
  trn_dat_t          beat;  // first DW in [31:0]
  dw0_t              b_dw0;
  dw1_cpl_t          b_dw1;
  dw2_cpl_t          b_dw2;
  logic              c_sc;  // a Successful CplD
  logic              c_ep;  // ... poisoned
  logic              c_ur;  // Unsupported Request, or a Reserved status (2.2.9)
  logic              c_ca;  // Completer Abort
  logic              c_ok;  // ... its data is taken
  logic              c_fit;  // its Length is within its Byte Count
  logic       [11:0] c_bc;  // its Byte Count
  cnt_t              c_rem;  // its payload DWs still to come
  tag_t              c_tag;
  cnt_t              c_ptr;  // where its next DW goes in the tag's buffer
  logic       [ 4:0] c_la;  // ... its Lower Address [6:2]
  logic              busy;  // DW2's tag has a request waiting for data
  logic              mine;  // ... and the Completion is for it
  logic              part;  // ... and is the part due next
  logic              hit;
  tag_t              h_tag;
  cnt_t              c_left;  // the DWs due after it, by its Byte Count

  assign cpl.rdy = 1'b1;
  assign beat = trn_dw_swap(cpl.dat);
  assign b_dw0 = dw0_t'(beat[31:0]);
  assign b_dw1 = dw1_cpl_t'(beat[63:32]);
  assign b_dw2 = dw2_cpl_t'(beat[31:0]);
  assign h_tag = tag_t'(b_dw2.tag);
  assign c_ok = c_sc & ~c_ep;
  assign busy = live[h_tag] & ~done[h_tag];
  assign mine = busy & (b_dw2.tag == 8'({gen[h_tag], h_tag})) & (b_dw2.requester_id == id);
  assign part = c_fit
              & (c_bc == 12'({left[h_tag], 2'b00}))
              & (b_dw2.lower_addr == {la[h_tag], 2'b00});
  assign hit = mine & (c_sc ? part : (c_ur | c_ca));

  // The DWs this beat writes: a at p, b at p+1. Even DWs go to bank 0, odd
  // ones to bank 1, a row being a DW pair
  logic        wa;
  logic        wb;
  logic [31:0] da;
  logic [31:0] db;
  tag_t        wt;
  cnt_t        p;

  always_comb begin
    wa = 1'b0;
    wb = 1'b0;
    da = beat[31:0];
    db = beat[63:32];
    wt = c_tag;
    p  = c_ptr;
    if (cpl.vld) begin
      unique case (c_st)
        C_H2: begin
          // before the checks (timing): past got, a DW is not data yet
          wa = busy & c_ok & (got[h_tag] < len[h_tag]);
          da = beat[63:32];
          wt = h_tag;
          p  = got[h_tag];
        end
        C_DATA: begin
          wa = (c_rem != '0) & (c_ptr < len[c_tag]);
          wb = (c_rem > cnt_t'(1)) & (c_ptr + cnt_t'(1) < len[c_tag]);
        end
        default: ;
      endcase
    end
  end

  logic [  31:0] bank0[TAGS * MAX_DW / 2];
  logic [  31:0] bank1[TAGS * MAX_DW / 2];
  logic          we0;
  logic          we1;
  logic [  31:0] wd0;
  logic [  31:0] wd1;
  logic [RW-1:0] wr0;
  logic [RW-1:0] wr1;

  assign we0 = p[0] ? wb : wa;
  assign we1 = p[0] ? wa : wb;
  assign wd0 = p[0] ? db : da;
  assign wd1 = p[0] ? da : db;
  assign wr0 = RW'((p + cnt_t'(1)) >> 1);
  assign wr1 = RW'(p >> 1);

  always_ff @(posedge clk) begin
    if (we0) begin
      bank0[{wt, wr0}] <= wd0;
    end
    if (we1) begin
      bank1[{wt, wr1}] <= wd1;
    end
  end

  // ---- Data out, in request order --------------------------------------------

  tag_t        h;  // the oldest request's tag
  logic        head;
  row_t        rptr;  // its next row
  row_t        rows_len;
  row_t        rows_got;
  logic        can_rd;
  logic        err_out;
  logic        space;
  logic        fire_rd;
  logic        fire_err;
  logic        retire;
  logic        last_row;

  // the read in flight, and a 2-entry output buffer
  logic        rd_q;
  logic        rd_last_q;
  logic        rd_err_q;
  logic [31:0] rd0_q;
  logic [31:0] rd1_q;
  logic [63:0] e_dat                          [2];
  logic [ 1:0] e_last;
  logic [ 1:0] e_err;
  logic        e_wp;
  logic        e_rp;
  logic [ 1:0] e_cnt;
  logic        pop;

  assign h        = q[q_rd];
  assign head     = (q_cnt != '0);
  assign rows_len = row_t'(len[h] >> 1);
  assign rows_got = row_t'(got[h] >> 1);
  assign err_out  = head & err[h] & done[h];
  assign can_rd   = head & ~err[h] & (rptr < rows_got);
  assign last_row = (rptr + row_t'(1) == rows_len);
  assign space    = (2'(rd_q) + e_cnt) < 2'd2;
  assign fire_rd  = can_rd & space;
  assign fire_err = err_out & space;
  assign retire   = (fire_rd & last_row) | fire_err;
  assign pop      = out_vld & out_rdy;

  always_ff @(posedge clk) begin
    if (fire_rd) begin  // never meets a write: a_mem_rw
      rd0_q <= (we0 & ({wt, wr0} == {h, rptr[RW-1:0]})) ? 'x : bank0[{h, rptr[RW-1:0]}];
      rd1_q <= (we1 & ({wt, wr1} == {h, rptr[RW-1:0]})) ? 'x : bank1[{h, rptr[RW-1:0]}];
    end
  end

  always_ff @(posedge clk) begin
    if (rd_q) begin
      e_dat[e_wp] <= {dw_byte_swap(rd1_q), dw_byte_swap(rd0_q)};
    end
  end

  assign out_vld  = (e_cnt != '0);
  assign out_dat  = e_dat[e_rp];
  assign out_last = e_last[e_rp];
  assign out_err  = e_err[e_rp];

  // ---- Completion Timeout ------------------------------------------------------

  logic [TO_W-1:0] to_cnt;
  logic            tick;  // the requests get older, once no Completion is under way
  logic            tick_go;
  logic [TAGS-1:0] expire;

  assign tick_go = tick & (c_st == C_H01);
  assign pend    = (live != '0);

  always_comb begin
    for (int t = 0; t < TAGS; t++) begin
      expire[t] = tick_go & live[t] & ~done[t] & (age[t] == 2'd2);
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      to_cnt <= '0;
      tick   <= 1'b0;
    end
    else begin
      if (to_en) begin
        to_cnt <= to_cnt + 1'b1;
      end
      tick <= (to_en & (to_cnt == '1)) | (tick & ~tick_go);
    end
  end

  // ---- State ---------------------------------------------------------------

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      live       <= '0;
      done       <= '0;
      err        <= '0;
      q_wr       <= '0;
      q_rd       <= '0;
      q_cnt      <= '0;
      c_st       <= C_H01;
      c_sc       <= 1'b0;
      c_ep       <= 1'b0;
      c_ur       <= 1'b0;
      c_ca       <= 1'b0;
      c_fit      <= 1'b0;
      c_bc       <= '0;
      c_left     <= '0;
      c_rem      <= '0;
      c_tag      <= '0;
      c_ptr      <= '0;
      c_la       <= '0;
      cpl_err    <= '0;
      unexpected <= 1'b0;
      rptr       <= '0;
      rd_q       <= 1'b0;
      rd_last_q  <= 1'b0;
      rd_err_q   <= 1'b0;
      e_last     <= '0;
      e_err      <= '0;
      e_wp       <= 1'b0;
      e_rp       <= 1'b0;
      e_cnt      <= '0;
      for (int t = 0; t < TAGS; t++) begin
        len[t]  <= '0;
        got[t]  <= '0;
        left[t] <= '0;
        la[t]   <= '0;
        gen[t]  <= '0;
        age[t]  <= '0;
      end
      for (int t = 0; t < TAGS; t++) begin
        q[t] <= '0;
      end
    end
    else begin
      cpl_err    <= '0;
      unexpected <= 1'b0;

      // the Completion Timeout
      if (tick_go) begin
        for (int t = 0; t < TAGS; t++) begin
          age[t] <= age[t] + 2'd1;
        end
      end
      err             <= err | expire;
      done            <= done | expire;
      cpl_err.timeout <= (expire != '0);

      // a request goes out
      if (issue) begin
        live[free_tag] <= 1'b1;
        done[free_tag] <= 1'b0;
        err[free_tag]  <= 1'b0;
        len[free_tag]  <= req_dw;
        got[free_tag]  <= '0;
        left[free_tag] <= req_dw;
        la[free_tag]   <= req_addr[6:2];
        age[free_tag]  <= '0;
        q[q_wr]        <= free_tag;
        q_wr           <= q_wr + 1'b1;
      end

      // Completions
      if (cpl.vld) begin
        unique case (c_st)
          C_H01: begin
            c_sc   <= tlp_has_data(b_dw0) & (b_dw1.cpl_status == CPL_SC);
            c_ep   <= b_dw0.ep;
            c_ur   <= (b_dw1.cpl_status != CPL_SC) & (b_dw1.cpl_status != CPL_CA);
            c_ca   <= (b_dw1.cpl_status == CPL_CA);
            c_fit  <= ({tlp_length_dw(b_dw0), 2'b00} <= {1'b0, b_dw1.byte_count});
            c_bc   <= b_dw1.byte_count;
            c_left <= cnt_t'(b_dw1.byte_count[11:2]) - cnt_t'(tlp_length_dw(b_dw0));
            c_rem  <= tlp_has_data(b_dw0) ? cnt_t'(tlp_length_dw(b_dw0)) : '0;
            c_st   <= cpl.eof ? C_H01 : C_H2;
          end
          C_H2: begin
            c_tag <= h_tag;
            if (!hit) begin
              unexpected <= 1'b1;
            end
            else if (!c_ok) begin
              cpl_err.ur       <= c_ur;
              cpl_err.ca       <= c_ca;
              cpl_err.poisoned <= c_sc;
              err[h_tag]       <= 1'b1;
              done[h_tag]      <= 1'b1;
            end
            else if (cpl.eof) begin  // its only DW
              got[h_tag]  <= got[h_tag] + cnt_t'(1);
              la[h_tag]   <= la[h_tag] + 5'd1;
              left[h_tag] <= c_left;
              done[h_tag] <= (got[h_tag] + cnt_t'(1) >= len[h_tag]);
            end
            c_ptr <= got[h_tag] + cnt_t'(1);
            c_la  <= la[h_tag] + 5'd1;
            c_rem <= c_rem - cnt_t'(1);
            c_st  <= cpl.eof ? C_H01 : ((hit & c_ok) ? C_DATA : C_DROP);
          end
          C_DATA: begin
            c_ptr <= c_ptr + cnt_t'(2);
            c_la  <= c_la + 5'd2;
            c_rem <= c_rem - cnt_t'(2);
            if (cpl.eof) begin
              got[c_tag]  <= c_ptr + ((c_rem > cnt_t'(1)) ? cnt_t'(2) : cnt_t'(1));
              la[c_tag]   <= c_la + ((c_rem > cnt_t'(1)) ? 5'd2 : 5'd1);
              left[c_tag] <= c_left;
              done[c_tag] <= (c_ptr + ((c_rem > cnt_t'(1)) ? cnt_t'(2) : cnt_t'(1)) >= len[c_tag]);
              c_st        <= C_H01;
            end
          end
          C_DROP: begin
            if (cpl.eof) begin
              c_st <= C_H01;
            end
          end
          default: c_st <= C_H01;
        endcase
      end

      // data out
      rd_q      <= fire_rd | fire_err;
      rd_last_q <= retire;
      rd_err_q  <= fire_err;
      if (fire_rd) begin
        rptr <= last_row ? '0 : rptr + row_t'(1);
      end
      if (fire_err) begin
        rptr   <= '0;
        gen[h] <= gen[h] + 1'b1;
      end
      if (retire) begin
        live[h] <= 1'b0;
        q_rd    <= q_rd + 1'b1;
      end
      q_cnt <= q_cnt + (TW + 1)'(issue) - (TW + 1)'(retire);

      if (rd_q) begin
        e_last[e_wp] <= rd_last_q;
        e_err[e_wp]  <= rd_err_q;
        e_wp         <= ~e_wp;
      end
      if (pop) begin
        e_rp <= ~e_rp;
      end
      e_cnt <= e_cnt + 2'(rd_q) - 2'(pop);
    end
  end

`ifndef SYNTHESIS
  always @(posedge clk) begin : a_req
    if (issue && (req_dw < cnt_t'(2) || req_dw > cnt_t'(MAX_DW) || req_dw[0]
                  || req_addr[2:0] != 3'd0)) begin
      $error("dma_tags: a request of %0d DWs at 0x%08h: 8-byte aligned, 2 .. %0d DWs, even",
             req_dw, req_addr, MAX_DW);
    end
  end
`endif

`ifndef SYNTHESIS
  // GateMate block RAM has no read-first mode (4.build/README.md, "Block RAM
  // without read-first"): a row is read only once it is written
  always @(posedge clk) begin : a_mem_rw
    if (rst_n && fire_rd && ((we0 && ({wt, wr0} == {h, rptr[RW-1:0]}))
                             || (we1 && ({wt, wr1} == {h, rptr[RW-1:0]})))) begin
      $error("dma_tags: a read meets a write, tag %0d row %0d", h, rptr);
    end
  end
`endif

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
