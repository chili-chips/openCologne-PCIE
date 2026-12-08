// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   VProc virtual processor in the CPU socket of the SOC.
//
//   Drop-in replacement for the eduBOS5 instance in soc_top.sv, so
//   that the CPU of the SOC can be a native C/C++ program (or the rv32 ISS)
//   instead of the RTL core. Everything else in the design -- the CSR, the
//   PCIe stack, the top level -- is untouched and runs exactly as it does
//   with the real core.
//
//   Selected with `define SOC_CPU_VPROC; see 5.sim/Makefile CPU=... .
//
//   It drives the SOC's bus (soc_if, as master), the one soc_top.sv
//   decodes for the RAM and the CSR. Clock and reset come with the bus.
//
//   Protocol note. VProc holds WE/RD asserted until it samples WRAck/RDAck at
//   a rising edge, then updates them on the following edge. On the bus:
//   vld with WE/RD, the ack is rdy itself, and vld is low for the one cycle
//   after rdy, while VProc still holds the finished access. An access takes
//   2 clocks, as on the RTL core. VProc's byte address goes out as the
//   bus's word address, its byte enables as we.
//
//   Reset: !bus.arst_n is VProc interrupt bit 3, so the ISS can wait for
//   reset release and restart on a new reset (5.sim/models/rv32/usercode).
//==========================================================================

module soc_cpu_vproc #(
    parameter [3:0] NODE = 0      // VProc node: 0 is the CPU
)(
    soc_if.MST bus  // the SOC bus, with its clock and reset
);

    // ---------------------------------------------------------------------
    // VProc side
    // ---------------------------------------------------------------------
    logic        vp_we, vp_rd;
    logic [3:0]  vp_be;
    logic [31:0] vp_addr;
    logic [31:0] vp_wdat;

    logic        vp_wack, vp_rack;
    logic [31:0] vp_rdat;

    // ---------------------------------------------------------------------
    // Bus side
    // ---------------------------------------------------------------------
    bit         done;  // the cycle after rdy: VProc still holds the finished access
    logic [1:0] NC_vp_addr;  // the byte offset: vp_be has it

    always_ff @(posedge bus.clk or negedge bus.arst_n) begin
        if (!bus.arst_n) begin
            done <= 1'b0;
        end
        else begin
            done <= bus.vld & bus.rdy;
        end
    end

    assign bus.vld    = bus.arst_n & (vp_we | vp_rd) & ~done;
    assign bus.addr   = vp_addr[31:2];
    assign NC_vp_addr = vp_addr[1:0];
    assign bus.wdat   = vp_wdat;
    assign bus.we     = vp_we ? vp_be : 4'b0000;

    assign vp_wack    = bus.vld & bus.rdy & vp_we;
    assign vp_rack    = bus.vld & bus.rdy & vp_rd;
    assign vp_rdat    = bus.rdat;

    // ---------------------------------------------------------------------
    // The virtual processor itself
    // ---------------------------------------------------------------------
    VProc #(
        .INT_WIDTH      (4),
        .DISABLE_DELTA  (1)
    ) u_vproc (
        .Clk            (bus.clk),       // i

        .Addr           (vp_addr),       // o
        .DataOut        (vp_wdat),       // o
        .WE             (vp_we),         // o
        .WRAck          (vp_wack),       // i

        // VProc is compiled with VPROC_BYTE_ENABLE, hence the BE port
        .BE             (vp_be),         // o

        .DataIn         (vp_rdat),       // i
        .RD             (vp_rd),         // o
        .RDAck          (vp_rack),       // i

        .Interrupt      ({~bus.arst_n, 3'b000}),  // i: bit 3 reset, 2:0 unused

        .Update         (),              // o (unused)
        .UpdateResponse ('0),            // i (unused)

        .Node           (NODE)
    );

endmodule : soc_cpu_vproc

/*
-----------------------------------------------------------------------------
Version History:
-----------------------------------------------------------------------------
 2026/08/16 AV: initial creation, for CPU=vproc / CPU=iss
 2026/10/15    : 2-clock handshake; reset as interrupt bit 3
 2026/12/07    : on soc_if (eduBOS5's SOC bus), was mem_if
*/

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
