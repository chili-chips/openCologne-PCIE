// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   start.S: the firmware's entry: clears .bss, sets the stack pointer,
//   calls main. A CPU reset without a new bitstream keeps the RAM, so the
//   globals would start at their last values (pcie.c's tx_pos, tx_tlps).
//==========================================================================

.section .vectors, "ax"
.global _start
_start:
    la   t0, __bss_start
    la   t1, __bss_end
1:  bgeu t0, t1, 2f
    sw   zero, 0(t0)
    addi t0, t0, 4
    j    1b
2:  la   sp, __stack_top  // sections.lds: the top of the RAM
    call main
loop:
    j loop

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
