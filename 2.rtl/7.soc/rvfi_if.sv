// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   rvfi_if: the SOC CPU's retired instructions, with the standard RVFI
//   names (riscv-formal, github.com/YosysHQ/riscv-formal): the instruction,
//   its PC, the registers read and written, and the memory access.
//
//   Nothing in the design reads it. It feeds the tools that watch the CPU:
//   WaveCrux's RISC-V decoder and RVFI Commit Inspector, and formal checks.
//   eduBOS5 drives it only with RISCV_FORMAL defined (sim and formal).
//   Otherwise it reads 0.
//==========================================================================

interface rvfi_if;
  logic        rvfi_valid;  // one clock per retired instruction
  logic [63:0] rvfi_order;  // its number
  logic [31:0] rvfi_insn;
  logic        rvfi_trap;
  logic        rvfi_halt;
  logic        rvfi_intr;
  logic [ 1:0] rvfi_mode;  // 3: machine mode
  logic [ 1:0] rvfi_ixl;  // 1: 32-bit
  logic [ 4:0] rvfi_rs1_addr;  // 0: not read
  logic [ 4:0] rvfi_rs2_addr;
  logic [31:0] rvfi_rs1_rdata;
  logic [31:0] rvfi_rs2_rdata;
  logic [ 4:0] rvfi_rd_addr;  // 0: no register written
  logic [31:0] rvfi_rd_wdata;
  logic [31:0] rvfi_pc_rdata;  // its address
  logic [31:0] rvfi_pc_wdata;  // the next one
  logic [31:0] rvfi_mem_addr;
  logic [ 3:0] rvfi_mem_rmask;
  logic [ 3:0] rvfi_mem_wmask;
  logic [31:0] rvfi_mem_rdata;
  logic [31:0] rvfi_mem_wdata;

  modport cpu(
      output rvfi_valid, rvfi_order, rvfi_insn, rvfi_trap, rvfi_halt, rvfi_intr, rvfi_mode,
      output rvfi_ixl, rvfi_rs1_addr, rvfi_rs2_addr, rvfi_rs1_rdata, rvfi_rs2_rdata,
      output rvfi_rd_addr, rvfi_rd_wdata, rvfi_pc_rdata, rvfi_pc_wdata, rvfi_mem_addr,
      output rvfi_mem_rmask, rvfi_mem_wmask, rvfi_mem_rdata, rvfi_mem_wdata
  );
endinterface : rvfi_if

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
