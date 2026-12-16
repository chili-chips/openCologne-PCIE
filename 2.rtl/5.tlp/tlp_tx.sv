// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tlp_tx: the transmit side of the TL. It keeps the host's credit limits and
//   what we have used of them (2.6.1.1), chooses between cpl_gen and the user's
//   TLPs, lets one through the credit gate, and streams it to the DLL.
//==========================================================================

module tlp_tx
  import tl_pkg::*;
  import dll_pkg::*;
#(
    // Simulation only, 0 in every build: 1 plants pci_eerie's arbiter race
    // (below), for the host's cfg race to catch (5.sim, TX_RACE=1)
`ifdef TLP_TX_SIM_RACE
    parameter bit SIM_RACE = 1'b1
`else
    parameter bit SIM_RACE = 1'b0
`endif
) (
    input  logic           clk,
    input  logic           rst_n,              // the credits: they come in DL_Init, before DL_Up
    input  logic           dl_up,              // the rest
    input  logic           dl_inactive,
    input  fc_dllp_t       rx_dllp,

    input  tl_src_t        int_src,            // cpl_gen
    output logic           int_ready,
    input  logic           app_valid,          // the user's, from the TX queue
    input  tl_txq_t        app_head,           // ... its head word
    output logic           app_tx_ready,
    input  logic           bus_master_enable,

    output tl_beat_t       tx,                 // to the DLL
    output logic           tx_half,
    input  logic           tx_ready,           // the retry buffer has room; low inside a TLP

    output logic           rd_sent,            // a MemRd of the user's went to the DLL ...
    output logic     [7:0] rd_tag              // ... with this Tag: its Completion Timeout starts
);

  typedef enum logic {
    SRC_INT = 1'b0,
    SRC_APP = 1'b1
  } src_e;

  logic            start;  // a TLP passes the gate

  // ---- The host's credits, per class (2.6.1.1) --------------------------------------------
  // CREDIT_LIMIT is set by the first InitFC1 or InitFC2, and by each UpdateFC; 0 in
  // InitFC is infinite (2.6.1). CREDITS_CONSUMED is 0 at initialization
  fc_tx_t    [2:0] fc;
  fc_data_t  [2:0] data_left;  // CREDIT_LIMIT - CREDITS_CONSUMED, a clock late
  logic      [2:0] hdr_ok;  // room for one more header, a clock late
  fc_class_e       c_class;  // the candidate's class ...
  fc_data_t        c_need;  // ... and data credits

  logic  fc_dllp, fc_init, fc_update;
  assign fc_dllp   = rx_dllp.valid & (rx_dllp.update_type != FC_RSVD);
  assign fc_init   = (rx_dllp.packet_type == DLLP_INITFC1) | (rx_dllp.packet_type == DLLP_INITFC2);
  assign fc_update = (rx_dllp.packet_type == DLLP_UPDATEFC);

  // One block per class: a member of fc[i] is written only at a constant i on
  // Icarus 14 (iverilog#1895)
  for (genvar i = 0; i < 3; i++) begin : g_fc
    logic  dllp_hit, start_hit;  // the DLLP is for this class; the TLP at the gate is
    assign dllp_hit  = fc_dllp & (rx_dllp.update_type == fc_class_e'(i));
    assign start_hit = start & (c_class == fc_class_e'(i));

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        fc[i] <= '0;
      end
      else if (dl_inactive) begin
        fc[i] <= '0;
      end
      else begin
        if (dllp_hit && fc_init && !fc[i].init) begin
          fc[i].limit    <= rx_dllp.cred;
          fc[i].inf_hdr  <= (rx_dllp.cred.hdr == 8'd0);
          fc[i].inf_data <= (rx_dllp.cred.data == 12'd0);
          fc[i].init     <= 1'b1;
        end
        else if (dllp_hit && fc_update) begin  // an infinite one's limit is not looked at
          fc[i].limit <= rx_dllp.cred;
        end
        // CREDITS_CONSUMED := (CREDITS_CONSUMED + Increment) mod 2^[Field Size], for
        // each TLP let through the gate
        if (start_hit) begin
          fc[i].consumed.hdr  <= fc[i].consumed.hdr + 8'd1;
          fc[i].consumed.data <= fc[i].consumed.data + c_need;
        end
      end
    end
  end

  // The gate (2.6.1.1): (CREDIT_LIMIT - (CREDITS_CONSUMED + required)) mod 2^[Field Size]
  // <= 2^[Field Size] / 2, unless infinite. Before InitFC, limit and consumed are 0:
  // no room for a header
  always_ff @(posedge clk) begin
    for (int c = 0; c < 3; c++) begin
      data_left[c] <= fc[c].limit.data - fc[c].consumed.data;
      hdr_ok[c]    <= fc[c].inf_hdr | (fc[c].limit.hdr - fc[c].consumed.hdr - 8'd1 <= FC_HDR_HALF);
    end
  end

  // ---- One candidate at a time, at the gate -------------------------------------------------
  // Its verdict is registered (ok_q). It is safe a clock late: a limit only grows,
  // and consumed moves only at our own start; that is in data_left 2 clocks later,
  // while the TLP is still being sent. A head, once there, stays until it is taken:
  // both sources hold it
  src_e cand;
  logic app_go, int_go;  // a TLP's first word is there, and may go
  logic dropping;  // the user's TLP at the head is dropped (below)
  logic c_ok;
  logic v_q, ok_q;  // last clock's verdict on cand, and it is about cand
  logic flip;  // try the other source next

  // D2a: a Completion must not pass a Posted Request (2.4.1). Ours: none passes
  // the user's posted one at the head, sent or not
  assign app_go = app_valid & app_head.first & (~app_head.req | bus_master_enable) & ~dropping;
  assign int_go   = int_src.valid
                  & int_src.first
                  & ~((int_src.fc_class == FC_CPL) & app_go & (app_head.fc_class == FC_P));

  // if/else here and below: Icarus takes no ?: of enum values (#18)
  always_comb begin
    if (cand == SRC_APP) begin
      c_class = app_head.fc_class;
    end
    else begin
      c_class = int_src.fc_class;
    end
  end
  assign c_need = (cand == SRC_APP) ? fc_data_t'(app_head.credits) : int_src.data_credits;
  assign c_ok     = ((cand == SRC_APP) ? app_go : int_go)
                  & hdr_ok[c_class]
                  & (fc[c_class].inf_data | (data_left[c_class] - c_need <= FC_DATA_HALF));

  // to the other source when it has a TLP and this one cannot go: it has none
  // (also once its TLP is under way), or it waits for credits
  assign flip = ((cand == SRC_APP) ? int_go : app_go) & v_q & ~ok_q;

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      cand <= SRC_INT;
      v_q  <= 1'b0;
      ok_q <= 1'b0;
    end
    else begin
      if (flip && (cand == SRC_APP)) begin
        cand <= SRC_INT;
      end
      else if (flip) begin
        cand <= SRC_APP;
      end
      v_q  <= ~flip;
      ok_q <= c_ok;
    end
  end

  // ---- The TLP, word by word -----------------------------------------------------------------
  // The next starts once tx_ready is back: the DLL drops it from the clock after a
  // TLP's first word to the clock after its last
  logic sending;
  src_e sel;
  logic half;  // the last word has one DW
  logic src_valid, src_last, src_take;

  // A user's Posted Request (MemWr) at the head while Bus Master Enable is 0
  // is dropped, word by word, not sent: with it clear the Function must not
  // issue Memory Requests (Base 2.1, 7.5.1.1; required). Dropping, not
  // holding, is our choice: held, it would hold every Completion behind it
  // (2.4.1, D2a: none passes it), and msi_doorbell's marker with them, so
  // BAR0 reads went unanswered until the host set Bus Master Enable again.
  // A Non-Posted one (the DMA's MRd) waits: it is not outstanding until sent
  // (2.8, dma_tags)
  logic drop_go;  // its first word is at the head: dropping from the next clock
  logic drop_take;
  assign drop_go   = ~dropping
                   & app_valid
                   & app_head.first
                   & app_head.req
                   & (app_head.fc_class == FC_P)
                   & ~bus_master_enable
                   & ~(sending & (sel == SRC_APP))
                   & ~(start & (cand == SRC_APP));
  // the words are taken from the next clock on, by a flop: the head (RAM, no
  // reset) does not decide its own pop
  assign drop_take = dropping & app_valid;

  assign start = ~sending & tx_ready & v_q & ok_q;
  assign src_valid = (sel == SRC_APP) ? app_valid : int_src.valid;
  assign src_last = (sel == SRC_APP) ? app_head.last : int_src.last;
  assign src_take = sending & src_valid;
  assign int_ready = src_take & (sel == SRC_INT);

  // SIM_RACE, simulation only: the bug of pci_eerie's TX arbiter, planted. It
  // took the user's beat on the source's ready alone, so in the clock its own
  // Completion (for a CfgRd) got the slot, a user's CplD starting then lost
  // its first beat, and the arbiter waited for ever. Here: the user's first
  // word popped when cpl_gen's TLP passes the gate; its head is then no first
  // word, which never goes, and no user TLP after it (5.sim, TX_RACE=1)
  logic  race_take;
  assign race_take    = SIM_RACE & start & (cand == SRC_INT) & app_go;
  assign app_tx_ready = (src_take & (sel == SRC_APP)) | drop_take | race_take;

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      dropping <= 1'b0;
    end
    else if (drop_take && app_head.last) begin
      dropping <= 1'b0;
    end
    else if (drop_go) begin
      dropping <= 1'b1;
    end
  end

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      sending <= 1'b0;
      sel     <= SRC_INT;
      half    <= 1'b0;
    end
    else if (start) begin
      sending <= 1'b1;
      sel     <= cand;
      half    <= (cand == SRC_APP) ? app_head.half : int_src.half;
    end
    else if (src_take && src_last) begin
      sending <= 1'b0;
    end
  end

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      tx      <= '0;
      tx_half <= 1'b0;
    end
    else if (src_take) begin
      tx.valid <= 1'b1;
      tx.first <= (sel == SRC_APP) ? app_head.first : int_src.first;
      tx.last  <= src_last;
      tx.data  <= (sel == SRC_APP) ? app_head.data : int_src.data;
      tx_half  <= src_last & half;
    end
    else begin
      tx      <= '0;
      tx_half <= 1'b0;
    end
  end

  // A user's MemRd is transmitted: the Requester's Completion Timeout timer
  // starts now (Base 2.8, "when the Request is transmitted"; required), not
  // while the TLP waits here, e.g. for Bus Master Enable. Its first word:
  // DW0 and DW1, whose Tag is the MRd's (2.2.6.2)
  logic [7:0] app_tag;  // hdr_dw01_t: DW1 in [63:32], its Tag in [15:8]
  assign      app_tag = app_head.data[47:40];

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      rd_sent <= 1'b0;
      rd_tag  <= '0;
    end
    else begin
      rd_sent <= src_take
              & (sel == SRC_APP)
              & app_head.first
              & app_head.req
              & (app_head.fc_class == FC_NP);
      rd_tag <= app_tag;
    end
  end

endmodule : tlp_tx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
