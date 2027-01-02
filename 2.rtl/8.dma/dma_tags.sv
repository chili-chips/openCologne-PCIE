// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_tags: tags and Completion reassembly for the DMA Reader. A port of
//   LitePCIe's TLP controller (litepcie/tlp/controller.py, BSD-2).
//
//   Slots: the buffer, BUF_DW DWs, is cut into slots of one read each, as
//   large as the host's MRRS (mrrs_bytes, as dma_top clamps it): 4 slots at
//   512 bytes, 8 at 256 and 128 (TAGS at most). So smaller reads keep as
//   many bytes in flight. The cut follows MRRS while no read is out, if
//   the request waiting fits it. A request cut at a larger MRRS, before
//   the host lowered it, waits until no read is out, then gets slots of
//   MAX_DW.
//
//   Requests: each MRd takes the next slot's tag, in turn, and waits while
//   all are busy. Tags free up in request order, so the next one is always
//   free.
//
//   Completions: each tag has its own slot, so cpl.tready stays 1. A read
//   may come back in several CplDs (split at the host's RCB), interleaved
//   with other tags' (2.4.1).
//
//   Data out: in request order, as soon as it is in, a CplD's beat by beat:
//   the TL passes only whole, good TLPs. Host byte A+k is in
//   rd.dat[8k+7:8k].
//
//   Errors:
//   - A Completion that failed or is poisoned ends its request with one
//     beat, its err and last set.
//   - Completion Timeout (2.8): 2 to 3 times 2^TO_W clocks, 17 to 25 ms at
//     31.25 MHz, from when the TL sends the MRd (sent, sent_tag). A read the
//     TL holds back for credits does not time out.
//   - A read the TL drops without Bus Master Enable (sent_drop) never reached
//     the link: no Completion comes. It fails at once, no timeout logged, so
//     a Reader restart drains it now, not 17 to 25 ms later.
//   - A Completion must match the part due next: our Requester ID, the tag,
//     Byte Count, Lower Address and Length. Otherwise it is Unexpected
//     (2.3.2) and dropped; the request waits on.
//   - After a failure the tag's upper bits (gen) change, so a late
//     Completion cannot match the tag's next request.
//   cpl_err pulses once; timeouts in the same clock, once.
//
//   Requests are 8-byte aligned, an even number of DWs (dma_table), so
//   every CplD starts on a DW pair. Two banks, even and odd DWs, let a beat
//   write two DWs at any position.
//==========================================================================

module dma_tags
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import dma_pkg::*;
#(
    parameter  int TAGS   = DMA_TAGS,            // slots, at most
    parameter  int TO_W   = DMA_TO_W,            // Completion Timeout, see above
    localparam int MAX_DW = DMA_RD_MAX_DW,       // largest request (MRRS clamped)
    localparam int BUF_DW = DMA_RD_BUF_DW,       // the buffer, all slots
    localparam int TW     = $clog2(TAGS),
    localparam int GW     = 5 - TW,              // a tag: gen, then the slot's number
    localparam int RW     = $clog2(MAX_DW / 2),  // a row in a slot: two DWs
    localparam int BW     = $clog2(BUF_DW / 2),  // ... in the buffer
    localparam int CW     = $clog2(MAX_DW) + 1   // a DW count, 0 .. MAX_DW
) (
    input  logic            clk,
    input  logic            rst_n,
    input  pcie_id_t        id,          // our Requester ID
    input  logic     [12:0] mrrs_bytes,  // the host's MRRS, 128 .. MAX_DW x 4
    input  logic            to_en,       // the Completion Timeout runs
    input  logic            sent,        // a MemRd went to the link (the TL) ...
    input  logic            sent_drop,   // ... or was dropped there, never sent
    input  tlp_tag_t        sent_tag,    // ... with this Tag

    axis_if.slave           s_axis_req,  // read requests from the Reader (dma_req_t)
    axis_if.master          m_axis_mrd,  // the MRd to send, with its tag (dma_mrd_t)
    axis_if.slave           cpl,         // Completions only
    axis_if.master          m_axis_rd,   // the data, in request order (dma_rd_dat_t)

    output logic            pend,        // reads sent, not completed: Transactions Pending
    output cpl_err_t        cpl_err      // a pulse each, Unexpected Completions too
);

  typedef logic [TW-1:0] slot_t;  // a tag's slot: the low TW bits of its Tag

  typedef logic [CW-1:0] cnt_t;

  typedef logic [RW:0] row_t;  // 0 .. MAX_DW/2

  typedef logic [BW-1:0] brow_t;  // a row in the buffer

  // The cut: rows a slot (2^sh), and slots - 1 (the tags' wrap)
  typedef logic [$clog2(RW + 1)-1:0] sh_t;

  typedef struct packed {
    sh_t   sh;
    slot_t mask;
  } cut_t;

  function automatic cut_t cut_of(input logic [12:0] mrrs);
    cut_t c;
    c.sh   = sh_t'(RW);  // MAX_DW, if mrrs is none of them
    c.mask = slot_t'(BUF_DW / MAX_DW - 1);
    for (int i = 1; i <= RW; i++) begin
      if (mrrs == 13'(8 << i)) begin
        c.sh   = sh_t'(i);
        c.mask = slot_t'((((BUF_DW / 2) >> i) > TAGS ? TAGS : ((BUF_DW / 2) >> i)) - 1);
      end
    end
    return c;
  endfunction

  cut_t cut;
  cut_t cut_new;  // the cut at the host's MRRS now
  assign cut_new = cut_of(mrrs_bytes);
  localparam cut_t CUT_MAX = cut_of(13'(MAX_DW * 4));  // a slot holds any request

  // a slot's row in the buffer
  function automatic brow_t row_at(input slot_t t, input logic [RW-1:0] r, input sh_t sh);
    return (brow_t'(t) << sh) | brow_t'(r);
  endfunction

  // the streams' words
  dma_req_t    req;
  dma_mrd_t    mrd;
  dma_rd_dat_t rd;

  assign req              = dma_req_t'(s_axis_req.tdata);

  // a word a beat: no tkeep, tuser or tlast
  assign m_axis_mrd.tdata = DMA_MRD_W'(mrd);
  assign m_axis_mrd.tkeep = '1;
  assign m_axis_mrd.tuser = '0;
  assign m_axis_mrd.tlast = 1'b1;
  assign m_axis_rd.tdata  = DMA_RD_W'(rd);
  assign m_axis_rd.tkeep  = '1;
  assign m_axis_rd.tuser  = '0;
  assign m_axis_rd.tlast  = 1'b1;

  // ---- The tags -----------------------------------------------------------

  logic [TAGS-1:0] live;  // a request is outstanding
  logic [TAGS-1:0] done;  // all its data is in, or it failed
  logic [TAGS-1:0] err;  // it failed
  cnt_t len[TAGS];  // its DWs
  cnt_t got[TAGS];  // its DWs in the buffer
  cnt_t left[TAGS];  // its DWs still due: len - got, in flip-flops (timing)
  logic [4:0] la[TAGS];  // Lower Address [6:2] of its next DW
  logic [GW-1:0] gen[TAGS];  // the tag's upper bits
  logic [1:0] age[TAGS];  // ticks since it went out, up to 3
  logic [TAGS-1:0] out;  // its MRd is on the link: its timer runs
  logic [TAGS-1:0] sent_hit;  // ... from this clock: the Tag is the request's
  logic [TAGS-1:0] lost;  // ... or the TL dropped it: it fails

  slot_t free_tag;
  logic any_free;
  logic issue;

  // fits: the request fits a slot of the cut; fits_new, of the cut at MRRS now
  logic  fits, fits_new;
  assign fits              = (req.dw <= (dma_dw_t'(2) << cut.sh));
  assign fits_new          = (req.dw <= (dma_dw_t'(2) << cut_new.sh));
  assign m_axis_mrd.tvalid = s_axis_req.tvalid & any_free & fits;
  assign s_axis_req.tready = m_axis_mrd.tready & any_free & fits;
  assign mrd.addr          = req.addr;
  assign mrd.dw            = req.dw;
  assign mrd.tag           = tlp_tag_t'({gen[free_tag], free_tag});
  assign issue             = s_axis_req.tvalid & s_axis_req.tready;

  // the tags in request order: the next to issue, the oldest, and how many live
  slot_t        q_wr;
  slot_t        q_rd;
  logic  [TW:0] q_cnt;

  assign free_tag = q_wr;
  assign any_free = (q_cnt != {1'b0, cut.mask} + (TW + 1)'(1));

  // ---- Completions in ------------------------------------------------------

  typedef enum logic [1:0] {
    C_H01  = 2'd0,  // DW0, DW1
    C_H2   = 2'd1,  // DW2 and the first payload DW
    C_DATA = 2'd2,  // two payload DWs a beat
    C_DROP = 2'd3   // the rest of a Completion not taken
  } cpl_state_e;

  cpl_state_e        c_st;
  logic              b_vld;  // a beat of cpl, one clock later
  logic              b_last;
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
  slot_t             c_tag;
  cnt_t              c_ptr;  // where its next DW goes in the tag's buffer
  logic       [ 4:0] c_la;  // ... its Lower Address [6:2]
  logic              hit;  // DW2's tag waits, the Completion is for it, the part due next
  slot_t             h_tag;
  cnt_t              c_left;  // the DWs due after it, by its Byte Count

  // cpl.tready stays 1, so a register stage on cpl is free. The tag lookup
  // then starts next to its tables, not in the TL (timing)
  assign cpl.tready = 1'b1;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      b_vld  <= 1'b0;
      b_last <= 1'b0;
      beat   <= '0;
    end
    else begin
      b_vld <= cpl.tvalid;
      if (cpl.tvalid) begin
        b_last <= cpl.tlast;
        beat   <= cpl.tdata;
      end
    end
  end

  assign b_dw0 = dw0_t'(beat[31:0]);
  assign b_dw1 = dw1_cpl_t'(beat[63:32]);
  assign b_dw2 = dw2_cpl_t'(beat[31:0]);
  assign h_tag = slot_t'(b_dw2.tag);
  assign c_ok  = c_sc & ~c_ep;

  // DW2 checks every tag at once, then the tag picks one (timing).
  // t_hit is one-hot: the Tag's low bits are the slot
  logic [TAGS-1:0] t_sel;  // DW2's tag
  logic [TAGS-1:0] t_busy;  // a request waits for data
  logic [TAGS-1:0] t_hit;  // ... and the Completion is for it, the part due next
  logic [TAGS-1:0] t_room;  // got < len: its next DW is data
  logic [TAGS-1:0] t_end;  // got + 1 >= len: one more DW ends it

  always_comb begin
    for (int t = 0; t < TAGS; t++) begin
      t_sel[t] = (h_tag == slot_t'(t));
      t_busy[t] = live[t] & ~done[t];
      t_hit[t]  = t_busy[t]
                & (b_dw2.tag == tlp_tag_t'({gen[t], TW'(t)}))
                & (b_dw2.requester_id == id)
                & (c_sc ? c_fit
                        & (c_bc == 12'({left[t], 2'b00}))
                        & (b_dw2.lower_addr == {la[t], 2'b00})
                        : (c_ur | c_ca));
      t_room[t] = (got[t] < len[t]);
      t_end[t] = (got[t] + cnt_t'(1) >= len[t]);
    end
  end

  assign hit = (t_hit != '0);

  // The DWs this beat writes: a at p, b at p+1 (a row: a DW pair)
  logic         wa;
  logic         wb;
  logic  [31:0] da;
  logic  [31:0] db;
  slot_t        wt;
  cnt_t         p;

  always_comb begin
    wa = 1'b0;
    wb = 1'b0;
    da = beat[31:0];
    db = beat[63:32];
    wt = c_tag;
    p  = c_ptr;
    if (b_vld) begin
      unique case (c_st)
        C_H2: begin
          // before the checks (timing): past got, a DW is not data yet
          wa = c_ok & ((t_sel & t_busy & t_room) != '0);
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

  logic [  31:0] bank0[BUF_DW / 2];
  logic [  31:0] bank1[BUF_DW / 2];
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

  brow_t wrow0;  // the rows written, in the buffer
  brow_t wrow1;
  assign wrow0 = row_at(wt, wr0, cut.sh);
  assign wrow1 = row_at(wt, wr1, cut.sh);

  always_ff @(posedge clk) begin
    if (we0) begin
      bank0[wrow0] <= wd0;
    end
    if (we1) begin
      bank1[wrow1] <= wd1;
    end
  end

  // ---- Data out, in request order --------------------------------------------

  slot_t        h;  // the oldest request's tag
  logic         head;
  row_t         rptr;  // its next row
  row_t         rows_len;
  row_t         rows_got;
  logic         can_rd;
  logic         err_out;
  logic         space;
  logic         fire_rd;
  logic         fire_err;
  logic         retire;
  logic         last_row;

  // The RAM's read register is the output: a read goes once the beat on the
  // output is taken, or there is none, as in dma_fifo
  logic  [31:0] rd0_q;
  logic  [31:0] rd1_q;
  logic         hv;  // a beat is on the output
  logic         hv_last;
  logic         hv_err;
  logic         pop;

  assign h        = q_rd;
  assign head     = (q_cnt != '0);
  assign rows_len = row_t'(len[h] >> 1);
  assign rows_got = row_t'(got[h] >> 1);
  assign err_out  = head & err[h] & done[h];
  assign can_rd   = head & ~err[h] & (rptr < rows_got);
  assign last_row = (rptr + row_t'(1) == rows_len);
  assign space    = ~hv | pop;
  assign fire_rd  = can_rd & space;
  assign fire_err = err_out & space;
  assign retire   = (fire_rd & last_row) | fire_err;
  assign pop      = m_axis_rd.tvalid & m_axis_rd.tready;

  brow_t rrow;  // the row read
  assign rrow = row_at(h, rptr[RW-1:0], cut.sh);

  always_ff @(posedge clk) begin
    if (fire_rd) begin  // never meets a write: a_mem_rw
      rd0_q <= (we0 & (wrow0 == rrow)) ? 'x : bank0[rrow];
      rd1_q <= (we1 & (wrow1 == rrow)) ? 'x : bank1[rrow];
    end
  end

  assign m_axis_rd.tvalid = hv;
  assign rd.dat           = {dw_byte_swap(rd1_q), dw_byte_swap(rd0_q)};
  assign rd.last          = hv_last;
  assign rd.err           = hv_err;

  // ---- Completion Timeout ------------------------------------------------------

  // age counts the prescaler's ticks once the MRd is sent (out); 3 ticks are
  // 2 to 3 times 2^TO_W clocks. Only the expiry waits for a Completion under
  // way to end: a tick that waited made later requests expire early
  logic [TO_W-1:0] to_cnt;
  logic            tick;  // the requests get older
  logic [TAGS-1:0] expire;

  // Transactions Pending (7.8.5): a read on the link, not yet completed or
  // timed out. Not one held in the TX queue or dropped there (done), nor
  // data waiting for the Reader
  assign pend = ((live & out & ~done) != '0);

  always_comb begin
    for (int t = 0; t < TAGS; t++) begin
      expire[t]   = (c_st == C_H01) & live[t] & ~done[t] & out[t] & (age[t] == 2'd3);
      // another requester's MRd (the SOC's) never has the Tag of one of ours
      // outstanding (2.2.6.2); a match on one not yet sent is ours
      sent_hit[t] = sent & (sent_tag == tlp_tag_t'({gen[t], TW'(t)})) & live[t] & ~out[t];
      lost[t]     = sent_hit[t] & sent_drop;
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
      tick <= to_en & (to_cnt == '1);
    end
  end

  // ---- State ---------------------------------------------------------------

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      live    <= '0;
      out     <= '0;
      done    <= '0;
      err     <= '0;
      q_wr    <= '0;
      q_rd    <= '0;
      q_cnt   <= '0;
      cut     <= CUT_MAX;
      c_st    <= C_H01;
      c_sc    <= 1'b0;
      c_ep    <= 1'b0;
      c_ur    <= 1'b0;
      c_ca    <= 1'b0;
      c_fit   <= 1'b0;
      c_bc    <= '0;
      c_left  <= '0;
      c_rem   <= '0;
      c_tag   <= '0;
      c_ptr   <= '0;
      c_la    <= '0;
      cpl_err <= '0;
      rptr    <= '0;
      hv      <= 1'b0;
      hv_last <= 1'b0;
      hv_err  <= 1'b0;
      for (int t = 0; t < TAGS; t++) begin
        len[t]  <= '0;
        got[t]  <= '0;
        left[t] <= '0;
        la[t]   <= '0;
        gen[t]  <= '0;
        age[t]  <= '0;
      end
    end
    else begin
      cpl_err <= '0;

      // MRRS, while no read is out: a slot holds one read. A request cut
      // at a larger MRRS before it changed gets slots of MAX_DW
      if (q_cnt == '0 && !issue) begin
        cut <= (~s_axis_req.tvalid | fits_new) ? cut_new : CUT_MAX;
      end

      // the Completion Timeout
      for (int t = 0; t < TAGS; t++) begin
        if (sent_hit[t]) begin
          out[t] <= 1'b1;
          age[t] <= '0;
        end
        else if (tick && out[t]) begin
          age[t] <= age[t] + 2'(age[t] != 2'd3);
        end
      end
      err             <= err | expire | lost;
      done            <= done | expire | lost;
      cpl_err.timeout <= (expire != '0);

      // a request goes out
      if (issue) begin
        live[free_tag] <= 1'b1;
        done[free_tag] <= 1'b0;
        err[free_tag]  <= 1'b0;
        len[free_tag]  <= cnt_t'(req.dw);
        got[free_tag]  <= '0;
        left[free_tag] <= cnt_t'(req.dw);
        la[free_tag]   <= req.addr[6:2];
        age[free_tag]  <= '0;
        out[free_tag]  <= 1'b0;
        q_wr           <= (q_wr + 1'b1) & cut.mask;
      end

      // Completions
      if (b_vld) begin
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
            c_st   <= b_last ? C_H01 : C_H2;
          end
          C_H2: begin
            c_tag <= h_tag;
            if (!hit) begin
              cpl_err.unexpected <= 1'b1;
            end
            else if (!c_ok) begin
              cpl_err.ur       <= c_ur;
              cpl_err.ca       <= c_ca;
              cpl_err.poisoned <= c_sc;
            end
            for (int t = 0; t < TAGS; t++) begin
              if (t_hit[t] && !c_ok) begin
                err[t]  <= 1'b1;
                done[t] <= 1'b1;
              end
              else if (t_hit[t] && b_last) begin  // its only DW
                got[t]  <= got[t] + cnt_t'(1);
                la[t]   <= la[t] + 5'd1;
                left[t] <= c_left;
                done[t] <= t_end[t];
              end
            end
            c_ptr <= got[h_tag] + cnt_t'(1);
            c_la  <= la[h_tag] + 5'd1;
            c_rem <= c_rem - cnt_t'(1);
            c_st  <= b_last ? C_H01 : ((hit & c_ok) ? C_DATA : C_DROP);
          end
          C_DATA: begin
            c_ptr <= c_ptr + cnt_t'(2);
            c_la  <= c_la + 5'd2;
            c_rem <= c_rem - cnt_t'(2);
            if (!b_last) begin  // its data goes out as it comes
              got[c_tag] <= c_ptr + cnt_t'(2);
            end
            if (b_last) begin
              got[c_tag]  <= c_ptr + ((c_rem > cnt_t'(1)) ? cnt_t'(2) : cnt_t'(1));
              la[c_tag]   <= c_la + ((c_rem > cnt_t'(1)) ? 5'd2 : 5'd1);
              left[c_tag] <= c_left;
              done[c_tag] <= (c_ptr + ((c_rem > cnt_t'(1)) ? cnt_t'(2) : cnt_t'(1)) >= len[c_tag]);
              c_st        <= C_H01;
            end
          end
          C_DROP: begin
            if (b_last) begin
              c_st <= C_H01;
            end
          end
          default: c_st <= C_H01;
        endcase
      end

      // data out
      hv <= fire_rd | fire_err | (hv & ~pop);
      if (fire_rd || fire_err) begin
        hv_last <= retire;
        hv_err  <= fire_err;
      end
      if (fire_rd) begin
        rptr <= last_row ? '0 : rptr + row_t'(1);
      end
      if (fire_err) begin
        rptr   <= '0;
        gen[h] <= gen[h] + 1'b1;
      end
      if (retire) begin
        live[h] <= 1'b0;
        q_rd    <= (q_rd + 1'b1) & cut.mask;
      end
      q_cnt <= q_cnt + (TW + 1)'(issue) - (TW + 1)'(retire);
    end
  end

`ifndef SYNTHESIS
  // the parameters: a tag is {gen, slot} in 5 bits (2.2.6.2: no Extended
  // Tag), so 2 to 16 slots with a gen bit at least; tags in turn and rows
  // by address bits, so powers of 2 (nit 11). The largest reads fill the
  // buffer with no more slots than tags
  initial begin : a_params
    if (TAGS < 2 || TAGS > 16 || (TAGS & (TAGS - 1)) != 0) begin
      $fatal(1, "dma_tags: TAGS (DMA_TAGS) %0d: a power of 2, 2 .. 16", TAGS);
    end
    if (MAX_DW < 2 || (MAX_DW & (MAX_DW - 1)) != 0) begin
      $fatal(1, "dma_tags: MAX_DW (DMA_RD_MAX_DW) %0d: a power of 2", MAX_DW);
    end
    if ((BUF_DW & (BUF_DW - 1)) != 0 || BUF_DW < 2 * MAX_DW || BUF_DW > TAGS * MAX_DW) begin
      $fatal(1,
             "dma_tags: BUF_DW (DMA_RD_BUF_BYTES / 4) %0d: a power of 2, 2 to TAGS reads of MAX_DW",
             BUF_DW);
    end
  end

  // the tag in turn is free: tags retire in request order
  always @(posedge clk or negedge rst_n) begin : a_tag_free
    assert (!(rst_n && issue && live[free_tag]))
    else begin
      $error("dma_tags: tag %0d issued while in use", free_tag);
    end
  end

  always @(posedge clk or negedge rst_n) begin : a_req
    assert (!(rst_n && issue && (req.dw < dma_dw_t'(2) || req.dw > (dma_dw_t'(2) << cut.sh)
                  || req.dw[0] || req.addr[2:0] != 3'd0)))
    else begin
      $error(
          "dma_tags: a request of %0d DWs at 0x%08h: 8-byte aligned, 2 .. %0d DWs (a slot), even",
          req.dw, req.addr, 2 << cut.sh);
    end
  end
`endif

`ifndef SYNTHESIS
  // GateMate block RAM has no read-first mode (4.build/README.md, "Block RAM
  // without read-first"): a row is read only once it is written
  always @(posedge clk or negedge rst_n) begin : a_mem_rw
    assert (!(rst_n && fire_rd && ((we0 && (wrow0 == rrow)) || (we1 && (wrow1 == rrow)))))
    else begin
      $error("dma_tags: a read meets a write, tag %0d row %0d", h, rptr);
    end
  end
`endif

endmodule : dma_tags

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
