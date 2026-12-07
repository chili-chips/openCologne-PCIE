// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// make IFACE=phy: the EP model behind our PHY (models/ep_model_phy.sv), the
// host on the serial line. The EP model reaches the PIPE through openPCIE_BFM's
// pipe_mac_adapter.sv (in its bfm.filelist, which the Makefile renders first).

// The global settings and the PIPE interface
-F ../2.rtl/top_pkg.filelist
-F ../2.rtl/2.pipe/pipe.filelist

// The PHY: phy_top, the PIPE logic, the opensource SerDes BFM
-F ../2.rtl/1.phy/phy.filelist
-F ../2.rtl/1.phy/2.openSERDES_BFM/1.gatemate/1.model/bfm.filelist

// The EP model on the MAC side of the PIPE
models/ep_model_phy.sv
