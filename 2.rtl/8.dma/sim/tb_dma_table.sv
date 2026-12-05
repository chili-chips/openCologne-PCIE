// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_table: dma_table and dma_splitter against a model of LitePCIe's
//   rules. Phases as the driver runs them: a table reset, Prog mode and
//   descriptors pushed (some into a running engine, some past a full
//   table), then Loop mode or not; max_bytes 128, 256 or 512 a phase. The
//   engine takes the requests with random back-pressure and retires each
//   descriptor after its last request, a random while later, in order.
//   Checked every clock: each request against the model's head descriptor,
//   the level, and the loop status after each retirement.
//==========================================================================

module tb_dma_table;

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
  logic          we_stb = 1'b0;
  logic          loop_prog_n = 1'b0;
  logic          reset_stb = 1'b0;
  logic   [31:0] loop_status;
  logic [LW-1:0] level;
  logic          desc_vld;
  logic          desc_rdy;
  logic   [31:0] desc_addr;
  logic   [23:0] desc_len;
  logic          desc_irq_dis;
  logic          desc_last_dis;
  logic          desc_first;
  logic          retire = 1'b0;
  logic          retire_first = 1'b0;
  logic   [12:0] max_bytes = 13'd128;
  logic          req_vld;
  logic          req_rdy;
  logic   [31:0] req_addr;
  logic   [12:0] req_len;
  logic          req_first;
  logic          req_last;
  logic          req_irq_dis;
  logic          req_last_dis;
  logic          req_desc_first;
  logic          eng_en = 1'b0;  // the engine takes requests
  logic          rdy_rand = 1'b0;

  dma_table #(
      .DEPTH (DEPTH)
  ) u_table (
      .clk           (clk),
      .rst_n         (rst_n),
      .value_hi      (value_hi),
      .value_lo      (value_lo),
      .we_stb        (we_stb),
      .loop_prog_n   (loop_prog_n),
      .reset_stb     (reset_stb),
      .loop_status   (loop_status),
      .level         (level),
      .desc_vld      (desc_vld),
      .desc_rdy      (desc_rdy),
      .desc_addr     (desc_addr),
      .desc_len      (desc_len),
      .desc_irq_dis  (desc_irq_dis),
      .desc_last_dis (desc_last_dis),
      .desc_first    (desc_first),
      .retire        (retire),
      .retire_first  (retire_first)
  );

  dma_splitter u_split (
      .clk            (clk),
      .rst_n          (rst_n),
      .clr            (reset_stb),
      .max_bytes      (max_bytes),
      .desc_vld       (desc_vld),
      .desc_rdy       (desc_rdy),
      .desc_addr      (desc_addr),
      .desc_len       (desc_len),
      .desc_irq_dis   (desc_irq_dis),
      .desc_last_dis  (desc_last_dis),
      .desc_first     (desc_first),
      .req_vld        (req_vld),
      .req_rdy        (req_rdy),
      .req_addr       (req_addr),
      .req_len        (req_len),
      .req_first      (req_first),
      .req_last       (req_last),
      .req_irq_dis    (req_irq_dis),
      .req_last_dis   (req_last_dis),
      .req_desc_first (req_desc_first)
  );

  assign req_rdy = eng_en & rdy_rand;

  // ---- The model -----------------------------------------------------------

  typedef struct {
    logic [31:0] addr;
    int          len;
    bit          irq_dis;
    bit          last_dis;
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
        // a request
        if (req_vld && req_rdy) begin
          if (model.size() == 0) begin
            $error("a request from an empty table");
            errors++;
          end
          else begin
            automatic desc_t d = model[0];
            automatic int    left = d.len - off;
            automatic int    n = (left < int'(max_bytes)) ? left : int'(max_bytes);
            automatic bit    last = (left <= int'(max_bytes));
            if (req_addr !== d.addr + 32'(off) || int'(req_len) != n || req_first !== (off == 0)
                || req_last !== last || req_irq_dis !== d.irq_dis || req_last_dis !== d.last_dis
                || req_desc_first !== d.first) begin
              $error("request: addr %h len %0d first %0d last %0d; expected %h %0d %0d %0d", req_addr, req_len,
                     req_first, req_last, d.addr + 32'(off), n, off == 0, last);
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
          else begin
            automatic desc_t d;
            d.addr     = value_lo;
            d.len      = int'(value_hi[23:0]);
            d.irq_dis  = value_hi[24];
            d.last_dis = value_hi[25];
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
    rdy_rand <= ($urandom % 3) != 0;
    retire   <= 1'b0;
    if (!reset_stb && !retire && ret_q.size() != 0 && ($urandom % 4) == 0) begin
      retire       <= 1'b1;
      retire_first <= ret_q[0];
      void'(ret_q.pop_front());
    end
  end

  // ---- The driver --------------------------------------------------------------

  task automatic csr_push(input logic [31:0] a, input int len, input bit irq_dis, input bit last_dis);
    value_hi <= {6'd0, last_dis, irq_dis, 24'(len)};
    @(posedge clk);
    value_lo <= a;
    @(posedge clk);
    we_stb <= 1'b1;
    @(posedge clk);
    we_stb <= 1'b0;
  endtask

  task automatic phase();
    automatic int n = 1 + $urandom % 40;
    automatic bit loop = $urandom % 2;
    automatic bit run_early = ($urandom % 3) == 0;  // the engine runs while descriptors are pushed
    eng_en <= 1'b0;
    repeat (3) @(posedge clk);
    reset_stb <= 1'b1;
    @(posedge clk);
    reset_stb   <= 1'b0;
    loop_prog_n <= 1'b0;
    max_bytes   <= 13'(128 << ($urandom % 3));
    @(posedge clk);
    if (run_early) eng_en <= 1'b1;
    if (($urandom % 8) == 0) n = DEPTH + 3;  // past a full table
    for (int i = 0; i < n; i++) begin
      csr_push(32'(($urandom % 32'h10000) * 4096), 8 * (1 + $urandom % 1024), $urandom % 2, $urandom % 2);
    end
    loop_prog_n <= loop;
    @(posedge clk);
    eng_en <= 1'b1;
    repeat (200 + $urandom % 3000) @(posedge clk);
  endtask

  initial begin
    if ($value$plusargs("seed=%d", seed)) begin
    end
    if ($value$plusargs("phases=%d", n_phases)) begin
    end
    process::self().srandom(seed);
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
    repeat (n_phases) phase();
    $display("tb_dma_table: seed %0d, %0d phases, %0d descriptors pushed (%0d lost to a full table), %0d requests, %0d retired",
             seed, n_phases, n_push, n_lost, n_req, n_ret);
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
