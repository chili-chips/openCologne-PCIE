/* SPDX-FileCopyrightText: 2026 Chili.CHIPS

   SPDX-License-Identifier: BSD-3-Clause */

/*==========================================================================
   openCologne-PCIE * NLnet-sponsored open-source implementation
  --------------------------------------------------------------------------
   Description:
     sections.lds: the firmware's memory map: 8 KB, the code first.
  ========================================================================== */

MEMORY {
    mem : ORIGIN = 0x00000000, LENGTH = 0x00002000
}
SECTIONS {
    .text : {
        *(.vectors)
        *(.text)
    } > mem
}

/* -----------------------------------------------------------------------------
   Project:     openCologne-PCIE
   Description: NLnet-sponsored open-source implementation
   Version:     1.0
   Date:        April 2025
   ----------------------------------------------------------------------------- */
