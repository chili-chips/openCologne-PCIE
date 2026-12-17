// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_frame_src: walks a frame of the DMA test word by word, and works out
//   its pixels, 4 a word (dma_frame_pkg). The generator sends what it
//   gives; the checker compares with it.
//
//   Position: pos and widx say which word is due; next moves on. After the
//   trailer, seq counts on and k steps (dma_frame_pkg steps).
//
//   Per frame: at word 1, the slide (dx, dy, inverted) comes from k, and
//   the motion from seq. Across, it moves a word a step, so a word's 4
//   source pixels lie side by side: one source word counter, wrapped at the
//   width, no divider. Once a row, the scenes' row values (row_of) and the
//   logos' rows are registered; the overlay's glyph row a word ahead.
//
//   Logos: their ROM answers a clock later. So pix leaves them out, and
//   logo says where to read; dma_frame_pkg logo_word puts them in.
//
//   The checker steers it: ld_seq takes a frame's seq from its header,
//   ld_k its k after a resync, rehunt drops back to a header.
//==========================================================================

module dma_frame_src
  import dma_frame_pkg::*;
(
    input  logic             clk,
    input  logic             rst_n,
    input  cfg_t             cfg,
    input  logic             start,      // seq 0, k 0, at the first header
    input  logic             next,       // the word at pos is done
    input  logic             ld_seq,     // with next at P_HDR0: this frame's seq is seq_in
    input  logic     [ 31:0] seq_in,
    input  logic             ld_k,       // with next at P_HDR1: its k is k_in
    input  slide_t           k_in,
    input  logic             rehunt,     // back to P_HDR0, seq and k kept
    input  logic     [255:0] text,       // the overlay's 32 characters, used from P_PIX on
    output fpos_e            pos,
    output logic     [ 31:0] seq,
    output slide_t           k,
    output logic     [ 23:0] widx,       // the word's place in its frame
    output logic     [  1:0] tidx,       // at P_TXT: which text word
    output logic             pix_first,  // at P_PIX: the first pixel word ...
    output logic             pix_last,   // ... the last
    output fword_t           pix,        // the pixels at P_PIX, without the logos
    output logo_rd_t         logo        // ... and where the logos' ROM covers them
);

  // ---- Where in the frame ---------------------------------------------------------

  logic   [9:0] col;  // pixel word in the row
  coord_t       row;
  logic   [9:0] cols_m1;  // the row's last pixel word
  logic         row_end;

  assign cols_m1   = cfg.w[11:2] - 10'd1;
  assign pix_first = (row == '0) & (col == '0);
  assign pix_last  = (row == cfg.h - 12'd1) & (col == cols_m1);
  assign row_end   = (col == cols_m1);

  // ---- The slide of this frame, from k ----------------------------------------------
  // Across in steps of a word: each word's 4 source pixels lie side by side

  slide_t       k_eff;  // k as word 1 sets it
  logic         in_x;  // the second half: across, inverted
  logic   [9:0] dx4;  // words across
  coord_t       dy;
  logic   [9:0] sx4_0;  // the source word at a row's start
  coord_t       sy0;

  always_comb begin
    k_eff = ld_k ? k_in : k;
    in_x  = (k_eff >= {1'b0, cfg.h});
    dx4   = in_x ? 10'(k_eff - {1'b0, cfg.h}) : '0;
    dy    = in_x ? '0 : 12'(k_eff);
    sx4_0 = (dx4 == '0) ? '0 : cfg.w[11:2] - dx4;
    sy0   = (dy == '0) ? '0 : cfg.h - dy;
  end

  // ---- State --------------------------------------------------------------------

  logic   [ 9:0] sx4;  // the source word
  logic   [ 9:0] sx4_r;  // ... at a row's start
  coord_t        sy;  // the source row
  coord_t        sy_n;  // ... the next
  logic          inv;
  anim_t         an;
  scene_e        sc;
  logic   [31:0] t;  // the motion's step: seq >> pace
  row_t          rv;  // what the row gives the scenes
  logic   [ 4:0] lv;  // the logos that cross the row
  logic   [ 5:0] lr                                                 [FT_LOGO_N];  // ... their row
  logic   [ 4:0] lh;  // the logos that cover the word
  logic   [ 4:0] lu                                                 [FT_LOGO_N];  // ... their word
  logic   [ 4:0] gq;  // the overlay: the glyph's row over this word

  assign t    = seq >> cfg.pace;
  assign sy_n = (sy + 12'd1 == cfg.h) ? '0 : sy + 12'd1;

  // ---- Once a row: the scenes' row ------------------------------------------------------
  // For the first row during the text words, then for the next at each row's end

  logic   ld_row;
  coord_t r_sy;

  assign ld_row = next & ((pos == P_TXT) | ((pos == P_PIX) & row_end));
  assign r_sy   = (pos == P_TXT) ? sy : sy_n;

  // ---- The overlay's glyph row, a word ahead: the next word's character -------------

  logic   [ 9:0] g_col;
  coord_t        g_row;
  logic   [ 7:0] g_ch;
  logic   [34:0] g_glyph;
  logic   [ 4:0] g_bits;

  always_comb begin
    g_col   = row_end ? '0 : col + 10'd1;
    g_row   = row_end ? row + 12'd1 : row;
    g_ch    = text[{g_col[5:1], 3'b000}+:8];
    g_glyph = font(glyph_of(g_ch));
    g_bits  = '0;
    for (int r = 1; r <= 7; r++) begin
      if (g_row == 12'(r)) begin
        g_bits = g_glyph[34-5*(r-1)-:5];
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pos   <= P_HDR0;
      seq   <= '0;
      k     <= '0;
      widx  <= '0;
      tidx  <= '0;
      col   <= '0;
      row   <= '0;
      sy    <= '0;
      sx4   <= '0;
      sx4_r <= '0;
      inv   <= 1'b0;
      an    <= '0;
      sc    <= SC_BARS;
      rv    <= '0;
      lv    <= '0;
      lh    <= '0;
      gq    <= '0;
      for (int i = 0; i < FT_LOGO_N; i++) begin
        lr[i] <= '0;
        lu[i] <= '0;
      end
    end
    else if (start) begin
      pos  <= P_HDR0;
      seq  <= '0;
      k    <= '0;
      widx <= '0;
    end
    else if (rehunt) begin
      pos  <= P_HDR0;
      widx <= '0;
    end
    else if (next) begin
      widx <= widx + 24'd1;
      if (ld_row) begin
        rv <= row_of(an, r_sy);
      end
      // the logos, counted along: in from their corner, out after 48 rows, 32 words
      for (int i = 0; i < FT_LOGO_N; i++) begin
        if (pos == P_TXT) begin  // row 0, word 0
          lv[i] <= (an.logo_y[i] == '0);
          lr[i] <= '0;
          lh[i] <= (an.logo_x[i][11:2] == '0);
          lu[i] <= '0;
        end
        else if (pos == P_PIX) begin
          if (row_end) begin
            if (lv[i]) begin
              lv[i] <= (lr[i] != 6'(FT_LOGO_H - 1));
              lr[i] <= lr[i] + 6'd1;
            end
            else if (row + 12'd1 == an.logo_y[i]) begin
              lv[i] <= 1'b1;
              lr[i] <= '0;
            end
            lh[i] <= (an.logo_x[i][11:2] == '0);
            lu[i] <= '0;
          end
          else if (lh[i]) begin
            lh[i] <= (lu[i] != 5'(FT_LOGO_W / 4 - 1));
            lu[i] <= lu[i] + 5'd1;
          end
          else if (g_col == an.logo_x[i][11:2]) begin
            lh[i] <= 1'b1;
            lu[i] <= '0;
          end
        end
      end
      unique case (pos)
        P_HDR0: begin
          if (ld_seq) begin
            seq <= seq_in;
          end
          pos <= P_HDR1;
        end
        P_HDR1: begin  // the frame's slide and motion
          k     <= k_eff;
          inv   <= in_x;
          an    <= anim(t[8:0]);
          sc    <= scene_of(cfg, seq);
          sy    <= sy0;
          sx4   <= sx4_0;
          sx4_r <= sx4_0;
          tidx  <= '0;
          pos   <= P_TXT;
        end
        P_TXT: begin
          tidx <= tidx + 2'd1;
          col  <= '0;
          row  <= '0;
          gq   <= '0;  // row 0 of the overlay is blank
          if (tidx == 2'd3) begin
            pos <= P_PIX;
          end
        end
        P_PIX: begin
          gq <= g_bits;
          if (row_end) begin
            col <= '0;
            row <= row + 12'd1;
            sx4 <= sx4_r;
            sy  <= sy_n;
            if (row == cfg.h - 12'd1) begin
              pos <= P_TRL;
            end
          end
          else begin
            col <= col + 10'd1;
            sx4 <= (sx4 + 10'd1 == cfg.w[11:2]) ? '0 : sx4 + 10'd1;
          end
        end
        default: begin  // P_TRL
          widx <= '0;
          seq  <= seq + 32'd1;
          if (steps(cfg, seq)) begin
            k <= (k + 13'd1 == k_n(cfg)) ? '0 : k + 13'd1;
          end
          pos <= P_HDR0;
        end
      endcase
    end
  end

  // ---- The pixels: the overlay, else the scene; inverted in the second half ---------

  logic         ovl;  // this word is in the overlay
  logic   [2:0] px;  // a pixel's place in its 8-pixel character cell
  coord_t       sx0;  // the word's first source pixel
  logic   [7:0] e0;  // the ball: sx0 - its left edge
  logic   [9:0] w0;  // the pipes: sx0 moved

  always_comb begin
    ovl = cfg.overlay & (row < 12'(OVL_ROWS)) & (col < 10'(OVL_COLS));
    sx0 = {sx4, 2'b00};
    e0  = sx0[7:0] - rv.ball_lo;
    w0  = sx0[9:0] + an.pipe_off;
    for (int i = 0; i < 4; i++) begin
      px = {col[0], 2'(i)};
      if (ovl) begin
        pix.pix[i] = ((px < 3'd5) & gq[3'd4-px]) ? C_WHITE : C_BLACK;
      end
      else begin
        pix.pix[i] = scene_pix(sc, rv, sx0, 2'(i), sy, e0, w0);
      end
      pix.pix[i] = pix.pix[i] ^ {16{inv}};
    end
  end

  // ---- The logos over the scene, below the overlay; logo 0 on top --------------------

  always_comb begin
    logo     = '0;
    logo.inv = inv;
    for (int i = FT_LOGO_N - 1; i >= 0; i--) begin
      if (lv[i] & lh[i]) begin
        logo.hit  = cfg.logos & (sc == SC_LOGOS) & ~ovl;
        logo.id   = 3'(i);
        logo.addr = 13'(i * FT_LOGO_BYTES) + {2'd0, lr[i], lu[i]};
      end
    end
  end

endmodule : dma_frame_src

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
