// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// make TL=1: the shadow TL (models/tl_shadow.sv, bound into tb) and the RTL
// it needs, the layers up to our Transaction Layer

-F ../2.rtl/top_pkg.filelist
-F ../2.rtl/2.pipe/pipe.filelist
-F ../2.rtl/3.mac/mac.filelist
-F ../2.rtl/4.dll/dll.filelist
-F ../2.rtl/5.tlp/tlp.filelist
models/tl_shadow.sv
