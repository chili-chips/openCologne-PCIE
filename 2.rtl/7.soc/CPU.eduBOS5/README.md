# eduBOS5 RISC-V core

Chili.CHIPS' RV32I core (RV32M and Zicntr optional), the CPU of `soc_top`. The master is on [openPCIE](https://github.com/chili-chips/openPCIE/tree/main/2.rtl/0.common.opensource/src/CPU.eduBOS5), with its docs, formal proofs and WaveCrux views. These files are an unchanged copy from openPCIE `b9bcb59` (2026-12-03). GateMate has no LUT RAM, so `soc_top` builds the 3-stage core with its register file in block RAM (`EN_WAIT4REGS=1`, `RF_SYNC_READ=1`): 2 block RAM halves instead of 1,024 flip-flops and the 32:1 read muxes. Each instruction takes 1 clock more than in the 2-stage core, each jump 2 more. Its `halt` input is tied low and `halted` left open: only the CPU writes its RAM, so nothing has to stop it. These parameters are left at 0 here: `USE_HW_MUL`, so no RV32M, and with it `USE_DSP48E1` and `MUL_33X33`, as GateMate has no DSP blocks; `STORE_WAITS_RDY` ([openPCIE#40](https://github.com/chili-chips/openPCIE/issues/40)), so stores do not wait, as before; and `EN_COUNTERS`, so the Zicntr counters (`rdcycle`, `rdtime`, `rdinstret`) are off and the firmware does not use them.

Before major work here, check openPCIE for a newer eduBOS5, as for the SerDes BFM and the pcieVHost models. To update, copy the files above and the view below, and note the commit.

| file | content |
|---|---|
| `edubos5_pkg.sv` | common declarations |
| `edubos5.sv` | the core |
| `edubos5_alu.sv` | the ALU |
| `edubos5_rf.sv` | the register file |

Also copied: [`wavecrux/soc_cpu_view.sv`](wavecrux/soc_cpu_view.sv), the CPU under RVFI names for WaveCrux ([how](../README.md#watching-the-cpu-in-wavecrux)).

Fixes go to openPCIE first, then get copied here.

--------------------
#### End of Document
