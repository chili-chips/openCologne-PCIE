// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tlp_queue: a queue for TLPs in a block RAM. A TLP is written word by word, and
//   can be read once it is committed, whole. Its reader sees the next word at
//   the RAM's output, with no register behind it.
//
//   GUARD_FULL 1: a word that would not fit is lost (full), and with it its
//   TLP: its commit is refused (drop), the words written go, and the queue
//   stays whole. 0: for a writer that never writes into a full queue (it counts the
//   room itself, as the TL's TX side does): the write enable then comes
//   straight from we, without the pointer compare, which was a critical path.
//   Simulation checks that such a writer never meets full.
//==========================================================================

module tlp_queue #(
    parameter int ADDR_W     = 7,
    parameter int W          = 80,
    parameter bit GUARD_FULL = 1'b1
) (
    input logic clk,
    input logic rst_n,

    input  logic         we,
    input  logic         start,   // with we: the word is a TLP's first, what is not committed goes
    input  logic [W-1:0] wdata,   // from flops: the RAM sits far from any logic
    input  logic         commit,  // all up to and with this clock's word may be read
    output logic         full,    // ... the word would not fit, and is lost
    output logic         drop,    // ... the commit of a TLP that lost a word: refused

    input  logic         pop,    // only while valid
    output logic         valid,  // head is a word of a committed TLP, and so are all up to its last
    // checkrtl: data, the RAM's read register (no reset); looked at only while valid
    (* checkrtl_data *)
    output logic [W-1:0] head,   // straight from the RAM
    output logic         empty   // no word at all, also none that is not committed
);

  logic [W-1:0] mem[1 << ADDR_W];

  logic [ADDR_W-1:0] wr_ptr, wr_addr, wr_next;
  logic [ADDR_W-1:0] commit_ptr;
  logic [ADDR_W-1:0] rd_ptr, rd_next;
  logic write;
  logic lost;  // the TLP being written lost a word (GUARD_FULL)
  logic lost_now;  // ... with this clock's word

  assign wr_addr  = start ? commit_ptr : wr_ptr;
  assign full     = (wr_addr + 1'b1 == rd_ptr);
  assign write    = GUARD_FULL ? (we & ~full)   : we;
  assign wr_next  = write      ? wr_addr + 1'b1 : wr_addr;
  assign empty    = (rd_ptr == wr_ptr);
  assign rd_next  = pop ? rd_ptr + 1'b1 : rd_ptr;
  assign lost_now = GUARD_FULL & ((lost & ~(we & start)) | (we & full));
  assign drop     = commit & lost_now;

  // GateMate block RAM has no read-first mode: a read that meets a write of the
  // same word reads X here, as it does in the RAM (4.build/README.md, "Block RAM
  // without read-first"). Such a word is not committed yet, so head is not valid
  always_ff @(posedge clk) begin
    if (write) begin
      mem[wr_addr] <= wdata;
    end
    head <= (write & (wr_addr == rd_next)) ? 'x : mem[rd_next];
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_ptr     <= '0;
      commit_ptr <= '0;
      rd_ptr     <= '0;
      valid      <= 1'b0;
      lost       <= 1'b0;
    end
    else begin
      if (drop) begin  // the TLP goes whole: its words are written over
        wr_ptr <= commit_ptr;
      end
      else if (we) begin
        wr_ptr <= wr_next;
      end
      if (commit && !drop) begin
        commit_ptr <= we ? wr_next : wr_ptr;
      end
      lost   <= lost_now & ~commit;
      rd_ptr <= rd_next;
      valid  <= (rd_next != commit_ptr);
    end
  end

`ifndef SYNTHESIS
  always @(posedge clk or negedge rst_n) begin : a_full
    if (rst_n && !GUARD_FULL) begin
      assert (!(we && full))
      else begin
        $error("tlp_queue: a word is written into a full queue, and the queue is lost");
      end
    end
  end
`endif

endmodule : tlp_queue

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
