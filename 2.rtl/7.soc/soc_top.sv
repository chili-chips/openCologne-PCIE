// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   soc_top: the SOC behind the PCIe core. The CPU, its RAM and the CSR
//   block, with the TLPs the firmware sends and receives.
//==========================================================================

module soc_top
  import top_pkg::*;
  import tl_pkg::*;
  import axis_pkg::*;
  import edubos5_pkg::*;
  import csr_pkg::*;
#(
    // the SOC on: pcie_top gives top_pkg PLUS_EDUBOS5, its bench 1
    parameter bit ON = PLUS_EDUBOS5
) (
    input  logic   clk,
    input  logic   resetn,

    axis_if.master s_axis_tx,  // TLPs to the PCIE stack
    axis_if.slave  m_axis_rx,  // TLPs from the PCIE stack

    cfg_if.soc     cfg,        // status sideband from the PCIE core

    output logic   fw_pass     // the firmware has reported PASS, for an LED
);

  // The CPU's bus (eduBOS5's soc_if), with the RAM and the CSR block on it.
  // soc_top is the fabric: it decodes the address and muxes the answers.
  soc_if bus (
      .arst_n (resetn),
      .clk    (clk)
  );

  // the CSR block's share of it: vld only for its addresses
  soc_if csr_bus (
      .arst_n (resetn),
      .clk    (clk)
  );

  logic        ram_ready;
  logic [31:0] ram_rdata;

  // CPU word address (soc_if addr = byte address [31:2]). Byte address
  // bit 28 picks the PCIe CSR (0x3000_0000) or the RAM.
  typedef struct packed {
    logic [2:0]  nc_region;  // [29:27] byte address [31:29]
    logic        bridge;     // [26]   byte address [28]
    logic [14:0] nc_mid;     // [25:11] byte address [27:13]
    logic [10:0] word;       // [10:0] byte address [12:2]
  } soc_map_t;

  soc_map_t addr;
  assign addr = bus.addr;

  // -------------------------------------------------------------------------
  // The CPU, in one of two forms
  //
  //   default             : eduBOS5 (CPU.eduBOS5, a copy of the eduBOS5
  //                         repo's), running firmware.hex from the RAM.
  //   `define SOC_CPU_VPROC : the VProc virtual processor. A native C/C++
  //                         program or the rv32 ISS drives the same bus.
  //                         Co-simulation only, see 5.sim.
  //
  // The rest of the SOC sees one bus either way.
  //
  // top_pkg SOC_CSR_RD_COMB (experimental): the CSR answers in the request
  // cycle, without its output register.
  // -------------------------------------------------------------------------

  // KEEPME: the CPU's retired instructions (rvfi_if), for WaveCrux (via
  // tb.cpu_view in 5.sim) and formal checks. They read 0 under VProc: a
  // native program has no instructions, and the rv32 ISS does not report
  // them to the HDL.
  rvfi_if rvfi ();  // KEEPME

  localparam bit CSR_RD_FLOP = ~SOC_CSR_RD_COMB;
`ifdef SOC_CPU_VPROC
  soc_cpu_vproc #(.NODE (4'd0)) cpu (.bus (bus));

  // KEEPME: no retired-instruction stream here, rvfi reads 0
  assign rvfi.rvfi_valid     = '0;
  assign rvfi.rvfi_order     = '0;
  assign rvfi.rvfi_insn      = '0;
  assign rvfi.rvfi_trap      = '0;
  assign rvfi.rvfi_halt      = '0;
  assign rvfi.rvfi_intr      = '0;
  assign rvfi.rvfi_mode      = '0;
  assign rvfi.rvfi_ixl       = '0;
  assign rvfi.rvfi_rs1_addr  = '0;
  assign rvfi.rvfi_rs2_addr  = '0;
  assign rvfi.rvfi_rs1_rdata = '0;
  assign rvfi.rvfi_rs2_rdata = '0;
  assign rvfi.rvfi_rd_addr   = '0;
  assign rvfi.rvfi_rd_wdata  = '0;
  assign rvfi.rvfi_pc_rdata  = '0;
  assign rvfi.rvfi_pc_wdata  = '0;
  assign rvfi.rvfi_mem_addr  = '0;
  assign rvfi.rvfi_mem_rmask = '0;
  assign rvfi.rvfi_mem_wmask = '0;
  assign rvfi.rvfi_mem_rdata = '0;
  assign rvfi.rvfi_mem_wdata = '0;
`else
  // eduBOS5 is Harvard. It fetches through a second, read-only RAM port
  // (below), which answers in one cycle. Its data side is the bus.
  // eduBOS5 holds a store until its rdy. Answers:
  //   load:        the rdy of a waiting load (load_wait) only
  //   RAM store:   in its request cycle; the RAM writes at that edge
  //   CSR store:   the CSR's rdy, one cycle later (in the same one with
  //                SOC_CSR_RD_COMB)
  // The RAM's rdy for a store, one cycle later, must not reach eduBOS5: it
  // would take it for the data of the next load.
  cpu_pc_t          imem_addr;
  logic      [18:0] NC_imem_addr_hi;  // the RAM decodes [12:2]
  logic      [31:0] imem_rdat;
  cpu_addr_t        dmem_addr;  // a byte address; the bus takes the word
  logic      [ 1:0] NC_dmem_addr;  // the byte offset: dmem_we has it
  logic             load_wait;
  logic             store_rdy;  // a store's answer
  logic             edubos5_rdy;

  // NC_imem_addr_hi is only for lint. Without it, Verilator reports
  //   %Warning-UNUSEDSIGNAL: Bits of signal are not used: 'imem_addr'[31:13]
  assign NC_imem_addr_hi = imem_addr[31:13];
  assign NC_dmem_addr    = dmem_addr[1:0];
  assign bus.addr        = dmem_addr[31:2];

  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      load_wait <= 1'b0;
    end
    else begin
      load_wait <= bus.vld & (bus.we == '0) & ~bus.rdy;
    end
  end

  assign store_rdy = bus.vld & (bus.we != '0) & (~addr.bridge | csr_bus.rdy);

  generate
    if (CSR_RD_FLOP == 1'b1) begin : g_rdy_flop
      assign edubos5_rdy = bus.rdy & load_wait | store_rdy;
    end
    else begin : g_rdy_comb
      // the CSR answers in the load's request cycle, the RAM one cycle later
      assign edubos5_rdy = bus.rdy & (load_wait | bus.vld & bus.we == '0) | store_rdy;
    end
  endgenerate

  // GateMate has no LUT RAM, so the 3-state core: its register file reads on
  // a clock and maps to block RAM. top_pkg SOC_CPU_2STAGE gives the 2-state
  // core, register file in flip-flops.
  localparam int EDUBOS5_3STG = SOC_CPU_2STAGE ? 0 : 1;  // 2- or 3-state core
  localparam bit EDUBOS5_BRAMRF = ~SOC_CPU_2STAGE;  // register file: block RAM, or flip-flops

  edubos5 #(
      .PLUS_3STG  (EDUBOS5_3STG),
      .USE_BRAMRF (EDUBOS5_BRAMRF)
  ) cpu (
      .clk           (clk),
      .arst_n        (resetn),
      .irq_timer     (1'b0),                 // PLUS_IRQ 0: no interrupts
      .irq_ext       (1'b0),
`ifdef RISCV_FORMAL
      .rvfi_valid     (rvfi.rvfi_valid),      // KEEPME
      .rvfi_order     (rvfi.rvfi_order),      // KEEPME
      .rvfi_insn      (rvfi.rvfi_insn),       // KEEPME
      .rvfi_trap      (rvfi.rvfi_trap),       // KEEPME
      .rvfi_halt      (rvfi.rvfi_halt),       // KEEPME
      .rvfi_intr      (rvfi.rvfi_intr),       // KEEPME
      .rvfi_mode      (rvfi.rvfi_mode),       // KEEPME
      .rvfi_ixl       (rvfi.rvfi_ixl),        // KEEPME
      .rvfi_rs1_addr  (rvfi.rvfi_rs1_addr),   // KEEPME
      .rvfi_rs2_addr  (rvfi.rvfi_rs2_addr),   // KEEPME
      .rvfi_rs1_rdata (rvfi.rvfi_rs1_rdata),  // KEEPME
      .rvfi_rs2_rdata (rvfi.rvfi_rs2_rdata),  // KEEPME
      .rvfi_rd_addr   (rvfi.rvfi_rd_addr),    // KEEPME
      .rvfi_rd_wdata  (rvfi.rvfi_rd_wdata),   // KEEPME
      .rvfi_pc_rdata  (rvfi.rvfi_pc_rdata),   // KEEPME
      .rvfi_pc_wdata  (rvfi.rvfi_pc_wdata),   // KEEPME
      .rvfi_mem_addr  (rvfi.rvfi_mem_addr),   // KEEPME
      .rvfi_mem_rmask (rvfi.rvfi_mem_rmask),  // KEEPME
      .rvfi_mem_wmask (rvfi.rvfi_mem_wmask),  // KEEPME
      .rvfi_mem_rdata (rvfi.rvfi_mem_rdata),  // KEEPME
      .rvfi_mem_wdata (rvfi.rvfi_mem_wdata),  // KEEPME
`endif
      .imem_addr     (imem_addr),
      .imem_half     (  /*LINT:OK*/),        // PLUS_RVC 0: words only
      .imem_rdat     (imem_rdat),
      .imem_rdy      (1'b1),                 // the RAM answers every fetch in one cycle
      .imem_vld      (  /*LINT:OK*/),        // the RAM read port needs no request
      .dmem_addr     (dmem_addr),
      .dmem_we       (bus.we),
      .dmem_strobe   (  /*LINT:OK*/),        // dmem_vld is the request
      .dmem_wdat     (bus.wdat),
      .dmem_rdat     (bus.rdat),
      .dmem_rdy      (edubos5_rdy),
      .dmem_vld      (bus.vld),
      .halt          (1'b0),                 // only the CPU writes the RAM: nothing to stop it for
      .halted        (  /*LINT:OK*/),        // halt is never requested
      .cfu_req       (  /*LINT:OK*/),        // PLUS_CFU 0: no custom instructions
      .cfu_rsp       ('0)
  );

`ifndef RISCV_FORMAL
  // KEEPME: eduBOS5 built without its RVFI outputs, rvfi reads 0
  assign rvfi.rvfi_valid     = '0;
  assign rvfi.rvfi_order     = '0;
  assign rvfi.rvfi_insn      = '0;
  assign rvfi.rvfi_trap      = '0;
  assign rvfi.rvfi_halt      = '0;
  assign rvfi.rvfi_intr      = '0;
  assign rvfi.rvfi_mode      = '0;
  assign rvfi.rvfi_ixl       = '0;
  assign rvfi.rvfi_rs1_addr  = '0;
  assign rvfi.rvfi_rs2_addr  = '0;
  assign rvfi.rvfi_rs1_rdata = '0;
  assign rvfi.rvfi_rs2_rdata = '0;
  assign rvfi.rvfi_rd_addr   = '0;
  assign rvfi.rvfi_rd_wdata  = '0;
  assign rvfi.rvfi_pc_rdata  = '0;
  assign rvfi.rvfi_pc_wdata  = '0;
  assign rvfi.rvfi_mem_addr  = '0;
  assign rvfi.rvfi_mem_rmask = '0;
  assign rvfi.rvfi_mem_wmask = '0;
  assign rvfi.rvfi_mem_rdata = '0;
  assign rvfi.rvfi_mem_wdata = '0;
`endif
`endif

  // GateMate block RAM has no read-first mode. A read that meets a write of
  // the same word reads X, here as in the RAM, so Yosys needs no read-first
  // logic (4.build/README.md, "Block RAM without read-first"). The data port
  // writes, else reads. The instruction port meets a store only if the
  // firmware overwrites the instruction it fetches; it does not (a_ram_rw).
  logic [3:0] ram_wr;  // the byte lanes a store writes

  assign ram_wr = {4{bus.vld & ~addr.bridge}} & bus.we;

  logic [31:0] ram[2048];
  initial begin
    $readmemh("firmware.hex", ram);
  end

  // Every RAM port in this file is plain always, one process per port, as
  // block RAM inference expects. An always_ff variable may have no other
  // writer (IEEE 1800 9.2.2.4; VCS rejects it), and $readmemh writes ram,
  // the Rx ring's second port rx_pl.
`ifndef SOC_CPU_VPROC
  // eduBOS5's instruction port: read-only, one cycle
  always @(posedge clk) begin
    for (int b = 0; b < 4; b++) begin  // a byte that meets its store reads X
      imem_rdat[8*b+:8] <= (ram_wr[b] & (addr.word == imem_addr[12:2])) ? 'x :
          ram[imem_addr[12:2]][8*b+:8];
    end
  end
`endif

  // the data port
  always @(posedge clk) begin
    if (bus.vld && !addr.bridge) begin
      if (bus.we == '0) begin
        ram_rdata <= ram[addr.word];
      end
      else begin
        if (bus.we[0]) begin
          ram[addr.word][7:0] <= bus.wdat[7:0];
        end
        if (bus.we[1]) begin
          ram[addr.word][15:8] <= bus.wdat[15:8];
        end
        if (bus.we[2]) begin
          ram[addr.word][23:16] <= bus.wdat[23:16];
        end
        if (bus.we[3]) begin
          ram[addr.word][31:24] <= bus.wdat[31:24];
        end
      end
    end
  end

`ifndef SYNTHESIS
`ifndef SOC_CPU_VPROC
  always @(posedge clk) begin : a_ram_rw
    assert (!(bus.vld && !addr.bridge && (bus.we != '0) && (addr.word == imem_addr[12:2])))
    else begin
      $error("soc_top: a store to word %0d meets its instruction fetch", addr.word);
    end
  end
`endif
`endif

  // the RAM answers every access, load or store, one clock later
  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      ram_ready <= 1'b0;
    end
    else begin
      ram_ready <= bus.vld & ~addr.bridge;
    end
  end

  // -------------------------------------------------------------------------
  // PCIe CSR, made by PeakRDL from 4.build/csr_build/csr.rdl (its address
  // table is the register map), wrapped by soc_csr. Storage and read mux are
  // in the generated block, the bus handshake in soc_csr. Here is the logic
  // around the registers: the Tx side and the Rx ring.
  // -------------------------------------------------------------------------
  csr__in_t  csr_in;
  csr__out_t csr_out;

  assign csr_bus.vld  = bus.vld & addr.bridge;
  assign csr_bus.addr = bus.addr;
  assign csr_bus.we   = bus.we;
  assign csr_bus.wdat = bus.wdat;

  soc_csr #(
      .RD_FLOP (CSR_RD_FLOP)
  ) u_soc_csr (
      .bus     (csr_bus),
      .csr_in  (csr_in),
      .csr_out (csr_out)
  );

  // ---- Tx: a batch of TLPs the firmware wrote into tx_payload -------------
  // Batch: the firmware writes TLPs back to back from entry 0, header first
  // (entry i is DW i), then their number to tx.send, which starts the FSM.
  // Each TLP's DW0 gives its length; the next TLP starts right after.
  //
  // RAM: true dual port, 32-bit entries. The CPU writes on port A. A beat's
  // DW 2k is read on port A, DW 2k+1 on port B, so a TLP may start at any
  // entry.
  //
  // Timing: the fetch side reads ahead from flopped addresses into a
  // 4-entry FIFO, which feeds s_axis_tx: tready never reaches a RAM address.
  // In openPCIE, it missed x4 Gen2's 250 MHz by 2.2 ns.
  localparam int TX_DW = 1024;           // csr.rdl: tx_payload entries
  localparam int TX_AW = $clog2(TX_DW);
  localparam int TX_FD = 4;              // FIFO entries; at most 3 are used

  typedef logic [TX_AW-1:0] tx_addr_t;

  typedef enum logic [2:0] {
    F_IDLE = 3'd0,
    F_HDR  = 3'd1,  // read beat 0 of the TLP at f_base
    F_WAIT = 3'd2,  // beat 0 out of the RAM: into the FIFO, its DW0 into f_dw0
    F_DEC  = 3'd3,  // the TLP's length, from f_dw0
    F_BODY = 3'd4   // read its other beats, while the FIFO has room
  } tx_fetch_e;

  typedef struct packed {
    logic [63:0] data;  // [72:9]
    logic [7:0]  keep;  // [8:1]
    logic        last;  // [0]
  } tx_beat_t;

  tx_fetch_e         f_state;
  logic       [ 7:0] f_left;  // TLPs of the batch still to read, this one too
  tx_addr_t          f_base;  // entry of the DW0 of the TLP being read
  tx_addr_t          f_addr;  // entry of DW 2k of the next beat to read
  logic       [31:0] f_dw0;
  tlp_dws_t          f_dws;  // DWORDs in the TLP
  tlp_words_t        f_beats;  // beats in the TLP: 18 with 128 payload bytes, 514 at most
  tlp_words_t        f_nb;  // the next beat to read
  logic              f_room;  // the FIFO takes one more read
  logic              f_rd;  // read beat f_nb now
  logic              f_rd_q;  // its two DWORDs are out of the RAM
  logic       [ 7:0] f_keep;  // keep and last of the beat read now
  logic              f_last;
  logic       [ 7:0] f_keep_q;
  logic              f_last_q;
  logic              tx_start;
  logic              tx_pl_we;
  tx_addr_t          tx_pl_waddr;
  tx_addr_t          tx_a_addr;  // port A: the CPU's write, else DW 2k
  tx_addr_t          tx_b_addr;  // port B: DW 2k+1
  logic       [31:0] tx_pl_a_q;  // DW 2k of the beat read, a clock later
  logic       [31:0] tx_pl_b_q;  // DW 2k+1

  tx_beat_t          q                                                                    [TX_FD];
  logic       [ 1:0] q_wp;
  logic       [ 1:0] q_rp;
  logic       [ 2:0] q_cnt;
  logic              q_pop;

  assign tx_start = csr_out.tx.send.req & csr_out.tx.send.req_is_wr;  // no storage

  assign csr_in.tx.send.wr_ack = tx_start;

  // read only while the FIFO, counting the read in flight, holds two beats
  // at most; then the new beat has a place
  assign f_room = (q_cnt + 3'(f_rd_q)) < 3'd3;
  assign f_rd = f_room & ((f_state == F_HDR) | ((f_state == F_BODY) & (f_nb < f_beats)));

  // beat 0 has both DWORDs (a header has 3 or 4) and is never the last.
  // beat k has DW 2k+1 when the TLP is longer.
  assign f_keep = ((f_state != F_BODY) | ({f_nb, 1'b1} < f_dws)) ? KEEP_ALL : KEEP_LO;
  assign f_last = (f_state == F_BODY) & (f_nb == f_beats - 11'd1);

  assign tx_pl_we = csr_out.tx_payload.req & csr_out.tx_payload.req_is_wr;
  assign tx_pl_waddr = csr_out.tx_payload.addr[TX_AW+1:2];
  assign tx_a_addr = tx_pl_we ? tx_pl_waddr : f_addr;
  assign tx_b_addr = f_addr + 1'b1;

  logic [31:0] tx_pl[TX_DW];

  // Port A: the CPU's write, else DW 2k. The firmware writes tx_payload only
  // while the Tx side is idle (tx_busy), so no needed read is lost.
  always @(posedge clk) begin
    if (tx_pl_we) begin
      tx_pl[tx_a_addr] <= csr_out.tx_payload.wr_data;
    end
    else if (f_rd) begin
      tx_pl_a_q <= tx_pl[tx_a_addr];
    end
  end

  // Port B: DW 2k+1. A read that meets a CPU write is unused (Tx is idle):
  // X, like the RAM (no read-first, above)
  always @(posedge clk) begin
    if (f_rd) begin
      tx_pl_b_q <= (tx_pl_we & (tx_pl_waddr == tx_b_addr)) ? 'x : tx_pl[tx_b_addr];
    end
  end

  assign csr_in.tx_payload.wr_ack  = tx_pl_we;
  assign csr_in.tx_payload.rd_ack  = 1'b0;  // write-only
  assign csr_in.tx_payload.rd_data = '0;

  // the fetch side
  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      f_state  <= F_IDLE;
      f_left   <= '0;
      f_base   <= '0;
      f_addr   <= '0;
      f_dw0    <= '0;
      f_dws    <= '0;
      f_beats  <= '0;
      f_nb     <= '0;
      f_rd_q   <= 1'b0;
      f_keep_q <= '0;
      f_last_q <= 1'b0;
    end
    else begin
      f_rd_q   <= f_rd;
      f_keep_q <= f_keep;
      f_last_q <= f_last;

      unique case (f_state)
        F_IDLE: begin
          if (tx_start && (csr_out.tx.send.wr_data.count != '0)) begin
            f_left  <= csr_out.tx.send.wr_data.count;
            f_base  <= '0;
            f_addr  <= '0;
            f_state <= F_HDR;
          end
        end
        F_HDR: begin
          if (f_rd) begin
            f_state <= F_WAIT;
          end
        end
        F_WAIT: begin
          f_dw0   <= tx_pl_a_q;
          f_state <= F_DEC;
        end
        F_DEC: begin
          f_dws   <= tlp_body_dw(f_dw0);  // no digest
          f_beats <= tlp_words_t'((tlp_body_dw(f_dw0) + 12'd1) >> 1);
          f_nb    <= 11'd1;
          f_addr  <= f_base + tx_addr_t'(2);
          f_state <= F_BODY;
        end
        F_BODY: begin
          if (f_rd) begin
            f_nb   <= f_nb + 11'd1;
            f_addr <= f_addr + tx_addr_t'(2);
          end
          else if (f_nb == f_beats) begin  // every beat read
            if (f_left > 8'd1) begin  // the next TLP of the batch
              f_left  <= f_left - 8'd1;
              f_base  <= f_base + tx_addr_t'(f_dws);
              f_addr  <= f_base + tx_addr_t'(f_dws);
              f_state <= F_HDR;
            end
            else begin
              f_left  <= '0;
              f_state <= F_IDLE;
            end
          end
        end
        default: f_state <= F_IDLE;
      endcase
    end
  end

  // the FIFO: a beat goes in a clock after its read, out on a take
  assign q_pop            = s_axis_tx.tvalid & s_axis_tx.tready;

  // ON (PLUS_EDUBOS5) 0 turns the SOC off: no TLP, MSI or PASS leaves it
  // (here and below), and synthesis removes it all; hw_pio and msi_doorbell
  // serve BAR0. It stays instantiated: on Icarus 14, an instance in a
  // generate block cannot take pcie_top's interface instances (iverilog#1957).
  assign s_axis_tx.tvalid = ON & (q_cnt != 3'd0);
  assign s_axis_tx.tdata  = q[q_rp].data;
  assign s_axis_tx.tkeep  = q[q_rp].keep;
  assign s_axis_tx.tlast  = q[q_rp].last;

  // the beats are data: no reset (the pointers and the count have one)
  always_ff @(posedge clk) begin
    if (f_rd_q) begin
      q[q_wp] <= '{data: {tx_pl_b_q, tx_pl_a_q}, keep: f_keep_q, last: f_last_q};
    end
  end

  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      q_wp  <= '0;
      q_rp  <= '0;
      q_cnt <= '0;
    end
    else begin
      if (f_rd_q) begin
        q_wp <= q_wp + 2'd1;
      end
      if (q_pop) begin
        q_rp <= q_rp + 2'd1;
      end
      q_cnt <= q_cnt + 3'(f_rd_q) - 3'(q_pop);
    end
  end

`ifndef SYNTHESIS
  // The firmware's contract, not checked in hardware:
  // - At most 128 bytes (32 DWORDs) of payload, the smallest MPS. We support
  //   up to PCIE_MPS_BYTES, but the firmware does not read the size in use.
  //   A longer TLP goes out as its header says: a Malformed TLP.
  // - The batch fits in tx_payload; past the last entry the index wraps.
  // Clocked checks, as Icarus has no assert property (iverilog#120).
  always @(posedge clk or negedge resetn) begin : a_tx_max_payload
    assert (!(resetn && (f_state == F_DEC) && tlp_has_data(
        f_dw0
    ) && (tlp_length_dw(
        f_dw0
    ) > 11'd32)))
    else begin
      $error("SOC_TX_CHECK: payload of %0d DWORDs, over 32 (128 bytes, the smallest MPS)",
             tlp_length_dw(f_dw0));
    end
    assert (!(resetn && (f_state == F_DEC) && (32'(f_base) + 32'(tlp_body_dw(f_dw0)) > 32'(TX_DW))))
    else begin
      $error("SOC_TX_CHECK: the batch runs past tx_payload (%0d entries)", TX_DW);
    end
    assert (!(resetn && f_rd_q && (q_cnt == 3'(TX_FD)) && !q_pop))
    else begin
      $error("SOC_TX_CHECK: Tx FIFO overflow");
    end
  end
`endif

  // ---- Rx: a ring of TLPs, which the firmware reads one at a time -------
  // Ring: each TLP goes in as-is, header first, from an even entry. Beat k
  // is entries 2k (DW 2k, port A) and 2k+1 (port B) past its start. The link
  // is held off only while the ring is full, so a burst of TLPs comes in at
  // link speed while the firmware works on the oldest one, the head.
  //
  // Firmware: rx_payload entry i is DW i of the head. rx.valid says the
  // head is there; writing it 1 frees the head.
  //
  // Port A: the RX beat's write, else a read: the firmware's, else the
  // head's DW0 for its length. A read waits while RX beats hold port A, so
  // it never meets a write (no read-first logic).
  localparam int RX_DW = 1024;           // csr.rdl: rx_payload entries
  localparam int RX_AW = $clog2(RX_DW);
  localparam int RX_BW = RX_AW - 1;      // the ring in beats

  typedef logic [RX_AW-1:0] rx_addr_t;
  typedef logic [RX_BW-1:0] rx_beat_t;

  rx_beat_t        rx_wp;  // the next beat to write
  rx_beat_t        rx_rp;  // the head's first beat
  rx_beat_t        rx_head_beats;  // the head's length, from its DW0
  logic            rx_head_ok;  // the head is there: rx.valid
  logic     [ 7:0] rx_tlps;  // whole TLPs in the ring, the head too
  logic            rx_full;  // flopped: tready comes from it
  rx_beat_t        rx_wp_nx;
  rx_beat_t        rx_rp_nx;
  rx_beat_t        rx_rp_free;  // the head's end: rx_rp once it is freed
  logic            rx_free_now;
  rx_addr_t        rx_ra_idx;  // the firmware read's entry in the RAM: a flop
  logic            rx_beat;
  logic            rx_last;  // the last beat of a TLP is written
  logic            rx_free;  // the firmware frees the head

  logic            rx_pl_rd;  // the firmware's read, a one-clock request
  logic            rx_rd_q;  // a firmware read taken, not yet served
  rx_addr_t        rx_rd_idx;  // its entry in the head, kept while it waits
  logic            rx_rd_now;
  logic            rx_fetch_ok;  // the head's DW0 is to be read, from flops
  logic            rx_fetch;  // read it now: no RX beat holds port A
  logic            rx_fetch_q;  // its data is in rx_pl_q
  logic            rx_fetch_q2;  // and now in rx_head_dw0
  dw0_t            rx_head_dw0;  // the head's DW0: its length a clock later
  rx_addr_t        rx_ra;  // the read's entry in the RAM
  rx_addr_t        rx_aaddr;  // port A
  logic     [31:0] rx_pl_q;
  logic            rx_pl_ack;

  // an RX beat: DW 2k in the low half, an even entry; DW 2k+1, an odd one
  typedef struct packed {
    logic [31:0] odd;   // [63:32] DW 2k+1
    logic [31:0] even;  // [31:0] DW 2k
  } rx_pl_pair_t;

  rx_pl_pair_t rx_data;
  assign rx_data = m_axis_rx.tdata;

  // The ring is full when one more beat would meet the head. The flag is a
  // flop, from the next pointers, so tready comes from a flop (in openPCIE
  // the compare did not fit 250 MHz).
  assign rx_wp_nx = rx_wp + rx_beat_t'(rx_beat);
  assign rx_free_now = ~rx_fetch_q2 & rx_free;
  assign rx_rp_free = rx_rp + rx_head_beats;
  assign rx_rp_nx = rx_free_now ? rx_rp_free : rx_rp;
  assign m_axis_rx.tready = ~rx_full;
  assign rx_beat = m_axis_rx.tvalid & ~rx_full;
  assign rx_last = rx_beat & m_axis_rx.tlast;

  assign rx_pl_rd = csr_out.rx_payload.req & ~csr_out.rx_payload.req_is_wr;
  // A firmware read waits in rx_rd_q and rx_rd_idx, at least a clock, so
  // the CPU's request decode never reaches the RAM address
  assign rx_rd_now = rx_rd_q & ~rx_beat;
  assign rx_fetch_ok = ~rx_rd_q & ~rx_head_ok & ~rx_fetch_q & ~rx_fetch_q2 & (rx_tlps != 8'd0);
  assign rx_fetch = rx_fetch_ok & ~rx_beat;
  // the address picks from flops only; rx_beat, late, only in rx_aaddr
  assign rx_ra = rx_fetch_ok ? {rx_rp, 1'b0} : rx_ra_idx;
  assign rx_aaddr = rx_beat ? {rx_wp, 1'b0} : rx_ra;

  assign rx_free = csr_out.rx.valid.req
                 & csr_out.rx.valid.req_is_wr
                 & csr_out.rx.valid.wr_data.valid
                 & csr_out.rx.valid.wr_biten.valid
                 & rx_head_ok;

  logic [31:0] rx_pl[RX_DW];

  // Port A: the beat's DW 2k, else a read
  always @(posedge clk) begin
    if (rx_beat) begin
      rx_pl[rx_aaddr] <= rx_data.even;
    end
    else begin
      rx_pl_q <= rx_pl[rx_aaddr];
    end
  end

  // Port B: DW 2k+1 of the beat
  always @(posedge clk) begin
    if (rx_beat) begin
      rx_pl[{rx_wp, 1'b1}] <= rx_data.odd;
    end
  end

  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      rx_wp         <= '0;
      rx_rp         <= '0;
      rx_full       <= 1'b0;
      rx_head_beats <= '0;
      rx_head_ok    <= 1'b0;
      rx_tlps       <= '0;
      rx_rd_q       <= 1'b0;
      rx_rd_idx     <= '0;
      rx_ra_idx     <= '0;
      rx_fetch_q    <= 1'b0;
      rx_fetch_q2   <= 1'b0;
      rx_head_dw0   <= '0;
      rx_pl_ack     <= 1'b0;
    end
    else begin
      rx_wp   <= rx_wp_nx;
      rx_rp   <= rx_rp_nx;
      // both compares in parallel, the late rx_free picks (9 bits: wraps)
      rx_full <= rx_free_now ? (rx_wp_nx + 1'b1 == rx_rp_free) : (rx_wp_nx + 1'b1 == rx_rp);
      rx_tlps <= rx_tlps + 8'(rx_last) - 8'(rx_free);

      // the firmware's read
      if (rx_pl_rd) begin
        rx_rd_idx <= csr_out.rx_payload.addr[RX_AW+1:2];
      end
      rx_rd_q     <= rx_pl_rd | (rx_rd_q & rx_beat);
      // its entry in the RAM, ready when served. The head does not move
      // under a read: the firmware frees it only after its reads.
      rx_ra_idx   <= {rx_rp_nx, 1'b0} + (rx_pl_rd ? csr_out.rx_payload.addr[RX_AW+1:2] : rx_rd_idx);
      rx_pl_ack   <= rx_rd_now;

      // the head: its length from its DW0, then freed by the firmware
      rx_fetch_q  <= rx_fetch;
      rx_fetch_q2 <= rx_fetch_q;
      if (rx_fetch_q) begin
        rx_head_dw0 <= rx_pl_q;
      end
      if (rx_fetch_q2) begin
        rx_head_beats <= rx_beat_t'(tlp_words(rx_head_dw0));
        rx_head_ok    <= 1'b1;
      end
      else if (rx_free) begin
        rx_head_ok <= 1'b0;
      end
    end
  end

  assign csr_in.rx_payload.rd_ack      = rx_pl_ack;
  assign csr_in.rx_payload.rd_data     = rx_pl_q;
  assign csr_in.rx_payload.wr_ack      = 1'b0;  // read-only

  // rx.valid: external, read straight from rx_head_ok; writing 1 frees
  assign csr_in.rx.valid.rd_ack        = csr_out.rx.valid.req & ~csr_out.rx.valid.req_is_wr;
  assign csr_in.rx.valid.rd_data.valid = rx_head_ok;
  assign csr_in.rx.valid.wr_ack        = csr_out.rx.valid.req & csr_out.rx.valid.req_is_wr;

`ifndef SYNTHESIS
  // A full ring with no whole TLP in it: a TLP longer than the ring, and RX
  // stalls for good. Checked on the write side, as it never becomes the head.
  always @(posedge clk) begin
    assert (!(rx_full && (rx_tlps == 8'd0)))
    else begin
      $error("soc_top: an RX TLP longer than the ring (%0d beats) stalls RX", RX_DW / 2 - 1);
    end
  end
`endif

  // ---- Status: straight from the PCIe core, no shadow registers ----------
  assign csr_in.status.phy.tx_busy.next = (f_state != F_IDLE) | f_rd_q | (q_cnt != 3'd0);
  assign csr_in.status.cfg_id.id.next   = cfg.id;

  // ---- MSI: the firmware's request, held until the TL takes it ------------
  // The TL sends an MSI only after the posted TLPs already in its Tx queue
  // (cpl_gen). A TLP the firmware just sent may still be on its way there
  // (Tx FSM, then trn_bridge), so the request goes to the TL only after
  // MSI_SETTLE idle clocks, longer than trn_bridge and the queue's write take.
  localparam int unsigned MSI_SETTLE = 8;

  logic [3:0] tx_idle_cnt;  // clocks since the Tx side went idle, up to MSI_SETTLE

  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      tx_idle_cnt <= '0;
    end
    else if (csr_in.status.phy.tx_busy.next) begin
      tx_idle_cnt <= '0;
    end
    else if (tx_idle_cnt != 4'(MSI_SETTLE)) begin
      tx_idle_cnt <= tx_idle_cnt + 4'd1;
    end
  end

  assign cfg.int_req = ON & csr_out.status.irq.req.value & (tx_idle_cnt == 4'(MSI_SETTLE));
  // Cleared by int_rdy only while this request is on int_req: the DMA and
  // msi_doorbell share int_req. While MSI or Bus Master Enable is
  // off, int_rdy drops the request (cpl_gen).
  assign csr_in.status.irq.req.hwclr = cfg.int_rdy & cfg.int_req;
  assign csr_in.status.irq.msi_en.next = cfg.msi_en;
  assign csr_in.status.irq.bme.next = cfg.bme;

  // ---- Firmware result: the marker the firmware writes when it stops ------
  // Only PASS or not is kept, for the LED.
  localparam logic [31:0] FW_RESULT_PASS = 32'h0000_FACE;

  logic fw_result_wr;

  assign fw_result_wr                = csr_out.status.result.req & csr_out.status.result.req_is_wr;
  assign csr_in.status.result.wr_ack = fw_result_wr;

  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      fw_pass <= 1'b0;
    end
    else if (fw_result_wr) begin
      fw_pass <= ON & (csr_out.status.result.wr_data.marker == FW_RESULT_PASS);
    end
  end

  // Per-packet transmit qualifiers (tx_tuser_t, UG477 table 2-9). We use
  // none. Undriven, they are X in simulation and the core drops every TLP.
  assign s_axis_tx.tuser = '0;

  // the answer: the CSR's or the RAM's
  assign bus.rdat        = addr.bridge ? csr_bus.rdat : ram_rdata;

  assign bus.rdy         = ram_ready | csr_bus.rdy;

endmodule : soc_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
