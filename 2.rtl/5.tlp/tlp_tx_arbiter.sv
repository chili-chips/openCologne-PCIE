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
//==========================================================================

module tlp_tx_arbiter
  import tl_pkg::*;
  import dll_pkg::*;
(
    input  logic            clk,
    input  logic            rst_n,
    input  tl_src_t         int_src,
    output logic            int_ready,
    input  tl_beat_t        app_tx,
    input  tlp_kind_e       app_kind,           // the app head's, from the queue
    input  fc_data_t        app_credits,        // ... its data credits
    output logic            app_tx_ready,
    input  logic            bus_master_enable,
    input  fc_tx_t    [2:0] tx_fc,
    output fc_rel_t         consume,
    output tl_beat_t        tx,
    output logic            tx_half,
    input  logic            tx_ready
);

  typedef enum logic [1:0] {
    IDLE     = 2'd0,
    SEND     = 2'd1,
    WAIT_LOW = 2'd2
  } state_e;

  typedef enum logic {
    SRC_INT = 1'b0,
    SRC_APP = 1'b1
  } src_e;

  // What each class has left, a clock late: one adder behind the head, not two
  fc_data_t [2:0] data_left;  // limit - consumed
  logic     [2:0] hdr_ok;  // room for one more header
  logic           consume_q;  // data_left and hdr_ok do not have the last TLP yet

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      data_left <= '0;
      hdr_ok    <= '0;
      consume_q <= 1'b0;
    end
    else begin
      consume_q <= consume.valid;
      for (int c = 0; c < 3; c++) begin
        data_left[c] <= tx_fc[c].limit.data - tx_fc[c].consumed.data;
        hdr_ok[c]    <= tx_fc[c].inf_hdr
                     | (tx_fc[c].limit.hdr - tx_fc[c].consumed.hdr - 8'd1 <= FC_HDR_HALF);
      end
    end
  end

  // need_data fits, in a class with data_left left; hdr: so does a header
  function automatic logic credit_ok(
      input logic     hdr,
      input logic     inf_data,
      input fc_data_t left,
      input fc_data_t need_data
  );
    return hdr & ((need_data == 12'd0) | inf_data | (left - need_data <= FC_DATA_HALF));
  endfunction

  hdr_dw01_t       app_hdr_dw01;
  fc_class_e       app_class;

  logic            app_is_req;
  logic            app_allowed;
  logic            app_head;
  logic            app_ok;
  logic      [3:0] app_fc_ok;  // the app head fits each class's credits (FC_RSVD: never)
  logic            int_head;
  logic            int_blocked;
  logic            int_ok;

  state_e          state;
  src_e            sel;
  src_e            last_sel;
  logic            app_half_r;

  // last clock's verdicts (see below)
  logic            app_ok_q;
  logic            int_ok_q;
  fc_class_e       app_class_q;
  fc_data_t        app_credits_q;
  logic            app_half_q;

  logic            can_start;
  logic            pick_app;
  logic            pick_int;
  logic            src_valid;
  logic            src_last;
  logic            src_take;

  assign app_hdr_dw01 = app_tx.data;
  assign app_class = tlp_class(app_kind);

  assign app_is_req = (app_kind == K_MRD)
                    | (app_kind == K_MRDLK)
                    | (app_kind == K_MWR)
                    | (app_kind == K_IORD)
                    | (app_kind == K_IOWR)
                    | (app_kind == K_ATOMIC);
  assign app_allowed = ~app_is_req | bus_master_enable;
  assign app_head = app_tx.valid & app_tx.first & app_allowed;
  // the head's credits against each class at once, then its class picks
  for (genvar c = 0; c < 3; c++) begin : g_app_fc
    assign app_fc_ok[c] = credit_ok(
        tx_fc[c].init & hdr_ok[c], tx_fc[c].inf_data, data_left[c], app_credits
    );
  end
  assign app_fc_ok[FC_RSVD] = 1'b0;
  assign app_ok = app_head & app_fc_ok[app_class];
  assign int_head = int_src.valid & int_src.first;
  // a Completion must not pass a posted request that waits for credits; a
  // posted head that shows up now has no verdict yet, so it blocks too
  assign int_blocked = (int_src.fc_class == FC_CPL) & app_head & (app_class == FC_P) & ~app_ok_q;
  assign int_ok = int_head & credit_ok(
      tx_fc[int_src.fc_class].init & hdr_ok[int_src.fc_class],
      tx_fc[int_src.fc_class].inf_data,
      data_left[int_src.fc_class],
      int_src.data_credits
  ) & ~int_blocked;

  // The decode and the credit check take a clock: app_ok_q and int_ok_q
  // are last clock's verdict on a head that is still there (the critical
  // path ran from the queue's RAM through the decode, the credit adders and
  // the pick into the FSM: 24.5 levels). A late verdict is safe: a limit
  // only grows, and consumed changes only by our own consume, at the end of
  // its clock (fc_credit) and is in data_left and hdr_ok a clock later, so
  // the verdicts of that clock and the next are dropped. A head
  // shows up in WAIT_LOW at the latest, so back-to-back TLPs lose no clock.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      app_ok_q      <= 1'b0;
      int_ok_q      <= 1'b0;
      app_class_q   <= FC_P;
      app_credits_q <= 12'd0;
      app_half_q    <= 1'b0;
    end
    else begin
      app_ok_q      <= app_ok & ~consume.valid & ~consume_q;
      int_ok_q      <= int_ok & ~consume.valid & ~consume_q;
      app_class_q   <= app_class;
      app_credits_q <= app_credits;
      app_half_q    <= tlp_last_half(app_hdr_dw01.dw0);
    end
  end

  assign can_start    = (state == IDLE) & tx_ready;
  assign pick_app     = app_ok_q & app_head & (~(int_ok_q & int_head) | last_sel == SRC_INT);
  assign pick_int     = int_ok_q & int_head & ~pick_app;

  assign src_valid    = (sel == SRC_APP) ? app_tx.valid : int_src.valid;
  assign src_last     = (sel == SRC_APP) ? app_tx.last  : int_src.last;
  assign src_take     = (state == SEND) & src_valid;

  assign int_ready    = src_take & (sel == SRC_INT);
  assign app_tx_ready = src_take & (sel == SRC_APP);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state            <= IDLE;
      sel              <= SRC_INT;
      last_sel         <= SRC_APP;
      app_half_r       <= 1'b0;
      consume.valid    <= 1'b0;
      consume.fc_class <= FC_P;
      consume.data     <= 12'd0;
    end
    else begin
      consume.valid <= 1'b0;
      unique case (state)
        IDLE: begin
          if (can_start && (pick_app || pick_int)) begin
            sel              <= pick_app ? SRC_APP : SRC_INT;
            last_sel         <= pick_app ? SRC_APP : SRC_INT;
            app_half_r       <= app_half_q;
            consume.valid    <= 1'b1;
            consume.fc_class <= pick_app ? app_class_q : int_src.fc_class;
            consume.data     <= pick_app ? app_credits_q : int_src.data_credits;
            state            <= SEND;
          end
        end
        SEND: begin
          if (src_take && src_last) begin
            state <= WAIT_LOW;
          end
        end
        WAIT_LOW: begin
          if (!tx_ready) begin
            state <= IDLE;
          end
        end
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      tx      <= '0;
      tx_half <= 1'b0;
    end
    else if (src_take) begin
      tx.valid <= 1'b1;
      tx.first <= (sel == SRC_APP) ? app_tx.first : int_src.first;
      tx.last  <= src_last;
      tx.data  <= (sel == SRC_APP) ? app_tx.data : int_src.data;
      tx_half  <= src_last & ((sel == SRC_APP) ? app_half_r : int_src.half);
    end
    else begin
      tx      <= '0;
      tx_half <= 1'b0;
    end
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 21, 2026
// -----------------------------------------------------------------------------
