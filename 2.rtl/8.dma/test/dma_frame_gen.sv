// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_frame_gen: the DMA test's frame generator, EP -> host. It sends
//   frames of moving pictures (dma_frame_pkg) to the DMA Writer, one 64-bit
//   word a clock while the Writer takes them.
//
//   Idea and first seed: Goran Mahovlic (Intergalaktik), PLUS_DMA_FRAMESRC:
//   a frame source in front of the DMA Writer.
//
//   Start: en from 0 to 1 starts at frame 0. limit, if not 0, ends it after
//   that many frames. The overlay's host characters are taken at each
//   frame's start, so a frame's text and pixels agree.
//
//   Faults: one frame in f_every gets fault f_kind (dma_frame_pkg fault_e),
//   so the host's checker can show it finds each kind. planted counts them.
//
//   Trailer: Fletcher sums of the words taken, words 2 on. It is loaded once
//   the last pixel word has gone, so the sums include it.
//
//   Time: word 2 holds us as the frame's header loaded.
//
//   Buffer words (bufw, bwords not 0): a buffer word first in every bwords
//   words, as the Writer fills its buffers: the number of buffers since the
//   start. The frames go on around it; it is in no sum. With limit reached,
//   none follows.
//==========================================================================

module dma_frame_gen
  import dma_frame_pkg::*;
(
    input  logic              clk,
    input  logic              rst_n,
    input  logic              en,
    input  cfg_t              cfg,
    input  logic      [ 31:0] limit,      // frames to send, 0: no end
    input  fault_e            f_kind,
    input  logic      [ 15:0] f_every,    // one frame in f_every; 0: none
    input  logic      [127:0] host_text,  // the overlay's characters 16-31
    input  logic              bufw,       // buffer words on ...
    input  logic      [ 20:0] bwords,     // ... a Writer buffer's 64-bit words; 0: none
    input  logic      [ 31:0] us,         // the time, microseconds
    input  logic              hold,       // no new word; the one offered still goes
    output logic      [ 31:0] sent,       // frames sent
    output logic      [ 31:0] planted,    // faults planted
    // the logos' ROM, port a
    output logic              rom_en,
    output rom_addr_t         rom_addr,
    input  rom_byte_t         rom_q,
    // to the DMA Writer
    output logic              out_vld,
    input  logic              out_rdy,
    output logic      [ 63:0] out_dat
);

  // ---- The frame source -----------------------------------------------------------

  logic             en_q;
  logic             start;
  logic             next;
  logic             ld_seq;
  logic     [ 31:0] seq_f;  // this frame's seq: one more with F_SEQ
  logic     [ 31:0] seq_p1;
  fpos_e            pos;
  logic     [ 31:0] seq;
  scene_e           scene;
  slide_t           k;
  logic     [ 23:0] widx;
  logic     [  1:0] tidx;
  logic             pix_first;
  logic             pix_last;
  fword_t           pix;
  logo_rd_t         logo;
  logic     [255:0] text;
  logic     [127:0] host_q;  // host_text at the frame's start
  logic     [127:0] gen_q;  // ... and ours

  assign start = en & ~en_q;

  logic  unused;  // the word's place: the checker's
  assign unused = ^widx;

  // the generator's 16 characters: scene name, '#', seq in hex, a space.
  // The name comes a word later, at word 1, from the source's scene
  function automatic logic [39:0] scene_name(input scene_e sc);
    logic [ 7:0] t [5];
    logic [39:0] v;
    unique case (sc)
      SC_BARS:  {t[0], t[1], t[2], t[3], t[4]} = "BARS ";
      SC_FOCUS: {t[0], t[1], t[2], t[3], t[4]} = "FOCUS";
      SC_BALL:  {t[0], t[1], t[2], t[3], t[4]} = "BALL ";
      SC_BIRD:  {t[0], t[1], t[2], t[3], t[4]} = "BIRD ";
      default:  {t[0], t[1], t[2], t[3], t[4]} = "LOGOS";
    endcase
    for (int i = 0; i < 5; i++) begin
      v[8*i+:8] = t[i];
    end
    return v;
  endfunction

  function automatic logic [127:0] gen_text(input logic [31:0] s);
    logic [  7:0] t [16];
    logic [  3:0] d;
    logic [127:0] v;
    {t[0], t[1], t[2], t[3], t[4]} = "     ";
    t[5]                           = " ";
    t[6]                           = "#";
    for (int i = 0; i < 8; i++) begin
      d      = s[28-4*i+:4];
      t[7+i] = (d < 4'd10) ? 8'h30 + 8'(d) : 8'h37 + 8'(d);  // '0', 'A' - 10
    end
    t[15] = " ";
    for (int i = 0; i < 16; i++) begin
      v[8*i+:8] = t[i];
    end
    return v;
  endfunction

  assign text = {host_q, gen_q};

  dma_frame_src u_src (
      .clk       (clk),
      .rst_n     (rst_n),
      .cfg       (cfg),
      .start     (start),
      .next      (next),
      .ld_seq    (ld_seq),
      .seq_in    (seq_f),
      .ld_k      (1'b0),
      .k_in      ('0),
      .rehunt    (1'b0),
      .text      (text),
      .pos       (pos),
      .seq       (seq),
      .scene     (scene),
      .k         (k),
      .widx      (widx),
      .tidx      (tidx),
      .pix_first (pix_first),
      .pix_last  (pix_last),
      .pix       (pix),
      .logo      (logo)
  );

  // ---- Faults -------------------------------------------------------------------------

  logic          plant;  // this frame gets the fault: decided before its header
  logic          plant_seq;  // ... and it is a seq fault
  logic          f_on;  // ... kept for the frame
  fault_e        f_k;
  logic   [15:0] f_cnt;  // frames to the next fault
  logic          dup_done;

  // A clock ahead, off the header's paths. A header is 7 words or more after
  // the last one, so f_cnt has settled; at start f_cnt becomes f_every - 1
  logic  p_nx;
  assign p_nx = (f_kind != F_OFF) & (start ? (f_every == 16'd1) : (f_every != '0) & (f_cnt == '0));

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      plant     <= 1'b0;
      plant_seq <= 1'b0;
    end
    else begin
      plant     <= p_nx;
      plant_seq <= p_nx & (f_kind == F_SEQ);
    end
  end

  assign seq_p1 = seq + 32'd1;  // from the register: plant only picks
  assign seq_f  = plant_seq ? seq_p1 : seq;

  // ---- The output register ----------------------------------------------------------

  fword_t          o_base;  // the word, without the logos
  logo_rd_t        o_logo;
  logic     [63:0] o_xor;  // a fault's flipped bit
  logic            o_vld;
  logic            o_sum;  // it counts in the trailer
  logic            o_go;  // the register is free, or is taken now, and no hold
  logic            take;
  logic            done;  // the limit reached
  logic            load;  // a frame word loads
  logic            b_hold;  // a buffer word is due ...
  logic            bl;  // ... and loads
  logic            ld;  // either loads
  logic            b_due;  // the next word starts a buffer
  logic     [20:0] b_left;  // the buffer's frame words to go
  logic     [31:0] b_cnt;  // its number
  logic     [31:0] f_us;  // us at the header
  fword_t          w;  // what loads
  logic     [63:0] w_xor;
  logic            w_sum;
  logic     [31:0] s1;
  logic     [31:0] s2;
  logic     [63:0] a_dat;  // a word gone out, into the sums a clock later
  logic            a_vld;

  assign out_vld  = o_vld;
  assign out_dat  = logo_word(o_base, o_logo, rom_q) ^ o_xor;
  assign take     = o_vld & out_rdy;
  assign o_go     = (~o_vld | out_rdy) & ~hold;
  assign done     = (limit != '0) & (sent == limit);
  assign rom_addr = logo.addr;
  assign rom_en   = load & (pos == P_PIX);
  assign b_hold   = b_due & ~((pos == P_HDR0) & done);
  assign ld       = load | bl;

  // what the next word is, and whether the source moves on
  always_comb begin
    load   = 1'b0;
    bl     = 1'b0;
    next   = 1'b0;
    ld_seq = 1'b0;
    w      = pix;
    w_xor  = '0;
    w_sum  = 1'b0;
    if (en && !start && b_hold) begin  // the frame waits
      bl  = o_go;
      w.b = '{bseq: b_cnt, magic: FT_BMAGIC};
    end
    else if (en && !start) begin
      unique case (pos)
        P_HDR0: begin
          load   = o_go & ~done;
          next   = load;
          ld_seq = load;
          w.h0   = '{seq: seq_f, magic: FT_MAGIC};
          w_xor  = 64'(plant & (f_kind == F_MAGIC));
        end
        P_HDR1: begin
          load  = o_go;
          next  = load;
          w.h1  = hdr1(cfg, scene, k);
          w_xor = (f_on & (f_k == F_GEOM)) ? 64'h1_0000_0000 : '0;
        end
        P_TIM: begin
          load  = o_go;
          next  = load;
          w.h2  = '{rsvd: '0, us: f_us};
          w_sum = 1'b1;
        end
        P_TXT: begin
          load  = o_go;
          next  = load;
          w     = text[{tidx, 6'd0}+:64];
          w_sum = 1'b1;
        end
        P_PIX: begin
          w_sum = 1'b1;
          if (f_on && (f_k == F_DROP) && pix_last) begin  // left out
            next = 1'b1;
          end
          else begin
            load  = o_go;
            next  = load & ~(f_on & (f_k == F_DUP) & pix_first & ~dup_done);  // sent twice
            w_xor = (f_on & (f_k == F_PIX) & pix_first) ? (64'd1 << (seq[5:0] * 6'd13)) : '0;
          end
        end
        default: begin  // P_TRL, once the last pixel word has gone into the sums
          load  = ~o_vld & ~a_vld & ~hold;
          next  = load;
          w.t   = '{s2: s2, s1: s1};
          w_xor = 64'(f_on & (f_k == F_SUM));
        end
      endcase
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      en_q     <= 1'b0;
      o_base   <= '0;
      o_logo   <= '0;
      o_xor    <= '0;
      o_vld    <= 1'b0;
      o_sum    <= 1'b0;
      s1       <= '0;
      s2       <= '0;
      a_dat    <= '0;
      a_vld    <= 1'b0;
      sent     <= '0;
      planted  <= '0;
      f_on     <= 1'b0;
      f_k      <= F_OFF;
      f_cnt    <= '0;
      dup_done <= 1'b0;
      host_q   <= '0;
      gen_q    <= '0;
      b_due    <= 1'b0;
      b_left   <= '0;
      b_cnt    <= '0;
      f_us     <= '0;
    end
    else begin
      en_q <= en;
      if (!en || start) begin
        o_vld    <= 1'b0;
        a_vld    <= 1'b0;
        dup_done <= 1'b0;
        if (start) begin
          sent    <= '0;
          planted <= '0;
          f_cnt   <= f_every - 16'd1;
          b_due   <= bufw & (bwords != '0);
          b_left  <= '0;
          b_cnt   <= '0;
        end
      end
      else begin
        a_vld <= take & o_sum;  // the trailer's sums, of the words as they went out
        if (take) begin
          a_dat <= out_dat;
        end
        if (a_vld) begin
          s2 <= s2 + s1;
          s1 <= s1 + a_dat[31:0] + a_dat[63:32];
        end
        if (take) begin
          o_vld <= 1'b0;
        end
        if (ld) begin
          o_base <= w;
          o_logo <= (load & (pos == P_PIX)) ? logo : '0;
          o_xor  <= w_xor;
          o_sum  <= w_sum;
          o_vld  <= 1'b1;
        end
        // the buffer: bwords words, the buffer word first
        if (bl) begin
          b_left <= bwords - 21'd1;
          b_due  <= (bwords == 21'd1);
          b_cnt  <= b_cnt + 32'd1;
        end
        else if (load && b_left != '0) begin
          b_left <= b_left - 21'd1;
          b_due  <= (b_left == 21'd1);
        end
        unique case (pos)
          P_HDR0: begin
            if (load) begin  // a new frame: its fault, its text, its time, fresh sums
              f_us    <= us;
              f_on    <= plant;
              f_k     <= f_kind;
              planted <= planted + 32'(plant);
              host_q  <= host_text;
              // both converted, so plant only picks one
              gen_q   <= plant_seq ? gen_text(seq_p1) : gen_text(seq);
              s1      <= '0;
              s2      <= '0;
              if (f_every != '0) begin
                f_cnt <= plant ? f_every - 16'd1 : f_cnt - 16'd1;
              end
            end
          end
          P_HDR1: begin
            if (load) begin
              gen_q[39:0] <= scene_name(scene);
            end
          end
          P_PIX: begin
            if (load && pix_first && f_on && (f_k == F_DUP)) begin
              dup_done <= 1'b1;
            end
          end
          P_TRL: begin
            if (load) begin
              sent     <= sent + 32'd1;
              dup_done <= 1'b0;
            end
          end
          default: ;
        endcase
      end
    end
  end

endmodule : dma_frame_gen

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
