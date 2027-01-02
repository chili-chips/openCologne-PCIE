// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_frame_pkg: the DMA test's frames (top_pkg PLUS_DMA_TEST). Its
//   reference is 6.test/1.sw/host/dma_frame.h: the frame layout, the scenes,
//   the slide, the overlay. This package matches it bit for bit.
//
//   Idea and first seed: Goran Mahovlic (Intergalaktik), PLUS_DMA_FRAMESRC:
//   a frame source in front of the DMA Writer, checked on the host. The
//   scenes follow eduBOS5's HDMI labs (02.HDMI123, BSD-3): the test
//   pattern, the bouncing ball, the bird in constant flight.
//
//   Every pixel is a function of the frame's header and x, y. So the
//   generator and the checker work it out; no picture is stored, but for
//   the five logos (dma_frame_rom, top_pkg DMA_TEST_LOGOS).
//
//   For Icarus (5.sim README): a struct member with a variable index is
//   copied to a local first (iverilog#1895), and ?: between enum values is
//   an if (iverilog#1048).
//==========================================================================

package dma_frame_pkg;

  import tl_pkg::*;  // link_cnt_t
  import dma_frame_logo_pkg::*;  // the logos, made by make-logos.py

  // Version 2: the buffer words, the time word, the first-error record
  localparam logic [31:0] FT_ID      = 32'h4654_0002;  // the bank's first register, [7:0] version
  localparam logic [31:0] FT_MAGIC   = 32'h4650_434F;  // "OCPF" in host memory
  localparam logic [31:0] FT_BMAGIC  = 32'h4250_434F;  // "OCPB": a buffer word
  localparam logic [ 2:0] FT_VERSION = 3'd2;
  localparam int          FT_US_CLKS = 125;            // PCLK 31.25 MHz: 125 clocks are 4 us

  typedef logic [11:0] coord_t;  // a pixel position or size, 0 .. 4095

  // the logo ROM (dma_frame_rom): a byte address, a byte
  typedef logic [12:0] rom_addr_t;

  typedef logic [7:0] rom_byte_t;

  typedef logic [12:0] slide_t;  // k, the step's place in the slide: 0 .. H + W / 4 - 1

  typedef enum logic [2:0] {
    SC_BARS  = 3'd0,  // colour bars, grey ramp, tartan
    SC_FOCUS = 3'd1,  // lines and checkerboards
    SC_BALL  = 3'd2,  // a bouncing ball
    SC_BIRD  = 3'd3,  // a bird in constant flight
    SC_LOGOS = 3'd4   // five logos bouncing (DMA_TEST_LOGOS); 5-7 too
  } scene_e;

  typedef enum logic [2:0] {
    F_OFF   = 3'd0,
    F_PIX   = 3'd1,  // one bit of the first pixel word flipped: bit 13 * seq mod 64
    F_MAGIC = 3'd2,  // bit 0 of the magic flipped
    F_SEQ   = 3'd3,  // a sequence number skipped
    F_GEOM  = 3'd4,  // bit 0 of k in word 1 flipped
    F_SUM   = 3'd5,  // bit 0 of the trailer flipped
    F_DROP  = 3'd6,  // the last pixel word left out
    F_DUP   = 3'd7   // the first pixel word sent twice
  } fault_e;

  typedef enum logic [2:0] {
    P_HDR0 = 3'd0,  // word 0: magic, sequence number
    P_HDR1 = 3'd1,  // word 1: the settings, k
    P_TXT  = 3'd2,  // words 3-6: the overlay's text
    P_PIX  = 3'd3,  // the pixel words
    P_TRL  = 3'd4,  // the trailer
    P_TIM  = 3'd5   // word 2: the sender's time
  } fpos_e;

  // The first error's kind (chk_rec_t)
  typedef enum logic [2:0] {
    E_NONE = 3'd0,
    E_SYNC = 3'd1,
    E_SEQ  = 3'd2,
    E_GEOM = 3'd3,
    E_PIX  = 3'd4,
    E_SUM  = 3'd5,
    E_BSEQ = 3'd6   // a buffer word wrong
  } err_e;

  // The settings (registers ctrl and size)
  typedef struct packed {
    coord_t     w;        // [36:25] a multiple of 4
    coord_t     h;        // [24:13]
    scene_e     scene;    // [12:10]
    logic       overlay;  // [9]
    logic [2:0] pace;     // [8:6]  k and the motion step every 2^pace frames
    logic [4:0] demo;     // [5:1]  scenes in turn, 2^demo frames each; 0: off
    logic       logos;    // [0]    the logos are built in (top_pkg DMA_TEST_LOGOS)
  } cfg_t;

  // ---- The frame's words, first byte in [7:0] ------------------------------------

  typedef struct packed {
    logic [31:0] seq;    // [63:32]
    logic [31:0] magic;  // [31:0]
  } hdr0_t;

  typedef struct packed {
    logic [2:0]  version;  // [63:61]
    logic        logos;    // [60]
    logic [4:0]  demo;     // [59:55]
    logic [2:0]  pace;     // [54:52]
    logic        overlay;  // [51]
    scene_e      scene;    // [50:48]
    logic [15:0] k;        // [47:32]
    logic [15:0] h;        // [31:16]
    logic [15:0] w;        // [15:0]
  } hdr1_t;

  typedef struct packed {
    logic [31:0] rsvd;  // [63:32] 0
    logic [31:0] us;    // [31:0] the sender's microseconds at the frame's start
  } hdr2_t;

  typedef struct packed {
    logic [31:0] s2;  // [63:32]
    logic [31:0] s1;  // [31:0]
  } trl_t;

  // Word 0 of each DMA buffer, with ctrl bufw: the buffer's number from 0
  typedef struct packed {
    logic [31:0] bseq;   // [63:32]
    logic [31:0] magic;  // [31:0] FT_BMAGIC
  } bufw_t;

  typedef union packed {
    hdr0_t            h0;   // [63:0]
    hdr1_t            h1;   // [63:0]
    hdr2_t            h2;   // [63:0]
    trl_t             t;    // [63:0]
    bufw_t            b;    // [63:0]
    logic [7:0][7:0]  txt;  // [63:0] 8 characters, the first in [0]
    logic [3:0][15:0] pix;  // [63:0] 4 pixels, RGB565, the first in [0]
  } fword_t;

  // The scene of frame seq. Demo mode: 8 turns of 2^demo frames, the logos
  // every other turn: bars, logos, focus, logos, ball, logos, bird, logos
  function automatic scene_e scene_of(input cfg_t c, input logic [31:0] seq);
    logic   [2:0] turn;
    scene_e       sc;
    turn = 3'(seq >> c.demo);
    if (c.demo == '0) begin
      sc = c.scene;
    end
    else if (turn[0]) begin
      sc = SC_LOGOS;
    end
    else begin
      sc = scene_e'({1'b0, turn[2:1]});
    end
    if (sc > SC_LOGOS) begin
      sc = SC_LOGOS;
    end
    return sc;
  endfunction

  // k steps after a frame whose seq has its low 'pace' bits all ones
  function automatic logic steps(input cfg_t c, input logic [31:0] seq);
    logic [6:0] m;
    m = 7'((8'd1 << c.pace) - 8'd1);
    return (seq[6:0] & m) == m;
  endfunction

  // The slide's steps: H rows down, then W / 4 words across
  function automatic slide_t k_n(input cfg_t c);
    return slide_t'(c.h) + slide_t'(c.w[11:2]);
  endfunction

  function automatic hdr1_t hdr1(input cfg_t c, input scene_e sc, input slide_t k);
    return
    '{
        version: FT_VERSION,
        logos: c.logos,
        demo: c.demo,
        pace: c.pace,
        overlay: c.overlay,
        scene: sc,
        k: 16'(k),
        h: 16'(c.h),
        w: 16'(c.w)
    }
    ;
  endfunction

  // ---- What moves: once a frame, from the step t = seq >> pace ------------------------

  typedef struct packed {
    logic [7:0]   ball_cx;   // [153:146] a triangle over 512 steps
    logic [6:0]   ball_cy;   // [145:139] ... over 256
    logic [6:0]   bird_by;   // [138:132] the bird's top row: 40 .. 103, over 128
    logic [1:0]   wing;      // [131:130] a phase every 4 steps
    logic [9:0]   pipe_off;  // [129:120] 4 pixels a step
    coord_t [4:0] logo_x;    // [119:60] the logos' corners: x a multiple of 4, 0 .. 188
    coord_t [4:0] logo_y;    // [59:0]  0 .. 189
  } anim_t;

  function automatic logic [5:0] tri64(input logic [6:0] u);  // 0 .. 63 and back, over 128
    return u[6] ? ~u[5:0] : u[5:0];
  endfunction

  function automatic anim_t anim(input logic [8:0] t);
    logic   [8:0] t1;
    logic   [7:0] t2;
    logic   [5:0] tx;  // the logos' bounce
    logic   [5:0] ty;
    coord_t [4:0] lx;  // logo_x: iverilog#1895
    coord_t [4:0] ly;  // logo_y: iverilog#1895
    anim_t        a;
    t1         = t + {t[7:0], 1'b0};  // 3t
    t2         = {t[6:0], 1'b0};  // 2t
    a.ball_cx  = t1[8] ? ~t1[7:0] : t1[7:0];
    a.ball_cy  = t2[7] ? ~t2[6:0] : t2[6:0];
    a.bird_by  = 7'd40 + {1'b0, t[6] ? ~t[5:0] : t[5:0]};
    a.wing     = t[3:2];
    a.pipe_off = {t[7:0], 2'b00};
    for (int i = 0; i < 5; i++) begin  // each its own phase, x and y at different speeds
      tx    = tri64(t[6:0] + 7'(26 * i));
      ty    = tri64({t[5:0], 1'b0} + 7'(51 * i));
      lx[i] = 12'(3 * tx) & 12'hFFC;  // 0 .. 188
      ly[i] = 12'(3 * ty);  // 0 .. 189
    end
    a.logo_x = lx;
    a.logo_y = ly;
    return a;
  endfunction

  // ---- Colours, RGB565 ------------------------------------------------------------

  localparam logic [15:0] C_WHITE    = 16'hFFFF;
  localparam logic [15:0] C_BLACK    = 16'h0000;
  localparam logic [15:0] C_SKY_DARK = 16'h2104;  // 21 21 21, eduBOS5 lab 2
  localparam logic [15:0] C_YELLOW   = 16'hFE85;  // FF D1 28, the ball
  localparam logic [15:0] C_GREEN    = 16'h5445;  // 55 8B 2F, ground and pipes
  localparam logic [15:0] C_SKY_BLUE = 16'h4E19;  // 4E C0 CA
  localparam logic [15:0] C_ORANGE   = 16'hF406;  // F0 80 30, the beak

  function automatic logic [15:0] rgb(
      input logic [7:0] r,
      input logic [7:0] g,
      input logic [7:0] b
  );
    return {r[7:3], g[7:2], b[7:3]};
  endfunction

  // Half widths of the discs, row d from the centre: floor(sqrt(R^2 - d^2))
  function automatic logic [4:0] hw16(input logic [4:0] d);
    unique case (d)
      5'd0:                         return 5'd16;
      5'd1, 5'd2, 5'd3, 5'd4, 5'd5: return 5'd15;
      5'd6, 5'd7:                   return 5'd14;
      5'd8, 5'd9:                   return 5'd13;
      5'd10:                        return 5'd12;
      5'd11:                        return 5'd11;
      5'd12:                        return 5'd10;
      5'd13:                        return 5'd9;
      5'd14:                        return 5'd7;
      5'd15:                        return 5'd5;
      default:                      return 5'd0;
    endcase
  endfunction

  // ---- The scenes -------------------------------------------------------------------

  // Bars, after eduBOS5's hdmi_test_pattern: a white cross at x 0 and y 0,
  // then bands of 64 rows: colour bars 32 wide, a grey ramp, a tartan
  function automatic logic [15:0] bars(input coord_t sx, input coord_t sy);
    logic [2:0] bar;
    bar = sx[7:5];
    if ((sx == '0) || (sy == '0)) begin
      return C_WHITE;
    end
    if (!sy[6]) begin
      return {{5{~bar[1]}}, {6{~bar[2]}}, {5{~bar[0]}}};
    end
    if (!sy[5]) begin
      return rgb(sx[7:0], sx[7:0], sx[7:0]);
    end
    return rgb(
        {
          sy[5], sx[5], sy[5], sx[5], 4'h4
        },
        {
          sy[6], sx[3], sy[6], sx[3], 4'h3
        },
        {
          sx[7], sy[1], sx[7], sy[1], 4'h2
        }
    );
  endfunction

  // Focus chart, tiles of 128 x 64: vertical lines, horizontal lines, a
  // 1-pixel checkerboard, checkers of 1 to 8 pixels by the row band
  function automatic logic [15:0] focus(input coord_t sx, input coord_t sy);
    logic [7:0] d;
    logic       on;
    d = sx[7:0] ^ sy[7:0];
    unique case ({
      sy[6], sx[7]
    })
      2'd0:    on = sx[0];
      2'd1:    on = sy[0];
      2'd2:    on = d[0];
      default: on = d[{1'b0, sy[5:4]}];
    endcase
    return on ? C_WHITE : C_BLACK;
  endfunction

  // A ball bouncing in tiles of 256 x 128, radius 16, ground from row 120.
  // dx, dy wrap in the tile, as the ball does. |dx| <= hw is worked out as
  // (sx - (cx - hw)) mod 256 <= 2 hw: the row gives cx - hw and 2 hw
  //
  // A bird in constant flight (eduBOS5 lab 6), no user input: a 16 x 12
  // sprite at x 64 (dma_frame.h draws it), 4 wing phases; it bobs, and
  // pipes 128 apart scroll past, each with a gap of 72
  //
  // What depends on the row only, worked out once a row:
  typedef struct packed {
    logic        ball_in;   // [56]   the ball crosses this row
    logic [7:0]  ball_lo;   // [55:48] its left edge here, cx - hw
    logic [5:0]  ball_w2;   // [47:42] 2 hw
    logic        ground;    // [41]
    logic        bird_in;   // [40]   the bird crosses this row
    logic [31:0] bird_spr;  // [39:8] its sprite's row, 2 bits a pixel
    logic [7:0]  pipe_out;  // [7:0]  gap j: this row outside it
  } row_t;

  function automatic logic [31:0] bird_row(input logic [1:0] wing, input logic [3:0] r);
    logic [1:0] ph;
    ph = (wing == 2'd3) ? 2'd1 : wing;  // up, middle, down, middle
    unique case ({
      ph, r
    })
      {2'd0, 4'd1} : return 32'h00555AA8;
      {2'd0, 4'd2} : return 32'h01696AAA;
      {2'd0, 4'd3} : return 32'h01695AA9;
      {2'd1, 4'd4} : return 32'h01555AA9;
      {2'd1, 4'd5} : return 32'hFF556AAA;
      {2'd1, 4'd6} : return 32'h3F555AA9;
      {2'd2, 4'd7} : return 32'h0F555AA9;
      {2'd2, 4'd8} : return 32'h00556AAA;
      {2'd2, 4'd9} : return 32'h00555AA8;
      default: begin  // the body, no wing
        unique case (r)
          4'd0, 4'd10: return 32'h00055500;
          4'd1, 4'd9:  return 32'h00555550;
          4'd2:        return 32'h01695554;
          4'd3:        return 32'h01695555;
          4'd4:        return 32'h01555555;
          4'd5:        return 32'hFF555555;
          4'd6:        return 32'h3F555555;
          4'd7:        return 32'h0F555555;
          4'd8:        return 32'h00555554;
          default:     return 32'h00000000;
        endcase
      end
    endcase
  endfunction

  function automatic row_t row_of(input anim_t a, input coord_t sy);
    logic   [8:0] q;  // gap j spans rows 24 + 8 q, q = g .. g + 8, g = j ^ j >> 1
    logic   [8:0] g;
    logic   [6:0] dy;
    logic   [6:0] ady;
    logic   [4:0] hw;
    coord_t       br;  // the row in the bird's sprite
    logic   [7:0] po;  // pipe_out: iverilog#1895
    row_t         r;
    dy         = sy[6:0] - a.ball_cy;
    ady        = dy[6] ? -dy : dy;
    hw         = hw16(ady[4:0]);
    r.ball_in  = (ady <= 7'd16);
    r.ball_lo  = a.ball_cx - {3'd0, hw};
    r.ball_w2  = {hw, 1'b0};
    r.ground   = (sy[6:0] >= 7'd120);
    br         = sy - {5'd0, a.bird_by};
    r.bird_in  = (br < 12'd12);
    r.bird_spr = bird_row(a.wing, br[3:0]);
    q          = 9'((sy - 12'd24) >> 3);
    for (int j = 0; j < 8; j++) begin
      g     = 9'(j ^ (j >> 1));
      po[j] = (sy < 12'd24) | (q < g) | (q > g + 9'd8);
    end
    r.pipe_out = po;
    return r;
  endfunction

  // One pixel of a scene, lane i of the word at sx0 (a multiple of 4):
  // e0 = sx0 - ball_lo, w0 = sx0 + pipe_off. Each colour's low bit carries a
  // bit of x ^ y, so flat areas toggle them too
  function automatic logic [15:0] scene_pix(
      input scene_e       sc,
      input row_t         r,
      input coord_t       sx0,
      input logic   [1:0] i,
      input coord_t       sy,
      input logic   [7:0] e0,
      input logic   [9:0] w0
  );
    logic   [15:0] p;
    logic   [ 2:0] h;
    logic   [ 7:0] e;
    logic   [ 1:0] v;
    logic   [31:0] spr;  // bird_spr: iverilog#1895
    logic   [ 7:0] po;  // pipe_out: iverilog#1895
    coord_t        sx;
    sx  = {sx0[11:2], i};
    h   = sx[2:0] ^ sy[2:0];
    e   = e0 + {6'd0, i};
    spr = r.bird_spr;
    v   = spr[{sx[3:0], 1'b0}+:2];
    po  = r.pipe_out;
    unique case (sc)
      SC_BARS:  p = bars(sx, sy);
      SC_FOCUS: p = focus(sx, sy);
      SC_BALL: begin
        if (r.ball_in & (e <= {2'd0, r.ball_w2})) begin
          p = C_YELLOW;
        end
        else begin
          p = r.ground ? C_GREEN : C_SKY_DARK;
        end
      end
      SC_BIRD: begin
        if (r.bird_in & (sx[11:4] == 8'd4) & (v != 2'd0)) begin
          p = (v == 2'd1) ? C_YELLOW : (v == 2'd2) ? C_WHITE : C_ORANGE;
        end
        else if ((w0[6:2] <= 5'd4) & po[w0[9:7]]) begin
          p = C_GREEN;  // pipe
        end
        else begin
          p = C_SKY_BLUE;
        end
      end
      default:  p = rgb({2'd0, sx[7:2]}, {2'd0, sy[7:2]}, 8'h80);  // under the logos
    endcase
    return p ^ {4'd0, h[2], 5'd0, h[1], 4'd0, h[0]};
  endfunction

  // ---- The overlay: 32 characters of 8 x 10 pixels at the top left ------------------
  // White on black, in frame coordinates: the scene slides under it. A 5 x 7
  // glyph per character, ASCII 0x20-0x5F; lower case shows as upper case,
  // anything else as a space

  localparam int OVL_COLS = 64;  // pixel words a row: 32 characters of 8 pixels
  localparam int OVL_ROWS = 10;

  function automatic logic [5:0] glyph_of(input logic [7:0] ch);
    unique casez (ch)
      8'b001?_????, 8'b010?_????: return 6'(ch - 8'h20);
      8'b011?_????:               return 6'(ch - 8'h40);
      default:                    return 6'd0;
    endcase
  endfunction

  // The glyph's 7 rows of 5 pixels, the top row in [34:30], the left pixel the MSB
  function automatic logic [34:0] font(input logic [5:0] g);
    unique case (g)
      6'd0:    return 35'h000000000;  // space
      6'd1:    return 35'h108421004;  // !
      6'd2:    return 35'h294000000;  // "
      6'd3:    return 35'h295F57D4A;  // #
      6'd4:    return 35'h11F4717C4;  // $
      6'd5:    return 35'h632222263;  // %
      6'd6:    return 35'h32544564D;  // &
      6'd7:    return 35'h108000000;  // '
      6'd8:    return 35'h088842082;  // (
      6'd9:    return 35'h208210888;  // )
      6'd10:   return 35'h009575480;  // *
      6'd11:   return 35'h0084F9080;  // +
      6'd12:   return 35'h000003088;  // ,
      6'd13:   return 35'h0000F8000;  // -
      6'd14:   return 35'h00000018C;  // .
      6'd15:   return 35'h002222200;  // /
      6'd16:   return 35'h3A33AE62E;  // 0
      6'd17:   return 35'h11842108E;  // 1
      6'd18:   return 35'h3A211111F;  // 2
      6'd19:   return 35'h7C441062E;  // 3
      6'd20:   return 35'h08CA97C42;  // 4
      6'd21:   return 35'h7E1E0862E;  // 5
      6'd22:   return 35'h1910F462E;  // 6
      6'd23:   return 35'h7C2222108;  // 7
      6'd24:   return 35'h3A317462E;  // 8
      6'd25:   return 35'h3A317844C;  // 9
      6'd26:   return 35'h018C03180;  // :
      6'd27:   return 35'h018C03088;  // ;
      6'd28:   return 35'h088882082;  // <
      6'd29:   return 35'h001F07C00;  // =
      6'd30:   return 35'h208208888;  // >
      6'd31:   return 35'h3A2111004;  // ?
      6'd32:   return 35'h3A216D6AE;  // @
      6'd33:   return 35'h3A318FE31;  // A
      6'd34:   return 35'h7A31F463E;  // B
      6'd35:   return 35'h3A308422E;  // C
      6'd36:   return 35'h72518C65C;  // D
      6'd37:   return 35'h7E10F421F;  // E
      6'd38:   return 35'h7E10F4210;  // F
      6'd39:   return 35'h3A30BC62F;  // G
      6'd40:   return 35'h4631FC631;  // H
      6'd41:   return 35'h38842108E;  // I
      6'd42:   return 35'h1C4210A4C;  // J
      6'd43:   return 35'h4654C5251;  // K
      6'd44:   return 35'h42108421F;  // L
      6'd45:   return 35'h4775AC631;  // M
      6'd46:   return 35'h4639ACE31;  // N
      6'd47:   return 35'h3A318C62E;  // O
      6'd48:   return 35'h7A31F4210;  // P
      6'd49:   return 35'h3A318D64D;  // Q
      6'd50:   return 35'h7A31F5251;  // R
      6'd51:   return 35'h3E107043E;  // S
      6'd52:   return 35'h7C8421084;  // T
      6'd53:   return 35'h46318C62E;  // U
      6'd54:   return 35'h46318C544;  // V
      6'd55:   return 35'h4631AD6AA;  // W
      6'd56:   return 35'h462A22A31;  // X
      6'd57:   return 35'h463151084;  // Y
      6'd58:   return 35'h7C222221F;  // Z
      6'd59:   return 35'h39084210E;  // [
      6'd60:   return 35'h020820820;  // backslash
      6'd61:   return 35'h38421084E;  // ]
      6'd62:   return 35'h115100000;  // ^
      6'd63:   return 35'h00000001F;  // _
      default: return 35'h0;
    endcase
  endfunction

  // ---- The logos: 128 x 48 each, in frame coordinates, bouncing --------------------
  // Each starts at a multiple of 4 pixels, so one ROM byte gives a word's 4
  // pixels, 2 bits each, through the logo's 4 colours

  localparam int         FT_LOGO_N                   = LOGO_N;
  localparam int         FT_LOGO_W                   = LOGO_W;
  localparam int         FT_LOGO_H                   = LOGO_H;
  localparam int         FT_LOGO_BYTES               = LOGO_BYTES;
  localparam int         FT_ROM_BYTES                = LOGO_N * LOGO_BYTES;
  localparam logic [7:0] FT_ROM       [FT_ROM_BYTES] = LOGO_ROM;

  typedef struct packed {
    logic       hit;   // [17]   a logo covers this word
    logic [2:0] id;    // [16:14] which
    rom_addr_t  addr;  // [13:1] its ROM byte
    logic       inv;   // [0]    the slide's second half
  } logo_rd_t;

  // A word with the logo put in: q is the ROM byte at l.addr
  function automatic fword_t logo_word(input fword_t base, input logo_rd_t l, input rom_byte_t q);
    fword_t             w;
    logic   [3:0][15:0] px;  // pix: iverilog#1895
    w  = base;
    px = base.pix;
    if (l.hit) begin
      for (int i = 0; i < 4; i++) begin
        px[i] = logo_pal(l.id, q[2*i+:2]) ^ {16{l.inv}};
      end
      w.pix = px;
    end
    return w;
  endfunction

  // ---- The checker's counts -----------------------------------------------------------

  // The first error of any kind, buffer words too
  typedef struct packed {
    logic        vld;   // [312]
    err_e        kind;  // [311:309]
    logic [31:0] us;    // [308:277] when: the EP's microseconds
    logic [63:0] exp;   // [276:213] the word expected ...
    logic [63:0] rcv;   // [212:149] ... and received
    logic [31:0] bnum;  // [148:117] its buffer: the Reader's buffers since the start
    logic [20:0] boff;  // [116:96] ... the word in it, from 0
    link_cnt_t   lnk;   // [95:0]  the link counters then (link_counters)
  } chk_rec_t;

  typedef struct packed {
    chk_rec_t    rec;          // [571:259]
    logic [31:0] bufs;         // [258:227] buffer words checked
    logic [7:0]  bseq;         // [226:219] buffer words wrong, stops at 255
    logic        bfirst_vld;   // [218]   the first wrong one ...
    logic        bfirst_nomg;  // [217]   ... had no FT_BMAGIC
    logic [31:0] bfirst_exp;   // [216:185] ... the number expected
    logic [31:0] bfirst_rcv;   // [184:153] ... and received
    logic [31:0] frames;       // [152:121] frames checked
    logic [7:0]  csum;         // [120:113] errors by kind, each stops at 255
    logic [7:0]  geom;         // [112:105]
    logic [7:0]  seq;          // [104:97]
    logic [7:0]  sync;         // [96:89]
    logic [31:0] pix;          // [88:57] pixel words wrong, stops at 2^32 - 1
    logic [31:0] first_seq;    // [56:25] the first bad word: its frame
    logic        first_vld;    // [24]
    logic [23:0] first_pos;    // [23:0]  ... and its word in the frame
  } chk_cnt_t;

endpackage : dma_frame_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
