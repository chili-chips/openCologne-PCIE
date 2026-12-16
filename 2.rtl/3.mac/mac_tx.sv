// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   mac_tx: the transmit side of the MAC. One word a PCLK: the DLL's packets, a
//   TS1 or TS2, Idle data, or a SKP Ordered Set when one is due (PCIe 2.1, 4.2.7.1),
//   scrambled (4.2.3). What goes is the LTSSM's choice; a TS that has begun is
//   completed, whatever comes.
//==========================================================================

module mac_tx
  import pipe_pkg::*;
  import mac_pkg::*;
(
    input logic clk,
    input logic rst_n,

    // from the LTSSM
    input tx_sel_e sel,     // what to send
    input ts_num_t num,     // Link and Lane number, for the TSs
    input logic    dis_scr, // scrambling is off, and our TSs say so

    input pipe_sym_t   tx,       // from the DLL
    input logic        tx_free,  // ... a word with no packet in it
    input pipe_flags_t tx_bad,   // ... its symbols to send as invalid codes (error injection)

    output pipe_sym_t pipe_tx,  // to the PHY
    output pipe_flags_t pipe_tx_bad,  // ... and those of tx_bad, with its word
    output logic sent,  // to the LTSSM: a TS is complete, or a word of Idle data went out
    output logic eios_sent,  // ... a word of two EIOS went out
    output logic skp_due  // to the DLL: a SKP Ordered Set needs a word with no packet in it
);

  // A SKP Ordered Set is due every 1180 to 1538 symbols (4.2.7.1). It goes
  // between two Ordered Sets or packets. The longest one is far shorter than
  // the interval, so there is never a second one waiting
  localparam int SKP_WORDS = (SKP_INTERVAL + DATA_BYTES - 1) / DATA_BYTES;
  localparam int SKP_W = $clog2(SKP_WORDS);
  localparam logic [DATA_WIDTH/2-1:0] SKP_OS = {K_SKP, K_SKP, K_SKP, K_COM};
  localparam logic [DATA_WIDTH/2-1:0] EIOS = {K_IDL, K_IDL, K_IDL, K_COM};  // 4.2.4.2

  logic [SKP_W-1:0] skp_cnt;
  logic             skp_now;
  logic             second;  // the second word of a TS goes next
  logic             ts2;  // ... it is a TS2

  assign skp_now = skp_due & ~second & (tx_free | (sel != TX_DATA));

  // ---- The word before the scrambler ---------------------------------------------------
  ts_word0_t  ts;
  pipe_data_t ids;
  always_comb begin
    ids = {DATA_BYTES{TS1_ID}};
    if (second ? ts2 : (sel == TX_TS2)) begin
      ids = {DATA_BYTES{TS2_ID}};
    end
    ts                    = '0;
    ts.id                 = ids[15:0];
    ts.ctrl[CTRL_HOT_RST] = num.hot_reset;
    ts.ctrl[CTRL_DIS_LNK] = num.dis_link;
    ts.ctrl[CTRL_DIS_SCR] = dis_scr;
    ts.rate               = TS_RATE_2G5;
    ts.lane               = num.lane;
    ts.link               = num.link;
    ts.com                = K_COM;
  end

  // ---- Scrambler (4.2.3): data symbols, but for those of a TS ---------------------------
  // Every word is one of a few, so what it does to the LFSR is a constant, or
  // eight symbols on
  lfsr_t             lfsr;
  pipe_data_t        key;
  logic [31:0] key_seed;  // behind a SKP Ordered Set
  assign       key      = dis_scr ? '0 : scr_key(lfsr);
  assign       key_seed = dis_scr ? '0 : SCR_SEED_KEY[31:0];

  // Plain vectors: Icarus takes no variable part-select of a struct member
  pipe_data_t  tx_d;
  pipe_flags_t tx_k;
  pipe_data_t  tx_key;  // none for the K symbols
  assign tx_d = tx.data;
  assign tx_k = tx.kcode;
  always_comb begin
    for (int b = 0; b < DATA_BYTES; b++) begin
      tx_key[8*b+:8] = tx_k[b] ? 8'h00 : key[8*b+:8];
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pipe_tx     <= '0;
      pipe_tx_bad <= '0;
      lfsr        <= SCR_SEED;
      second      <= 1'b0;
      ts2         <= 1'b0;
      sent        <= 1'b0;
      eios_sent   <= 1'b0;
    end
    else begin
      second        <= 1'b0;
      sent          <= 1'b0;
      eios_sent     <= 1'b0;
      lfsr          <= scr_next(lfsr);
      pipe_tx.kcode <= '0;
      pipe_tx_bad   <= '0;
      if (second) begin
        pipe_tx.data <= ids;
        sent         <= 1'b1;
      end
      else if (skp_now) begin
        pipe_tx.kcode <= 8'h0F;
        pipe_tx.data  <= {key_seed, SKP_OS};  // ... and Idle data
        lfsr          <= SCR_SEED_AFTER[4];
        if (sel != TX_DATA) begin  // only Ordered Sets may go (#7): two of them
          pipe_tx.kcode <= 8'hFF;
          pipe_tx.data  <= {SKP_OS, SKP_OS};
          lfsr          <= SCR_SEED;
        end
      end
      else if ((sel == TX_TS1) || (sel == TX_TS2)) begin
        pipe_tx.kcode <= {5'b0, num.lane_pad, num.link_pad, 1'b1};
        pipe_tx.data  <= ts;
        lfsr          <= SCR_SEED_AFTER[7];
        second        <= 1'b1;
        ts2           <= (sel == TX_TS2);
      end
      else if (sel == TX_DATA) begin
        pipe_tx.kcode <= tx_k;
        pipe_tx.data  <= tx_d ^ tx_key;
        pipe_tx_bad   <= tx_bad;
      end
      else if (sel == TX_EIOS) begin  // not scrambled; COM sets the LFSR (4.2.3)
        pipe_tx.kcode <= 8'hFF;
        pipe_tx.data  <= {EIOS, EIOS};
        lfsr          <= SCR_SEED;
        eios_sent     <= 1'b1;
      end
      else begin
        pipe_tx.data <= key;  // Idle data: 00
        sent         <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      skp_cnt <= '0;
      skp_due <= 1'b0;
    end
    else begin
      skp_cnt <= (skp_cnt == SKP_W'(SKP_WORDS - 1)) ? '0 : skp_cnt + 1'b1;
      skp_due <= (skp_cnt == SKP_W'(SKP_WORDS - 1)) | (skp_due & ~skp_now);
    end
  end

endmodule : mac_tx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
