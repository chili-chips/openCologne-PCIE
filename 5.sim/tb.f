// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// The openCologne-PCIE co-simulation test bench's own files, in every mode.
// The Makefile renders it (4.build/hw_build/filelist.sh) last, after
// openPCIE_BFM's lists, vip/openPCIE_BFM/2.rtl/bfm.filelist (the models, its
// package first: they import it) and the VIP's $VIP_DIR/vip.filelist (VProc,
// pcieVHost: 4.build/build-vip.sh writes it), and after the EP's lists.

// DUT: the EP model (make EP=model), EPPIPEx1__pcieVHost_DUT
stubs/EPPIPEx1__pcieVHost_DUT.sv

// Test bench
tb.sv
