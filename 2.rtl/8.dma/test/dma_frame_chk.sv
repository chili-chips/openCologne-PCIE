// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_frame_chk: the DMA test's checker, host -> EP. It takes the DMA
//   Reader's stream, one word a clock, never stalls, and checks every word
//   against dma_frame_pkg, as the host's checker does (dma_frame.h
//   dft_chk_word): the same counts, the same first bad word.
//
//   Errors, each counted:
//     sync   no magic where a frame should start; it hunts for the next
//     seq    a sequence number not one on from the last; it is taken
//     geom   word 1 not as expected (size, k, scene, settings)
//     pix    a pixel word not as the formula says
//     sum    the trailer not the sums of the words received
//     bseq   with bufw: a buffer's word 0 not FT_BMAGIC and its number
//
//   Resync: after a lost frame, the next magic gives the seq, and its word
//   1 the k, if that word is plausible; else it hunts on.
//
//   Buffers: in_last marks a Reader buffer's last word (its retire). So the
//   checker knows each word's buffer from the hardware, not from the data:
//   its number since the start and its place in it. With bufw, a buffer's
//   word 0 is a buffer word, kept out of the frames; the host numbers it.
//
//   Record: the first error of any kind, with what was expected and
//   received, the time, its buffer and the link counters then.
//
//   The Reader's words are registered first. Then 3 stages: stage 1
//   follows the frame and decides from the raw word (magic, resync); stage 2
//   puts in the logos, read from the ROM; stage 3 compares and counts.
//==========================================================================

module dma_frame_chk
  import tl_pkg::*;  // link_cnt_t
  import dma_frame_pkg::*;
(
    input  logic             clk,
    input  logic             rst_n,
    input  logic             en,
    input  cfg_t             cfg,
    input  logic             bufw,      // buffer words on
    input  logic             in_vld,
    input  logic             in_last,   // with in_vld: a Reader buffer's last word
    input  logic      [63:0] in_dat,
    input  logic      [31:0] us,        // the time, microseconds
    input  link_cnt_t        lnk,       // the link counters now
    output chk_cnt_t         cnt,
    // the logos' ROM, port b
    output logic             rom_en,
    output rom_addr_t        rom_addr,
    input  rom_byte_t        rom_q
);

  // ---- The frame source -------------------------------------------------------------

  logic             en_q;
  logic             start;  // en from 0 to 1: the counts cleared
  logic             off;
  slide_t           k_w;  // word 1's k
  logic             take;  // a frame word
  logic             bword;  // a buffer word
  logic             bstart;  // the next word is a buffer's first
  logic             next;
  logic             ld_seq;
  logic             ld_k;
  logic             rehunt;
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
  logic     [255:0] text;  // the overlay's text, as received
  fword_t           w;

  assign       start = en & ~en_q;
  assign       off   = ~en;
  assign       k_w   = slide_t'(w.h1.k);
  // the Reader's words, registered: they never wait
  logic        i_vld;
  logic        i_last;
  logic [63:0] i_dat;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      i_vld  <= 1'b0;
      i_last <= 1'b0;
      i_dat  <= '0;
    end
    else begin
      i_vld  <= en & in_vld;
      i_last <= in_last;
      i_dat  <= in_dat;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      bstart <= 1'b1;
    end
    else if (!en) begin  // the host starts the checker before the Reader
      bstart <= 1'b1;
    end
    else if (i_vld) begin
      bstart <= i_last;
    end
  end

  assign bword = en & i_vld & bufw & bstart;
  assign take  = en & i_vld & ~bword;
  assign w     = fword_t'(i_dat);

  dma_frame_src u_src (
      .clk       (clk),
      .rst_n     (rst_n),
      .cfg       (cfg),
      .start     (off),        // off: held at the first frame
      .next      (next),
      .ld_seq    (ld_seq),
      .seq_in    (w.h0.seq),
      .ld_k      (ld_k),
      .k_in      (k_w),
      .rehunt    (rehunt),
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

  // ---- Stage 1: follow the frame --------------------------------------------------------

  typedef enum logic [2:0] {
    K_NONE = 3'd0,  // not checked: hunting, or a resync's word 1
    K_HDR0 = 3'd1,
    K_HDR1 = 3'd2,
    K_TXT  = 3'd3,
    K_PIX  = 3'd4,
    K_TRL  = 3'd5,
    K_TIM  = 3'd6,  // in the sums, not checked: the sender's time
    K_BUF  = 3'd7   // a buffer word
  } kind_e;

  typedef struct packed {
    logic        blast;     // [209]   the buffer's last word
    logic        vld;       // [208]
    kind_e       kind;      // [207:205]
    logic        sync_err;  // [204]
    logic        seq_err;   // [203]
    logic        fstart;    // [202]   a frame starts: fresh sums
    logic [63:0] dat;       // [201:138]
    fword_t      exp;       // [137:74]
    logo_rd_t    logo;      // [73:56]
    logic [31:0] seq;       // [55:24]
    logic [23:0] widx;      // [23:0]
  } stage_t;

  typedef struct packed {  // stage 3: the logos are in exp
    logic        blast;     // [191]
    logic        vld;       // [190]
    kind_e       kind;      // [189:187]
    logic        sync_err;  // [186]
    logic        seq_err;   // [185]
    logic        fstart;    // [184]
    logic [63:0] dat;       // [183:120]
    fword_t      exp;       // [119:56]
    logic [31:0] seq;       // [55:24]
    logic [23:0] widx;      // [23:0]
  } stage3_t;

  logic          hunt;  // lost: looking for a magic
  logic          resync;  // found one: take k from word 1
  logic          magic;
  logic          plausible;  // word 1 after a resync looks like one
  logic   [31:0] e;  // the seq expected next
  stage_t        s1st;  // what stage 1 hands on
  stage_t        d;  // ... registered: stage 2

  assign magic = (w.h0.magic == FT_MAGIC);
  assign plausible = (w.h1 == (hdr1(cfg, scene, '0) | {16'd0, w.h1.k, 32'd0}))
                   & (w.h1.k < 16'(k_n(cfg)));
  assign rom_en = take & (pos == P_PIX);
  assign rom_addr = logo.addr;

  logic  unused;  // the pixel words' first and last: the generator's
  assign unused = ^{pix_first, pix_last};

  always_comb begin
    next = 1'b0;
    ld_seq = 1'b0;
    ld_k = 1'b0;
    rehunt = 1'b0;
    s1st = '{
        vld: take | bword,
        blast: i_last,
        kind: K_NONE,
        dat: i_dat,
        exp: pix,
        seq: seq,
        widx: widx,
        default: '0
    };
    if (bword) begin  // stage 3 knows its number
      s1st.kind = K_BUF;
    end
    else if (take) begin
      unique case (pos)
        P_HDR0: begin
          s1st.exp.h0 = '{seq: e, magic: FT_MAGIC};
          if (magic) begin
            next         = 1'b1;
            ld_seq       = 1'b1;
            s1st.kind    = hunt ? K_NONE : K_HDR0;
            s1st.seq_err = ~hunt & (w.h0.seq != e);
            s1st.fstart  = 1'b1;
            s1st.seq     = w.h0.seq;
          end
          else begin  // stay here, hunting
            s1st.sync_err = ~hunt;
            s1st.kind     = hunt ? K_NONE : K_HDR0;
            s1st.seq      = e;
          end
        end
        P_HDR1: begin
          s1st.exp.h1 = hdr1(cfg, scene, k);
          if (!resync) begin
            next      = 1'b1;
            s1st.kind = K_HDR1;
          end
          else if (plausible) begin
            next = 1'b1;
            ld_k = 1'b1;
          end
          else begin
            rehunt = 1'b1;
          end
        end
        P_TIM: begin
          next      = 1'b1;
          s1st.kind = K_TIM;
        end
        P_TXT: begin
          next      = 1'b1;
          s1st.kind = K_TXT;
        end
        P_PIX: begin
          next      = 1'b1;
          s1st.kind = K_PIX;
          s1st.logo = logo;
        end
        default: begin
          next      = 1'b1;
          s1st.kind = K_TRL;
        end
      endcase
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      en_q   <= 1'b0;
      hunt   <= 1'b0;
      resync <= 1'b0;
      e      <= '0;
      text   <= '0;
      d      <= '0;
    end
    else begin
      en_q  <= en;
      d     <= s1st;
      d.vld <= s1st.vld & en;
      if (!en) begin
        hunt   <= 1'b0;
        resync <= 1'b0;
        e      <= '0;
      end
      else if (take) begin
        unique case (pos)
          P_HDR0: begin
            if (magic) begin
              resync <= hunt;
              hunt   <= 1'b0;
              e      <= w.h0.seq;
            end
            else begin
              hunt <= 1'b1;
            end
          end
          P_HDR1: begin
            resync <= 1'b0;
            hunt   <= resync & ~plausible;
          end
          P_TXT: begin
            text[{tidx, 6'd0}+:64] <= i_dat;
          end
          P_TRL: begin
            e <= seq + 32'd1;
          end
          default: ;
        endcase
      end
    end
  end

  // ---- Stage 2: the logos in ----------------------------------------------------------

  stage3_t d3;  // ... registered: stage 3

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      d3 <= '0;
    end
    else begin
      d3 <= '{
          blast: d.blast,
          vld: d.vld & en,  // en off: every stage empty a clock later
          kind: d.kind,
          sync_err: d.sync_err,
          seq_err: d.seq_err,
          fstart: d.fstart,
          dat: d.dat,
          exp: logo_word(d.exp, d.logo, rom_q),
          seq: d.seq,
          widx: d.widx
      };
    end
  end

  // ---- Stage 3: its buffer --------------------------------------------------------------

  logic  [31:0] b3num;  // stage 3's buffer: its number ...
  logic  [20:0] b3off;  // ... and the word in it
  bufw_t        bexp;  // its buffer word

  assign bexp = '{bseq: b3num, magic: FT_BMAGIC};

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      b3num <= '0;
      b3off <= '0;
    end
    else if (!en) begin
      b3num <= '0;
      b3off <= '0;
    end
    else if (d3.vld) begin
      b3off <= d3.blast ? '0 : b3off + 21'd1;
      if (d3.blast) begin
        b3num <= b3num + 32'd1;
      end
    end
  end

  // ---- Stage 3: compare and count -----------------------------------------------------

  logic   [31:0] s1;  // the received words' sums
  logic   [31:0] s2;
  logic          err_geom;
  logic          err_pix;
  logic          err_sum;
  logic          err_buf;
  logic          err_frm;  // a frame's error
  logic          err_any;
  err_e          r_kind;  // the record's
  logic   [63:0] r_exp;
  fword_t        rcvd;

  assign rcvd     = fword_t'(d3.dat);
  assign err_geom = d3.vld & (d3.kind == K_HDR1) & (d3.dat != d3.exp);
  assign err_pix  = d3.vld & (d3.kind == K_PIX) & (d3.dat != d3.exp);
  assign err_sum  = d3.vld & (d3.kind == K_TRL) & (d3.dat != {s2, s1});
  assign err_buf  = d3.vld & (d3.kind == K_BUF) & (d3.dat != bexp);
  assign err_frm  = d3.vld & (d3.sync_err | d3.seq_err) | err_geom | err_pix | err_sum;
  assign err_any  = err_frm | err_buf;

  always_comb begin  // a word has one kind of error at most
    r_kind = E_NONE;
    r_exp  = d3.exp;
    if (d3.sync_err) begin
      r_kind = E_SYNC;
    end
    else if (d3.seq_err) begin
      r_kind = E_SEQ;
    end
    else if (err_geom) begin
      r_kind = E_GEOM;
    end
    else if (err_pix) begin
      r_kind = E_PIX;
    end
    else if (err_sum) begin
      r_kind = E_SUM;
      r_exp  = {s2, s1};
    end
    else if (err_buf) begin
      r_kind = E_BSEQ;
      r_exp  = bexp;
    end
  end

  function automatic logic [7:0] inc8(input logic [7:0] c, input logic up);  // stops at 255
    return (up & (c != '1)) ? c + 8'd1 : c;
  endfunction

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cnt <= '0;
      s1  <= '0;
      s2  <= '0;
    end
    else if (start) begin  // stages 2 and 3 are empty then: en was 0 a clock ago
      cnt <= '0;
    end
    else if (d3.vld) begin
      if (d3.fstart) begin
        s1 <= '0;
        s2 <= '0;
      end
      if ((d3.kind == K_TIM) || (d3.kind == K_TXT) || (d3.kind == K_PIX)) begin
        s2 <= s2 + s1;
        s1 <= s1 + d3.dat[31:0] + d3.dat[63:32];
      end
      cnt.sync <= inc8(cnt.sync, d3.sync_err);
      cnt.seq  <= inc8(cnt.seq, d3.seq_err);
      cnt.geom <= inc8(cnt.geom, err_geom);
      cnt.csum <= inc8(cnt.csum, err_sum);
      cnt.bseq <= inc8(cnt.bseq, err_buf);
      if (err_pix && (cnt.pix != '1)) begin
        cnt.pix <= cnt.pix + 32'd1;
      end
      if (d3.kind == K_TRL) begin
        cnt.frames <= cnt.frames + 32'd1;
      end
      if (d3.kind == K_BUF) begin
        cnt.bufs <= cnt.bufs + 32'd1;
      end
      if (err_frm && !cnt.first_vld) begin
        cnt.first_vld <= 1'b1;
        cnt.first_seq <= d3.seq;
        cnt.first_pos <= d3.widx;
      end
      if (err_buf && !cnt.bfirst_vld) begin
        cnt.bfirst_vld  <= 1'b1;
        cnt.bfirst_nomg <= (rcvd.b.magic != FT_BMAGIC);
        cnt.bfirst_exp  <= b3num;
        cnt.bfirst_rcv  <= rcvd.b.bseq;
      end
      if (err_any && !cnt.rec.vld) begin
        cnt.rec <= '{
            vld: 1'b1,
            kind: r_kind,
            us: us,
            exp: r_exp,
            rcv: d3.dat,
            bnum: b3num,
            boff: b3off,
            lnk: lnk
        };
      end
    end
  end

endmodule : dma_frame_chk

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
