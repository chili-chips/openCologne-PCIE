// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_cpl_gen: the MSI's order against the user's posted TLPs (2.4.1).
//   Two sources ask for the one vector: the DMA Writer, then the SOC, each
//   a clock after its posted TLP went into the TX queue. The MSI may not
//   start while a TLP queued before any of the requests it serves is still
//   queued. TLPs queued after every request never hold it.
//   Cases: a later TLP with no request; the SOC joining the DMA's waiting
//   request at each clock from its start to after its MSI.
//==========================================================================

module tb_cpl_gen
  import tl_pkg::*;
  import dll_pkg::*;
;
  logic clk = 1'b0, rst_n = 1'b0;
  always #(8 * 1ns / 2.0) clk = ~clk;

  logic cpl_ready, cpl_soon, int_req, int_rdy;
  tl_cpl_t cpl;
  err_msg_t msg;
  tl_msi_t msi;
  logic app_p_in, app_p_out;
  tx_src_t app_p_drop;
  msi_src_t int_src;
  axis_if #(.DATA_W(64), .USER_W($bits(tl_src_user_t))) m ();

  assign m.tready   = 1'b1;
  assign int_req    = int_src.rd | int_src.wr | int_src.soc;
  assign cpl        = '0;
  assign msg        = '0;
  assign app_p_drop = '0;
  assign msi        = '{enable: 1'b1, uaddr: '0, addr: 30'h100, data: 16'h5};

  cpl_gen dut (
      .clk        (clk),
      .rst_n      (rst_n),
      .id         (16'h0100),
      .cpl_req    (1'b0),
      .cpl        (cpl),
      .cpl_hold   (1'b0),
      .cpl_due    (1'b0),
      .cpl_ready  (cpl_ready),
      .cpl_soon   (cpl_soon),
      .msg        (msg),
      .msi        (msi),
      .bus_master (1'b1),
      .app_p_in   (app_p_in),
      .app_p_out  (app_p_out),
      .app_p_drop (app_p_drop),
      .int_req    (int_req),
      .int_src    (int_src),
      .int_rdy    (int_rdy),
      .m_axis_tlp (m)
  );

  // Stimulus: pulses set at the falling edge, taken at the next rising one
  logic put, take, ask_dma, ask_soc;

  // The requests: held until int_rdy, as pcie_core's users hold them
  logic dma_req, soc_req;
  always @(posedge clk) begin
    if (!rst_n) begin
      dma_req <= 1'b0;
      soc_req <= 1'b0;
    end
    else begin
      dma_req <= ask_dma | (dma_req & ~int_rdy);
      soc_req <= ask_soc | (soc_req & ~int_rdy);
    end
  end
  assign int_src = '{rd: 1'b0, wr: dma_req, wr_restart: 1'b0, soc: soc_req};
  assign app_p_in = put;
  assign app_p_out = take;

  // The model: in_q posted TLPs in the TX queue, ahead of them the ones
  // queued before the latest request. The queue keeps order, so that count
  // covers every older request too.
  int errors = 0;
  int model_errors = 0;  // the model's, below
  int in_q = 0, ahead = 0;
  int n_msi = 0, n_rdy = 0;
  int joins = 0;  // a source joined a waiting request: the case under test
  int later = 0;  // an MSI went past a TLP queued after its requests
  msi_src_t asked;

  always @(posedge clk) begin
    if (!rst_n) begin
      in_q  <= 0;
      ahead <= 0;
      asked <= '0;
      n_msi <= 0;
      n_rdy <= 0;
    end
    else begin
      in_q  <= in_q + int'(app_p_in) - int'(app_p_out);
      asked <= int_src;
      if ((int_src & ~asked) != '0) begin
        ahead <= in_q + int'(app_p_in) - int'(app_p_out);
        if (dut.msi_armed) begin
          joins <= joins + 1;
        end
      end
      else if (app_p_out && (ahead != 0)) begin
        ahead <= ahead - 1;
      end
      if (int_rdy) begin
        n_rdy <= n_rdy + 1;
        if (ahead != 0) begin
          model_errors <= model_errors + 1;
          $display("ERROR %0t: the MSI starts with %0d posted TLP(s) of its requests still queued", $time,
                   ahead);
        end
        if (in_q != 0) begin
          later <= later + 1;
        end
      end
      if (cpl_ready && !cpl_soon) begin  // cpl_soon includes cpl_ready
        model_errors <= model_errors + 1;
        $display("ERROR %0t: cpl_ready without cpl_soon", $time);
      end
      if (m.tvalid && tl_src_user_t'(m.tuser).first) begin
        n_msi <= n_msi + 1;
      end
    end
  end

  task automatic clocks(input int n);
    repeat (n) @(negedge clk);
  endtask

  typedef enum {PUT, TAKE, ASK_SOC} pulse_e;
  task automatic pulse(input pulse_e p);
    @(negedge clk);
    unique case (p)
      PUT:     put = 1'b1;
      TAKE:    take = 1'b1;
      ASK_SOC: ask_soc = 1'b1;
    endcase
    @(negedge clk);
    unique case (p)
      PUT:     put = 1'b0;
      TAKE:    take = 1'b0;
      ASK_SOC: ask_soc = 1'b0;
    endcase
  endtask

  task automatic reset();
    @(negedge clk) rst_n = 1'b0;
    clocks(3);
    rst_n = 1'b1;
    clocks(2);
  endtask

  // Each case ends with every request served and the queue empty: one MSI,
  // or two when the second request came after the first MSI (two 0)
  task automatic done(input string name, input bit two);
    int msis;
    clocks(10);
    msis = (two && (n_rdy == 2)) ? 2 : 1;
    if (int_src != '0 || in_q != 0 || n_msi != msis || n_rdy != msis) begin
      errors++;
      $display("ERROR %s: int_src %b, %0d queued, %0d MSI(s) for %0d int_rdy, %0d expected", name, int_src,
               in_q, n_msi, n_rdy, msis);
    end
    else begin
      $display("%s: %0d MSI(s)", name, n_msi);
    end
  endtask

  initial begin
    {put, take, ask_dma, ask_soc} = '0;
    clocks(4);
    reset();

    // A later TLP with no request of its own does not hold the MSI
    pulse(PUT);  // A: the DMA's MemWr
    @(negedge clk) ask_dma = 1'b1;
    @(negedge clk) ask_dma = 1'b0;
    pulse(PUT);  // B: queued after the request
    pulse(TAKE);  // A leaves: the MSI goes, B still queued
    clocks(6);
    pulse(TAKE);
    done("a later TLP", 1'b0);

    // The SOC joins d clocks after the DMA asked. Its MWr (B) leaves last:
    // an MSI that serves its request must wait for it.
    for (int d = 0; d < 16; d++) begin
      reset();
      pulse(PUT);  // A
      @(negedge clk) ask_dma = 1'b1;
      @(negedge clk) ask_dma = 1'b0;
      fork
        begin
          clocks(d);
          pulse(PUT);  // B
          pulse(ASK_SOC);
        end
        begin
          clocks(10);
          pulse(TAKE);  // A leaves
        end
      join
      clocks(8);
      pulse(TAKE);  // B leaves
      // The SOC joined in time, or asked after the DMA's MSI: one MSI more
      done($sformatf("the SOC joins after %0d clock(s)", d), 1'b1);
    end

    $display("tb_cpl_gen: %0d join(s) of a waiting request, %0d MSI(s) past a later TLP", joins, later);
    if (joins == 0) begin
      errors++;
      $display("ERROR: no source joined a waiting request");
    end
    if (later == 0) begin
      errors++;
      $display("ERROR: no MSI went past a TLP queued after its request");
    end
    errors += model_errors;
    $display("=== SUMMARY: %0d errors ===", errors);
    if (errors == 0) $display("TEST PASSED");
    else $display("TEST FAILED");
    $finish;
  end
endmodule : tb_cpl_gen

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Jan 1, 2027
// -----------------------------------------------------------------------------
