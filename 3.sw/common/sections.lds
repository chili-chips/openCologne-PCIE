/* SPDX-FileCopyrightText: 2026 Chili.CHIPS

   SPDX-License-Identifier: BSD-3-Clause */

/*==========================================================================
   openCologne-PCIE * NLnet-sponsored open-source implementation
  --------------------------------------------------------------------------
   Description:
     sections.lds: the firmware's memory map: 8 KB, the code first, then
     its constants and data; .bss after them, cleared by start.S; the
     stack at the top, growing down. Two segments, code (read, execute) and
     data (read, write), so the linker does not warn of an RWX segment; the
     RAM is one, and the CPU has no memory protection.
  ========================================================================== */

MEMORY {
    mem : ORIGIN = 0x00000000, LENGTH = 0x00002000
}
PHDRS {
    text PT_LOAD FLAGS(5);  /* R X */
    data PT_LOAD FLAGS(6);  /* R W */
}
__stack_top  = ORIGIN(mem) + LENGTH(mem);  /* start.S: the stack pointer */
__stack_size = 0x400;                      /* at least this left for the stack */
SECTIONS {
    .text : {
        *(.vectors)
        *(.text .text.*)
        *(.rodata .rodata.* .srodata .srodata.*)
    } > mem :text
    .data : ALIGN(4) {
        *(.data .data.* .sdata .sdata.*)
    } > mem :data
    .bss (NOLOAD) : ALIGN(4) {
        __bss_start = .;
        *(.sbss .sbss.* .bss .bss.* COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > mem :data
}
ASSERT(__stack_top - __bss_end >= __stack_size, "sections.lds: code, data and .bss leave less than __stack_size for the stack")

/* -----------------------------------------------------------------------------
   Project:     openCologne-PCIE
   Description: NLnet-sponsored open-source implementation
   Version:     1.0
   Date:        April 2025
   ----------------------------------------------------------------------------- */
