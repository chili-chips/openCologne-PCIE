// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   CSR wrapper for the PeakRDL-generated CSR.
//
//   Bridges the SOC bus (soc_if) to the "passthrough" CPU interface of the
//   register block that PeakRDL-regblock generates out of
//   4.build/csr_build/csr.rdl:
//
//     soc_if                  soc_csr                 csr (generated)
//     ------                  -------                 ---------------
//     vld        ---------->  req launcher  ------->  s_cpuif_req
//     we         ---------->  byte -> biten ------->  s_cpuif_wr_biten
//     rdy        <----------  ack capture   <-------  s_cpuif_*_ack
//
//   The CPU keeps vld asserted until it sees rdy, whereas the passthrough
//   interface samples s_cpuif_req on every clock edge. The request must
//   therefore be launched for exactly one cycle and then held off until the
//   register block acknowledges it -- that is all the busy / ready
//   handshake below does.
//==========================================================================

module soc_csr
  import soc_pkg::*;
  import csr_pkg::*;
#(
    // 1 (default): read data and rdy registered, 1 cycle after the request.
    // 0 (experimental): straight from the read mux, in the request cycle.
    parameter bit RD_FLOP = 1'b1
) (
    // the SOC bus, already decoded for this slave: vld only for the CSR
    // window; addr[CSR_MIN_ADDR_WIDTH-1:2] is the CSR word index
    soc_if.SLV        bus,

    // Hardware side of the register block
    input  csr__in_t  csr_in,
    output csr__out_t csr_out
);

  logic                          cpuif_req;
  logic [                  31:0] cpuif_wr_biten;
  logic                          cpuif_rd_ack;
  logic                          cpuif_wr_ack;
  logic [                  31:0] cpuif_rd_data;
  logic                          cpuif_ack;
  logic                          cpuif_done;
  logic                          csr_busy;
  logic                          rdy;  // -> bus.rdy
  logic [    CSR_DATA_WIDTH-1:0] rdat;  // -> bus.rdat
  logic [CSR_MIN_ADDR_WIDTH-1:0] cpuif_addr;  // the byte address in the register file

  // we is one bit per byte, s_cpuif_wr_biten one bit per bit
  assign cpuif_wr_biten[31:24] = bus.we[3] ? '1 : '0;
  assign cpuif_wr_biten[23:16] = bus.we[2] ? '1 : '0;
  assign cpuif_wr_biten[15:8]  = bus.we[1] ? '1 : '0;
  assign cpuif_wr_biten[7:0]   = bus.we[0] ? '1 : '0;

  assign cpuif_ack             = cpuif_rd_ack | cpuif_wr_ack;

  // PeakRDL-regblock answers in the SAME cycle as the request when the block
  // has no external or buffered registers: decoded_req is combinational from
  // cpuif_req, and both the ack and the read data come straight back out of
  // the always_comb readback mux. Waiting a cycle for the ack therefore hangs
  // the bus forever, so the acknowledge is accepted either in the request
  // cycle or in any later one.
  assign cpuif_done            = cpuif_ack & (cpuif_req | csr_busy);

  always_ff @(posedge bus.clk or negedge bus.arst_n) begin
    if (!bus.arst_n) begin
      csr_busy <= 1'b0;
    end
    else begin
      // Outstanding only if the request was not answered straight away
      if (cpuif_req && !cpuif_ack) begin
        csr_busy <= 1'b1;
      end

      if (cpuif_done) begin
        csr_busy <= 1'b0;
      end
    end
  end

  generate
    if (RD_FLOP == 1'b1) begin : g_rd_flop
      // One request per CPU access: not while one is outstanding (csr_busy),
      // and not in the cycle the CPU is being told rdy -- vld is still high
      // there and would otherwise start a second, spurious transaction.
      assign cpuif_req = bus.vld & ~csr_busy & ~rdy;

      always_ff @(posedge bus.clk or negedge bus.arst_n) begin
        if (!bus.arst_n) begin
          rdy  <= 1'b0;
          rdat <= '0;
        end
        else begin
          rdy <= 1'b0;
          if (cpuif_done) begin
            rdy  <= 1'b1;
            rdat <= cpuif_rd_data;
          end
        end
      end
    end
    else begin : g_rd_comb
      // The CPU sees rdy in the request cycle and drops vld after it, so no
      // cycle with a stale request follows.
      assign cpuif_req = bus.vld & ~csr_busy;
      assign rdy       = cpuif_done;
      assign rdat      = cpuif_rd_data;
    end
  endgenerate

  assign bus.rdy  = rdy;
  assign bus.rdat = rdat;


  // the register map (csr.rdl) must fit in the address bits decoded here
  if (CSR_SIZE > (1 << CSR_MIN_ADDR_WIDTH)) begin : gen_csr_size_check
    $error("csr.rdl: CSR_SIZE exceeds the CSR_MIN_ADDR_WIDTH address bits of soc_csr");
  end


  logic  cpuif_req_is_wr;  // a write: any byte enable
  assign cpuif_req_is_wr = |bus.we;
  assign cpuif_addr      = {bus.addr[CSR_MIN_ADDR_WIDTH-1:SOC_ADDRL], 2'b00};

  csr u_csr (
      .clk    (bus.clk),
      .arst_n (bus.arst_n),

      .s_cpuif_req          (cpuif_req),
      .s_cpuif_req_is_wr    (cpuif_req_is_wr),
      .s_cpuif_addr         (cpuif_addr),
      .s_cpuif_wr_data      (bus.wdat),
      .s_cpuif_wr_biten     (cpuif_wr_biten),
      .s_cpuif_req_stall_wr (  /*LINT:OK*/),
      .s_cpuif_req_stall_rd (  /*LINT:OK*/),
      .s_cpuif_rd_ack       (cpuif_rd_ack),
      .s_cpuif_rd_err       (  /*LINT:OK*/),
      .s_cpuif_rd_data      (cpuif_rd_data),
      .s_cpuif_wr_ack       (cpuif_wr_ack),
      .s_cpuif_wr_err       (  /*LINT:OK*/),

      .hwif_in  (csr_in),
      .hwif_out (csr_out)
  );

  //=========================================
  // Sim-only
  //=========================================
`ifdef SIM_ONLY
`ifdef CSR_DEBUG

  always_ff @(posedge bus.clk) begin
    if ({cpuif_req, cpuif_ack} != 2'b00 && rdy) begin
      if (|bus.we == 1) begin
        $display("%t %m WRITE [%08x]<=%08x", $time, cpuif_addr, bus.wdat);
      end
      else begin
        $display("%t %m READ [%08x]=>%08x", $time, cpuif_addr, rdat);
      end
    end
  end

`endif
`endif

endmodule : soc_csr

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// -----------------------------------------------------------------------------
