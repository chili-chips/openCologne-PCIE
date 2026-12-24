// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_writer: a stream to host memory. A port of LitePCIe's
//   LitePCIeDMAWriter (frontend/dma.py, BSD-2).
//
//   Writes: the stream fills a FIFO of FIFO_DEPTH 64-bit words (4 KB at
//   DMA_FIFO_DEPTH 512). Each piece from dma_table (at most MPS) goes out as one
//   MemWr (dma_tx) once the FIFO holds all its data, so it never waits in
//   the middle.
//
//   Done: after a descriptor's last MemWr sends its last beat, the table
//   retires it. An IRQ pulses unless irq_disable. The MemWr is then in the
//   TL's queue, ahead of any MSI the IRQ brings.
//
//   Disable: the stream is taken and dropped, and the FIFO emptied once
//   idle. A MemWr sending its data ends first; one still waiting for dma_tx
//   is withdrawn. idle: no MemWr under way (the driver reads it in
//   writer_enable bit 1).
//
//   The stream is data only. LitePCIe's stream last (an early end of a
//   descriptor, with last_disable 0) is left out: its driver always sets
//   last_disable.
//==========================================================================

module dma_writer
  import top_pkg::*;
  import dma_pkg::*;
#(
    parameter int FIFO_DEPTH = DMA_FIFO_DEPTH
) (
    input  logic   clk,
    input  logic   rst_n,
    input  logic   enable,
    input  logic   clr,           // table reset
    output logic   idle,

    // the next piece of the table's head (dma_table: dma_piece_t)
    axis_if.slave  s_axis_pc,
    output logic   retire,
    output logic   retire_first,
    output logic   irq,

    // the stream in (dma_word_t)
    axis_if.slave  s_axis_dma,

    // dma_tx: the MemWr (dma_req_t), then its data words (dma_word_t)
    axis_if.master m_axis_wr,
    axis_if.master m_axis_wd
);

  localparam int LW = $clog2(FIFO_DEPTH + 3);

  // the streams' words
  dma_piece_t pc;
  dma_req_t   wr;

  assign pc              = dma_piece_t'(s_axis_pc.tdata);

  // a word a beat: no tkeep, tuser or tlast
  assign m_axis_wr.tdata = DMA_REQ_W'(wr);
  assign m_axis_wr.tkeep = '1;
  assign m_axis_wr.tuser = '0;
  assign m_axis_wr.tlast = 1'b1;
  assign m_axis_wd.tkeep = '1;
  assign m_axis_wd.tuser = '0;
  assign m_axis_wd.tlast = 1'b1;


  // the FIFO's streams: data words, tdata only
  axis_if #(
      .DATA_W (64),
      .USER_W (1)
  ) f_in ();
  axis_if #(
      .DATA_W (64),
      .USER_W (1)
  ) f_out ();
  logic [LW-1:0] f_level;
  logic          f_clr;  // disabled and idle: empty the FIFO

  dma_fifo #(
      .W     (64),
      .DEPTH (FIFO_DEPTH)
  ) u_fifo (
      .clk    (clk),
      .rst_n  (rst_n),
      .clr    (f_clr),
      .s_axis (f_in),
      .m_axis (f_out),
      .level  (f_level)
  );

  assign f_in.tvalid       = s_axis_dma.tvalid & enable;
  assign f_in.tdata        = s_axis_dma.tdata;
  assign f_in.tkeep        = '1;
  assign f_in.tuser        = '0;
  assign f_in.tlast        = 1'b1;
  assign s_axis_dma.tready = enable ? f_in.tready : 1'b1;  // disabled: dropped
  assign m_axis_wd.tdata   = f_out.tdata;

  logic  unused_last;  // a word a beat: tlast is not read
  assign unused_last = f_out.tlast;

  typedef enum logic [1:0] {
    W_IDLE = 2'd0,
    W_CMD  = 2'd1,  // the MemWr's header, until dma_tx takes it
    W_DATA = 2'd2   // its data words
  } w_state_e;

  w_state_e st;
  logic [9:0] left;  // the piece's 64-bit words still to send
  logic beat;

  // The piece under way, held from its start. A table reset (the driver's
  // stop) changes what the table shows, but not this MemWr.
  dma_addr_t c_addr;
  logic [9:0] c_words;
  logic c_last;
  logic c_irq_dis;
  logic c_desc_first;
  logic c_gone;  // the table was reset under it: it neither advances the table nor retires

  assign f_clr            = ~enable & (st == W_IDLE);
  // withdrawn with enable, in the same clock: a MemWr dma_tx took as the
  // Writer left W_CMD would wait for its data for ever
  assign m_axis_wr.tvalid = (st == W_CMD) & enable;
  assign wr.addr          = c_addr;
  assign wr.dw            = dma_dw_t'({c_words, 1'b0});
  assign m_axis_wd.tvalid = (st == W_DATA) & f_out.tvalid;
  assign f_out.tready     = (st == W_DATA) & m_axis_wd.tready;
  assign beat             = m_axis_wd.tvalid & m_axis_wd.tready;
  // the piece's last beat: the next one
  assign s_axis_pc.tready = beat & (left == 10'd1) & ~c_gone & ~clr;
  assign retire           = s_axis_pc.tready & c_last;
  assign retire_first     = c_desc_first;
  assign irq              = retire & ~c_irq_dis;
  assign idle             = (st == W_IDLE);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st           <= W_IDLE;
      left         <= '0;
      c_addr       <= '0;
      c_words      <= '0;
      c_last       <= 1'b0;
      c_irq_dis    <= 1'b0;
      c_desc_first <= 1'b0;
      c_gone       <= 1'b0;
    end
    else begin
      if (clr && (st != W_IDLE)) begin
        c_gone <= 1'b1;
      end
      unique case (st)
        W_IDLE: begin
          if (enable && s_axis_pc.tvalid && !clr && (13'(f_level) >= 13'(pc.words))) begin
            st           <= W_CMD;
            c_addr       <= pc.addr;
            c_words      <= pc.words;
            c_last       <= pc.last;
            c_irq_dis    <= pc.irq_dis;
            c_desc_first <= pc.first;
            c_gone       <= 1'b0;
          end
        end
        W_CMD: begin
          if (!enable) begin  // withdrawn: dma_tx has not taken it
            st <= W_IDLE;
          end
          else if (m_axis_wr.tready) begin
            st   <= W_DATA;
            left <= c_words;
          end
        end
        W_DATA: begin
          if (beat) begin
            left <= left - 10'd1;
            if (left == 10'd1) begin
              st <= W_IDLE;
            end
          end
        end
        default: st <= W_IDLE;
      endcase
    end
  end

endmodule : dma_writer

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
