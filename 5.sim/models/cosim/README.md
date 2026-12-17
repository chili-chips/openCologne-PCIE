# _VProc_ and _mem_model_ Co-simulation Components

How _VProc_ and _mem_model_ work, and their APIs: [openPCIE_BFM, VProc and mem_model](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#vproc-and-mem_model). Here is how this repo builds and uses them.

## VProc and mem_model integration into _openCologne-PCIE_

Both come from the openPCIE_BFM submodule ([`../../vip`](../../vip/README.md)). Its `4.build/build-vip.sh` builds their HDL (`f_VProc.sv`, `f_mem_model.sv` and their headers) and C libraries into `$VIP_DIR`. It also writes `$VIP_DIR/vip.filelist`, the HDL a bench compiles. The list leaves out `f_mem_model.sv`; this bench does not instantiate it. The [`Makefile`](../../Makefile) renders that list after openPCIE_BFM's `2.rtl/bfm.filelist`.

The libraries are in `$VIP_DIR/lib`, the headers in `$VIP_DIR/include`:

| Model | Verilator, DPI-C | Icarus, VPI | Header |
|---|---|---|---|
| _VProc_ | `libcosimlnx.a` | `libcosimica.a` | `VProcClass.h` (C++ API) or `VUser.h` (C API) |
| _mem_model_ (part of pcieVHost) | `libpcielnx.a` | `libpcieica.a` | `mem.h` |

Test code compiled as C++ must wrap the C headers in C linkage:

```
extern "C" {
#include "VUser.h"
#include "mem.h"
}
```

That applies only to simulation test code you write yourself. Application code compiled natively for _VProc_ gets the headers through the co-simulation HAL.

## More Information

See the [_VProc_ manual](https://github.com/wyvernSemi/vproc/blob/master/doc/VProc.pdf) and the [_mem_model_ manual](https://github.com/wyvernSemi/mem_model/blob/main/doc/mem_model_manual.pdf).

--------------------
#### End of Document
