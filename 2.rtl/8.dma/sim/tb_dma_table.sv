// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_table: dma_table, its table and its cut, against a model of LitePCIe's
//   rules. Phases as the driver runs them: a table reset, Prog mode and
//   descriptors pushed (some into a running engine, some past a full
//   table), then Loop mode or not; max_bytes 128, 256 or 512 a phase. The
//   engine takes the pieces with random back-pressure and retires each
//   descriptor after its last piece, a random while later, in order.
//   Checked every clock: each piece against the model's head descriptor
//   (cut at each multiple of max_bytes; some descriptors start off a page),
//   the level, and the loop status after each retirement.
//   With PLUS_DMA_ADDR64 (top_pkg; run-table.sh --addr64) the addresses are
//   64-bit (below 2^60), address [63:32] written with table_we, some
//   descriptors across 4 GB; without, table_we's value is random and must
//   be ignored.
//==========================================================================

module tb_dma_table;
  import top_pkg::*;
  import dma_pkg::*;
  import rnd_pkg::*;

  localparam int CLK_PERIOD = 10;
  localparam int DEPTH = 256;
  localparam int LW = $clog2(DEPTH + 1);

  int unsigned seed = 1;
  int          n_phases = 60;

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;

  always #(CLK_PERIOD / 2 * 1ns) clk = ~clk;

  logic   [31:0] value_hi = '0;
  logic   [31:0] value_lo = '0;
  logic   [31:0] addr_msb = '0;
  logic          we_stb = 1'b0;
  logic          loop_prog_n = 1'b0;
  logic          reset_stb = 1'b0;

  // the registers on the DUT's struct; enable is the engine's
  dma_chan_ctl_t ctl;

  assign ctl = '{
          value_hi: value_hi,
          value_lo: value_lo,
          addr_msb: addr_msb,
          we_stb: we_stb,
          loop_prog_n: loop_prog_n,
          reset_stb: reset_stb,
          enable: 1'b1
      };

  logic   [31:0] loop_status;
  logic [LW-1:0] level;
  logic          retire = 1'b0;
  logic          retire_first = 1'b0;
  logic   [12:0] max_bytes = 13'd128;
  logic          pc_vld;
  logic          pc_rdy;
  dma_addr_t     pc_addr;
  logic   [ 9:0] pc_words;
  logic          pc_last;
  logic          pc_irq_dis;
  logic          pc_first;
  logic          eng_en = 1'b0;  // the engine takes requests
  logic          rdy_rand = 1'b0;

  axis_if #(.DATA_W(DMA_PIECE_W)) pc ();  // the DUT's pieces, on the bench's flat signals
  dma_piece_t pc_w;

  assign pc_w       = dma_piece_t'(pc.tdata);
  assign pc_vld     = pc.tvalid;
  assign pc_addr    = pc_w.addr;
  assign pc_words   = pc_w.words;
  assign pc_last    = pc_w.last;
  assign pc_irq_dis = pc_w.irq_dis;
  assign pc_first   = pc_w.first;
  assign pc.tready  = pc_rdy;

  dma_table #(
      .DEPTH (DEPTH)
  ) u_table (
      .clk           (clk),
      .rst_n         (rst_n),
      .max_bytes     (max_bytes),
      .ctl           (ctl),
      .loop_status   (loop_status),
      .level         (level),
      .m_axis_pc     (pc),
      .retire        (retire),
      .retire_first  (retire_first)
  );

  assign pc_rdy = eng_en & rdy_rand;

  // ---- The model -----------------------------------------------------------

  typedef struct {
    dma_addr_t   addr;
    int          len;
    bit          irq_dis;
    bit          first;
  } desc_t;

  desc_t model[$];  // the table, head first
  int    off = 0;  // bytes of the head out
  bit    ret_q[$];  // first flags of descriptors done, not retired yet
  int    m_idx = 0;
  int    m_cnt = 0;
  bit    m_loop_first = 1;
  int    errors = 0;
  int    n_req = 0;
  int    n_ret = 0;
  int    n_push = 0;
  int    n_lost = 0;
  int    n_short = 0;  // descriptors of 0 to 7 bytes, dropped
  int    n_cross = 0;  // descriptors across 4 GB

  always @(posedge clk) begin
    if (rst_n) begin
      // what the last clock did shows now
      if (level !== LW'(model.size())) begin
        $error("level %0d, model %0d", level, model.size());
        errors++;
      end
      if (loop_status !== {16'(m_cnt), 16'(m_idx)}) begin
        $error("loop status count %0d index %0d, model %0d %0d", loop_status[31:16], loop_status[15:0], m_cnt,
               m_idx);
        errors++;
      end

      if (reset_stb) begin
        model.delete();
        off = 0;
        ret_q.delete();
        m_idx = 0;
        m_cnt = 0;
        m_loop_first = 1;
      end
      else begin
        automatic int size_before = model.size();
        automatic bit first_if_pushed = (size_before == 0);
        // retirement
        if (retire) begin
          if (loop_prog_n && retire_first) begin
            m_idx = 0;
            if (!m_loop_first) m_cnt = (m_cnt + 1) % 65536;
          end
          else begin
            if (m_idx == 65535) m_cnt = (m_cnt + 1) % 65536;
            m_idx = (m_idx + 1) % 65536;
          end
          m_loop_first = 0;
          n_ret++;
        end
        // a piece
        if (pc_vld && pc_rdy) begin
          if (model.size() == 0) begin
            $error("a piece from an empty table");
            errors++;
          end
          else begin
            automatic desc_t d = model[0];
            automatic int    left = d.len - off;
            // up to the next multiple of max_bytes
            automatic int    room = int'(max_bytes) - int'((d.addr + dma_addr_t'(off)) % dma_addr_t'(max_bytes));
            automatic int    n = (left < room) ? left : room;
            automatic bit    last = (left <= room);
            if (pc_addr !== d.addr + dma_addr_t'(off) || 8 * int'(pc_words) != n || pc_last !== last
                || pc_irq_dis !== d.irq_dis || pc_first !== d.first) begin
              $error("piece: addr %h %0d bytes last %0d; expected %h %0d %0d", pc_addr, 8 * pc_words,
                     pc_last, d.addr + dma_addr_t'(off), n, last);
              errors++;
            end
            n_req++;
            off += n;
            if (last) begin
              void'(model.pop_front());
              off = 0;
              ret_q.push_back(d.first);
              if (loop_prog_n) model.push_back(d);
            end
          end
        end
        // a CSR push, Prog mode
        if (we_stb && !loop_prog_n) begin
          if (size_before == DEPTH) begin  // a full table: lost, as in LitePCIe
            n_lost++;
          end
          else if (value_hi[23:0] < 24'd8) begin  // under one 64-bit word: dropped (S6)
            n_short++;
          end
          else begin
            automatic desc_t d;
            d.addr     = dma_addr_t'({PLUS_DMA_ADDR64 ? addr_msb : 32'h0, value_lo});
            d.len      = int'(value_hi[23:0]);
            d.irq_dis  = value_hi[24];
            d.first    = first_if_pushed;
            model.push_back(d);
            n_push++;
          end
        end
      end
    end
  end

  // the engine: random back-pressure; retirement a random while after the last request, in order
  always @(posedge clk) begin
    rdy_rand <= (urnd() % 3) != 0;
    retire   <= 1'b0;
    if (!reset_stb && !retire && ret_q.size() != 0 && (urnd() % 4) == 0) begin
      retire       <= 1'b1;
      retire_first <= ret_q[0];
      void'(ret_q.pop_front());
    end
  end

  // ---- The driver --------------------------------------------------------------

  // the driver's three writes: value_hi, value_lo, then table_we with address
  // [63:32] (0 from a 32-bit driver; random here then, which must not matter)
  task automatic csr_push(input logic [63:0] a, input int len, input bit irq_dis, input bit last_dis);
    value_hi <= {6'd0, last_dis, irq_dis, 24'(len)};
    @(posedge clk);
    value_lo <= a[31:0];
    @(posedge clk);
    we_stb   <= 1'b1;
    addr_msb <= PLUS_DMA_ADDR64 ? a[63:32] : urnd();
    if (PLUS_DMA_ADDR64 && (a[63:32] != (a + 64'(len) - 64'd1) >> 32)) n_cross++;
    @(posedge clk);
    we_stb <= 1'b0;
  endtask

  // a page-aligned buffer, or one in 4 at any 8-byte address (a short first
  // piece); 64-bit: some above 4 GB, some just below a 4 GB boundary, so a
  // descriptor longer than 4 or 8 KB crosses it
  function automatic logic [63:0] rnd_addr();
    logic [63:0] a = 64'((urnd() % 32'h10000) * 4096);
    if ((urnd() % 4) == 0) a += 64'(8 * (urnd() % 512));
    if (PLUS_DMA_ADDR64) begin
      unique case (urnd() % 4)
        1: a[63:32] = 32'(1 + urnd() % 15);
        2: a[63:32] = urnd() % 32'h0FFF_FFFF;  // below 2^60: the table keeps 60 bits
        3: a = {32'(1 + urnd() % 15), 32'h0} - 64'(4096 * (1 + urnd() % 2));
        default: ;
      endcase
    end
    return a;
  endfunction

  task automatic phase();
    automatic int n = 1 + urnd() % 40;
    automatic bit loop = urnd() % 2;
    automatic bit run_early = (urnd() % 3) == 0;  // the engine runs while descriptors are pushed
    eng_en <= 1'b0;
    repeat (3) @(posedge clk);
    reset_stb <= 1'b1;
    @(posedge clk);
    reset_stb   <= 1'b0;
    // the driver's next table_we comes three register writes later, each a
    // MemWr TLP of two beats: the table (a CC_FIFO_40K) is ready again by then
    repeat (4) @(posedge clk);
    loop_prog_n <= 1'b0;
    max_bytes   <= 13'(128 << (urnd() % 3));
    @(posedge clk);
    if (run_early) eng_en <= 1'b1;
    if ((urnd() % 8) == 0) n = DEPTH + 3;  // past a full table
    for (int i = 0; i < n; i++) begin
      // now and then one of 0 to 7 bytes: the table must drop it, never make a
      // piece of 0 words (Length 0 is 1024 DW, 2.2.2)
      csr_push(rnd_addr(), ((urnd() % 16) == 0) ? urnd() % 8 : 8 * (1 + urnd() % 1024), urnd() % 2, urnd() % 2);
    end
    loop_prog_n <= loop;
    @(posedge clk);
    eng_en <= 1'b1;
    repeat (200 + urnd() % 3000) @(posedge clk);
  endtask

  initial begin
    if ($value$plusargs("seed=%d", seed)) begin
    end
    if ($value$plusargs("phases=%d", n_phases)) begin
    end
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
    repeat (n_phases) phase();
    $display("tb_dma_table: seed %0d, %0d phases, %0d descriptors pushed (%0d lost to a full table), %0d pieces, %0d retired",
             seed, n_phases, n_push, n_lost, n_req, n_ret);
    $display("tb_dma_table: %0d-bit addresses, %0d descriptors across 4 GB, %0d of 0 to 7 bytes dropped", DMA_ADDR_W,
             n_cross, n_short);
    if (n_phases >= 10 && n_short == 0) begin
      $error("no descriptor of 0 to 7 bytes was pushed");
      errors++;
    end
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_dma_table

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
