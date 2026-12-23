// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   mac_rx: the receive side of the MAC, symbol by symbol. It knows no states.
//
//   To the DLL: the whole word, descrambled, two PCLKs after it came in. The
//   DLL finds the packets itself (rx_framer).
//
//   To the LTSSM: the Ordered Sets, each with the fields that matter, and Idle
//   data.
//
//   Alignment: COM, and so everything else, can be at any symbol of a word
//   (phy_top ALIGN_COMMA_WORD 0).
//==========================================================================

module mac_rx
  import pipe_pkg::*;
  import mac_pkg::*;
(
    input  logic       clk,
    input  logic       rst_n,

    input  pipe_sym_t  pipe_rx,     // from the PHY: straight from the SerDes
    input  rx_status_e rx_status,
    input  logic       rx_valid,    // ... low: the word is undefined (PIPE RxValid)

    input  logic       descramble,  // the host has not turned scrambling off
    input  logic       pkt_en,      // packets may come

    output pipe_sym_t  rx,          // to the DLL: the word, descrambled
    output logic       rx_err,      // ... with a Receiver Error (mac_if)

    // to the LTSSM, pulses
    output rx_os_t     os,          // an Ordered Set, but SKP
    output logic       idle,        // eight symbols of Idle data in a row
    output logic       skp          // a SKP Ordered Set
);

  // ---- The word, and its COM, SKP and IDL symbols ----------------------------------
  pipe_sym_t sym;
  pipe_flags_t com, skps, idls;
  logic        err;

  // Plain vectors: Icarus takes no variable part-select of a struct member
  pipe_data_t  d;
  pipe_flags_t k;
  pipe_data_t  pipe_d;
  pipe_flags_t pipe_k;
  assign d      = sym.data;
  assign k      = sym.kcode;
  assign pipe_d = pipe_rx.data;
  assign pipe_k = pipe_rx.kcode;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sym  <= '0;
      com  <= '0;
      skps <= '0;
      idls <= '0;
      err  <= 1'b0;
    end
    else begin
      sym <= pipe_rx;
      // RxValid low: no symbol lock, or an elastic buffer error (pipe_top)
      err <= (rx_status == DECODE_ERR) | (rx_status == DISP_ERR) | ~rx_valid;
      for (int b = 0; b < DATA_BYTES; b++) begin
        com[b]  <= pipe_k[b] & (pipe_d[8*b+:8] == K_COM);
        skps[b] <= pipe_k[b] & (pipe_d[8*b+:8] == K_SKP);
        idls[b] <= pipe_k[b] & (pipe_d[8*b+:8] == K_IDL);
      end
    end
  end

  // ---- Descrambler (4.2.3) -----------------------------------------------------------
  // COM seeds the LFSR and SKP does not move it. SKPs follow a COM, so a SKP may
  // seed it too, and nothing is counted. Behind the last COM or SKP the key is a
  // constant for its distance; before the first, it comes from the LFSR
  lfsr_t       lfsr;
  lfsr_t       lfsr_next;
  pipe_data_t  key_lfsr;
  pipe_data_t  key;
  pipe_flags_t seed_at;  // COM or SKP
  pipe_data_t  plain;
  assign key_lfsr = scr_key(lfsr);
  assign seed_at  = com | skps;

  always_comb begin
    key       = key_lfsr;
    lfsr_next = scr_next(lfsr);
    for (int i = 0; i < DATA_BYTES; i++) begin  // seeds at symbol i: the later ones win
      if (seed_at[i]) begin
        for (int b = 0; b < DATA_BYTES; b++) begin
          if (b > i) begin
            key[8*b+:8] = SCR_SEED_KEY[8*((b+7-i)%8)+:8];
          end
        end
        lfsr_next = SCR_SEED_AFTER[DATA_BYTES-1-i];
      end
    end
    for (int b = 0; b < DATA_BYTES; b++) begin
      plain[8*b+:8] = d[8*b+:8] ^ ((descramble & ~k[b]) ? key[8*b+:8] : 8'h00);
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lfsr   <= SCR_SEED;
      rx     <= '0;
      rx_err <= 1'b0;
    end
    else begin
      lfsr     <= lfsr_next;
      rx.data  <= plain;
      rx.kcode <= k & {DATA_BYTES{pkt_en}};
      rx_err   <= err & pkt_en;
    end
  end

  // ---- Idle data: 00 (4.2.4.2) ---------------------------------------------------------
  // Eight in a row: a whole word, or the last t of one and the first 8 - t of
  // the next. No K symbol is 00, so the K flags are ignored
  localparam pipe_flags_t ALL = '1;
  pipe_data_t  rx_d;
  pipe_flags_t idle_sym;
  pipe_flags_t idle_prev;
  logic  eight;
  assign rx_d = rx.data;

  always_comb begin
    for (int b = 0; b < DATA_BYTES; b++) begin
      idle_sym[b] = (rx_d[8*b+:8] == 8'h00);
    end
    eight = &idle_sym;
    for (int t = 1; t < DATA_BYTES; t++) begin
      eight |= (&(idle_prev | ~(ALL << (DATA_BYTES - t)))) & (&(idle_sym | ~(ALL >> t)));
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      idle_prev <= '0;
      idle      <= 1'b0;
    end
    else begin
      idle_prev <= idle_sym;
      idle      <= eight;
    end
  end

  // ---- Ordered Sets --------------------------------------------------------------------
  // Not scrambled (4.2.3). Looked for in every state, L0 too. One starts at any
  // symbol p of a word. A TS has 16 symbols (Tables 4-2, 4-3):
  //
  //   word 0, from p on     COM, Link, Lane, N_FTS, rate, control
  //   word 1 and word 2     the last of those, and ten equal identifiers
  //                         (symbols 6 to 15)
  //
  // Nothing is aligned: the three fields that matter are picked one by one, each
  // identifier is compared with the one before, and symbol 8 (place p of word 1)
  // tells which one they are
  pipe_flags_t os0, os1, os2;  // p, one-hot, as words 0, 1 and 2 are here
  logic        [7:0] last_sym;  // the last symbol of the word before
  pipe_flags_t       same;  // the symbol equals the one before it
  logic              same_7;  // ... symbol 7 of the word before
  logic              skp_next;  // a SKP behind COM, both in word 0
  logic              is_skp;
  logic              idl_next;  // ... an IDL: an EIOS
  logic is_eios, eios_q;
  logic [7:0] id;
  logic is_ts1, is_ts2, is_inv;
  logic ids_1, ids_1q;  // the identifiers in word 1 (and 0, if p is 0) are equal
  logic ids_2;  // ... in word 2
  logic [7:0] link, lane;
  logic [3:0] ctrl;  // Training Control, bits 3:0 (Tables 4-2, 4-3)

  always_comb begin
    for (int b = 0; b < DATA_BYTES; b++) begin
      os0[b] = com[b] & ~(|(com >> (b + 1)));  // the last COM in the word: a TS goes on in the next
      same[b] = (d[8*b+:8] == ((b == 0) ? last_sym : d[8*((b+7)%8)+:8]));
    end

    id = '0;
    for (int p = 0; p < DATA_BYTES; p++) begin
      id |= d[8*p+:8] & {8{os1[p]}};
    end
    is_skp  = skp_next | (os1[7] & skps[0]);
    is_eios = idl_next | (os1[7] & idls[0]);

    // symbol 7 to 15, each against the one before: 8 + b in word 1, 16 + b in word 2
    ids_1   = ~os1[0] | same_7;
    ids_2   = 1'b1;
    for (int b = 0; b < DATA_BYTES; b++) begin
      ids_1 &= same[b] | ~(|(os1 & ~(ALL << (b + 2))));  // p <= b + 1
      ids_2 &= same[b] | ~(|(os2 & (ALL << (b + 1))));  // p > b
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      os1      <= '0;
      os2      <= '0;
      last_sym <= '0;
      same_7   <= 1'b0;
      skp_next <= 1'b0;
      idl_next <= 1'b0;
      eios_q   <= 1'b0;
      ids_1q   <= 1'b0;
      is_ts1   <= 1'b0;
      is_ts2   <= 1'b0;
      is_inv   <= 1'b0;
      link     <= '0;
      lane     <= '0;
      ctrl     <= '0;
      skp      <= 1'b0;
      os       <= '0;
    end
    else begin
      last_sym <= d[63:56];
      same_7   <= same[7];
      skp_next <= |(os0[6:0] & skps[7:1]);
      idl_next <= |(os0[6:0] & idls[7:1]);

      // word 0: the fields that are in it; word 1: those that are not
      if (|com) begin
        link <= '0;
        lane <= '0;
        ctrl <= '0;
        for (int p = 0; p < DATA_BYTES; p++) begin
          if (os0[p]) begin
            link <= (p + 1 < 8) ? d[8*((p+1)%8)+:8] : '0;
            lane <= (p + 2 < 8) ? d[8*((p+2)%8)+:8] : '0;
            ctrl <= (p + 5 < 8) ? d[8*((p+5)%8)+:4] : '0;
          end
        end
      end
      else begin
        for (int p = 0; p < DATA_BYTES; p++) begin
          if (os1[p]) begin
            if (p + 1 >= 8) begin
              link <= d[8*((p+1)%8)+:8];
            end
            if (p + 2 >= 8) begin
              lane <= d[8*((p+2)%8)+:8];
            end
            if (p + 5 >= 8) begin
              ctrl <= d[8*((p+5)%8)+:4];
            end
          end
        end
      end

      os1          <= os0;
      os2          <= is_skp ? '0 : os1;
      skp          <= is_skp;
      eios_q       <= is_eios;
      ids_1q       <= ids_1;
      is_ts1       <= (id == TS1_ID);
      is_ts2       <= (id == TS2_ID);
      is_inv       <= (id == TS1_ID_INV) | (id == TS2_ID_INV);

      os.valid     <= |os2;
      os.eios      <= (|os2) & eios_q;
      os.ts1       <= (|os2) & ids_1q & ids_2 & is_ts1;
      os.ts2       <= (|os2) & ids_1q & ids_2 & is_ts2;
      os.inv       <= (|os2) & ids_1q & ids_2 & is_inv;
      os.link      <= link;
      os.lane      <= lane;
      os.hot_reset <= ctrl[CTRL_HOT_RST];
      os.dis_link  <= ctrl[CTRL_DIS_LNK];
      os.dis_scr   <= ctrl[CTRL_DIS_SCR];
    end
  end

endmodule : mac_rx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
