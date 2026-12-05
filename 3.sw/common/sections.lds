/* SPDX-FileCopyrightText: 2026 Chili.CHIPS

   SPDX-License-Identifier: BSD-3-Clause */

/*==========================================================================
   openCologne-PCIE * NLnet-sponsored open-source implementation
  --------------------------------------------------------------------------
   Description:
     sections.lds: the firmware's memory map: 8 KB, the code first, then
     its constants and data; .bss after them, cleared by start.S.
  ========================================================================== */

MEMORY {
    mem : ORIGIN = 0x00000000, LENGTH = 0x00002000
}
SECTIONS {
    .text : {
        *(.vectors)
        *(.text .text.*)
        *(.rodata .rodata.* .srodata .srodata.*)
        *(.data .data.* .sdata .sdata.*)
    } > mem
    .bss (NOLOAD) : ALIGN(4) {
        __bss_start = .;
        *(.sbss .sbss.* .bss .bss.* COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > mem
}

/* -----------------------------------------------------------------------------
   Project:     openCologne-PCIE
   Description: NLnet-sponsored open-source implementation
   Version:     1.0
   Date:        April 2025
   ----------------------------------------------------------------------------- */
