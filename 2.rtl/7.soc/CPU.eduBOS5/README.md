# eduBOS5 RISC-V core

Chili.CHIPS' RV32I core (RV32M, RV32C, Zicntr and FreeRTOS traps optional), the CPU of `soc_top`. The master is the [eduBOS5 repo](https://github.com/chili-chips/eduBOS5), with its [docs](https://github.com/chili-chips/eduBOS5/blob/main/2.rtl/2.eduBOS5/README.md), [formal proofs](https://github.com/chili-chips/eduBOS5/tree/main/3.formal) and [WaveCrux views](https://github.com/chili-chips/eduBOS5/tree/main/5.sim/5.wavecrux). These files have the same code as eduBOS5 `81ff25e` (2026-12-31); only their headers and footers differ.

How `soc_top` sets it up:

- **The 3-state core, register file in block RAM** (`PLUS_3STG=1`, `USE_BRAMRF=1`). GateMate has no LUT RAM: 2 block RAM halves instead of 1,024 flip-flops and the 32:1 read muxes. Each instruction takes 1 clock more than in the 2-state core, each jump 2 more. Every path is 1 clock: no multicycle constraint.
- **Fetch:** a second, read-only RAM port answers every fetch in one clock, so `imem_rdy` is tied high.
- **Stores wait for their `rdy`.** A RAM store is answered in its request clock, at no cost; a CSR store a clock later.
- **`halt` tied low**, `halted` left open: only the CPU writes its RAM, so nothing has to stop it.
- **Left at 0:** `PLUS_HW_MUL` (no RV32M, so `USE_MUL17` does nothing), `PLUS_COUNTERS` (no Zicntr; the firmware does not use it), `PLUS_IRQ` (`PLUS_RTOS`: no traps or interrupts), `PLUS_CFU` and `PLUS_RVC`. The firmware is built with `-march=rv32i`.

Before major work here, check the eduBOS5 repo for a newer eduBOS5, as for the SerDes BFM and the pcieVHost models. To update, copy the files above and the view below, and note the commit.

| file | content |
|---|---|
| `edubos5_pkg.sv` | common declarations |
| `edubos5.sv` | the core |
| `edubos5_alu.sv` | the ALU |
| `edubos5_rf.sv` | the register file |

Not copied: eduBOS5's `imem.sv`, eduSOC's program memory. `soc_top` has its own RAM.

Also copied: [`wavecrux/soc_cpu_view.sv`](wavecrux/soc_cpu_view.sv), the CPU under RVFI names for WaveCrux ([how](../README.md#watching-the-cpu-in-wavecrux)).

Fixes go to the eduBOS5 repo first, then get copied here.

--------------------
#### End of Document
