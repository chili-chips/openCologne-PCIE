// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// make EP=rtl: what the test bench adds to the EP RTL. The Makefile renders
// it after the design list: ../2.rtl/pcie_top.filelist at the PIPE (the host
// in the phy_top socket), ../2.rtl/top.filelist and the SerDes BFM's
// bfm.filelist with IFACE=serial.

// GateMate primitives for simulation, and the phy_top socket
models/gatemate_cells_sim.sv
models/phy_vproc_rc.sv
models/ep_dma_tieoff.sv
