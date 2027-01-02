# openCologne-PCIE Simulation Top Level Test Bench

## Table of Contents

* [Introduction](#introduction)
* [Scope: unit debug, then top-level validation](#scope-unit-debug-then-top-level-validation)
  * [A host already proven against real silicon](#a-host-already-proven-against-real-silicon)
  * [An Artix-7 RC profile for the host](#an-artix-7-rc-profile-for-the-host)
* [Block-level flows](#block-level-flows)
* [Running the co-simulation](#running-the-co-simulation)
  * [The host: openPCIE's Artix-7 RC model](#the-host-openpcies-artix-7-rc-model)
  * [Make options](#make-options)
  * [Sanity and regression](#sanity-and-regression)
  * [WaveCrux decoders](#wavecrux-decoders)
  * [Transaction taps: a test platform at every layer](#transaction-taps-a-test-platform-at-every-layer)
  * [Viewing the EP in WaveCrux](#viewing-the-ep-in-wavecrux)
  * [Choosing the user code](#choosing-the-user-code)
  * [Verilator, Icarus and JanusHDL, side by side](#verilator-icarus-and-janushdl-side-by-side)
  * [Build defines](#build-defines)
  * [From XSIM to Verilator, via Icarus](#from-xsim-to-verilator-via-icarus)
  * [VIP versions and local changes](#vip-versions-and-local-changes)
* [VProc Software](#vproc-software)
  * [The CPU node: three ways to run the SOC's software](#the-cpu-node-three-ways-to-run-the-socs-software)
* [Debugging Code](#debugging-code)
* [The mem_model Co-Simulation Sparse Memory Model](#the-mem_model-co-simulation-sparse-memory-model)
* [Driving the PCIE Link](#driving-the-pcie-link)
* [HAL](#hal)
* [References](#references)


## Introduction

The top-level bench drives our EP's PCIE link with [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM), our PCIE model built on Simon Southwell's pcieVHost and VProc. It sits in the submodule [`vip/openPCIE_BFM`](vip) and brings the host, its PIPE wrappers and the Artix-7 RC model. How the model works: [its README](https://github.com/chili-chips/openPCIE_BFM#openpcie_bfm).

<div align=center>
<img alt="openCologne-PCIE test bench: the host RCPIPEx1__pcieVHost at VProc node 2 on top, driving the DUT at its 64-bit PIPE interface below it: MAC, DLL and TL RTL, the CSR registers and the SOC CPU socket (soc_cpu.VPROC at node 0, or eduBOS5)" width=1000 src="../0.doc/5.sim/tb-structure.drawio.png">
</div>

Three switches set up a run:

- `EP` picks the endpoint: our RTL, or a model.
- `IFACE` picks where the host meets it: at the PIPE, or on the serial line, which adds the PHY. `IFACE=phy` puts the EP model behind our PHY ([Scope](#scope-unit-debug-then-top-level-validation)).
- `CPU=rtl | vproc | iss` picks the SOC CPU ([below](#the-cpu-node-three-ways-to-run-the-socs-software)).

Each VProc instance is a node running its own program, `VUserMain<n>` for node `n`:

| Node | Model | Program | Role |
|---|---|---|---|
| 2 | `RCPIPEx1__pcieVHost` | openPCIE_BFM's [`3.sw/a7rc/VUserMain2.cpp`](https://github.com/chili-chips/openPCIE_BFM/tree/main/3.sw/a7rc) | the host, openPCIE's [Artix-7 RC model](#the-host-openpcies-artix-7-rc-model): trains the link, sends the RC firmware's requests (IDs, BAR sizing and assignment, a write and a read in BAR0), then runs the tester's stages |
| 1 | `EPPIPEx1__pcieVHost_DUT` (`IFACE=serial`: `PcieVhostSerial`; `IFACE=phy`: `ep_model_phy`) | [`usercode/VUserMain1.cpp`](usercode/VUserMain1.cpp) | the EP model ([`stubs`](stubs/README.md)), with `EP=model` |
| 0 | `soc_cpu.VPROC` | native C/C++, or the rv32 ISS | the SOC's CPU in place of eduBOS5, with `CPU=vproc` or `CPU=iss` |

The model can print both link directions to the console, layer by layer. [`hex/ContDisps.hex`](hex/ContDisps.hex) selects what is shown.

## Scope: unit debug, then top-level validation

Every layer is tested twice, on purpose. Block benches debug each unit alone. The top level validates them together, against an independent host. This matters most for the PHY: only the top level checks it against our MAC, DLL, TL and firmware.

| Level | Where | Purpose | Link partner |
|---|---|---|---|
| Top | `5.sim` (here) | validates the units together: MAC + DLL + TL RTL and firmware (enumeration, configuration, PIO); with `IFACE=serial`, also our PIPE and the SerDes BFM | openPCIE's Artix-7 RC model, in `RCPIPEx1__pcieVHost` |
| DLL over PIPE + PHY | [`2.rtl/4.dll/sim`](../2.rtl/4.dll/sim) | unit debug: DLL, MAC/LTSSM, PIPE and SerDes BFM on the serial line | a second copy of the same stack |
| PIPE | [`2.rtl/2.pipe/sim`](../2.rtl/2.pipe/sim) | unit debug: `pipe_top` | a SerDes that answers late, wrong or not at all |

How to run each, with today's status: [Simulation, layer by layer](../2.rtl/README.md#simulation-layer-by-layer).

`IFACE` sets how deep the top level goes:

- `pipe`: the host sits at the PIPE. It is fast (eight symbols per 31.25 MHz clock), and a failure points at the MAC, DLL, TL or firmware.
- `serial` with `EP=rtl`: the real PHY is in, and the host drives the 2.5 Gb/s line. Slower, but it covers the whole stack on the open-source [SerDes BFM](https://github.com/chili-chips/openSERDES_BFM), so anyone can run it.
- `serial` with `EP=model`: the line without the GateMate PHY. Both ends are upstream's `PcieVhostSerial`. It checks the host and its spec checker on the line (8b/10b, scrambling, the speed change) against a known-good EP, on Verilator and Icarus.
- `phy` (`EP=model` only): the real PHY of `EP=rtl IFACE=serial`, with the EP model on its PIPE in place of our MAC, DLL, TL and SOC. Both ends are known-good models, so a failure points at the PHY: `pipe_top`, the SerDes BFM or `phy_top`.

### A host already proven against real silicon

`RCPIPEx1__pcieVHost` is openPCIE_BFM's x1 PIPE wrapper, fixed to the RC role ([Layout](https://github.com/chili-chips/openPCIE_BFM#file-structure)). On openPCIE, the same model was validated against the AMD `PCIE_2_1` hard macro ([Credits](https://github.com/chili-chips/openPCIE_BFM#credits-and-acknowledgments)).

An EP that passes against it in simulation stands a better chance in hardware. There, a real Artix-7 running openPCIE as the RC drives our GateMate EP over the [openPCIE backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb).

### An Artix-7 RC profile for the host

Speaking the same PCIE is not behaving the same. As the RC, pcieVHost runs its own LTSSM, timers and credits. On openPCIE we measured the model against the `PCIE_2_1` hard macro and profiled it to match, so our EP meets the RC it will meet in the lab: [openPCIE_BFM, calibrated against the hard macro](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#calibrated-against-the-hard-macro).

## Block-level flows

The layers below have their own benches, next to their RTL: [PIPE](../2.rtl/2.pipe/sim/), [MAC](../2.rtl/3.mac/sim/) and [DLL](../2.rtl/4.dll/sim/). The DLL bench runs two link partners over their PHYs.

## Running the co-simulation

Verilator (default) and Icarus Verilog are open source. [JanusHDL](https://que.no/janushdl/) is free but closed source. From `5.sim`, on Linux or WSL:

```sh
make run                     # Verilator
make SIM=icarus run          # Icarus Verilog
make SIM=janushdl run        # JanusHDL (0.40.0, --strict); EP=model and EP=rtl
make DUMP=1 run              # also write tb.fst
make IFACE=serial run        # the EP model and the host on the serial line
make EP=rtl run              # our EP RTL (the default build), the host at the PIPE (needs yosys-config: GateMate cell models)
make EP=rtl IFACE=serial run # the same with the real PHY, the host on the serial line
make IFACE=phy run           # the EP model behind the real PHY, the host on the serial line
make EP=rtl DUMP=1 run       # also write tb_rtl.fst: every layer of the EP, for WaveCrux
```

`DUMP=1` writes an FST natively (Verilator `--trace-fst`, Icarus `vvp -fst`, JanusHDL `--fst` with every signal):

- `EP=model`: `tb.fst`, the PIPE both ways and one decoder page per pcieVHost (`tb.g_rc.u_rc`, `tb.g_ep_model.dut.bfm_pcie`), under the names WaveCrux binds by itself. `IFACE=serial`: `tb_serial.fst`, the line (`tb.ser_dn_line`, `tb.ser_up_line`), plus both models' ports on Icarus. `IFACE=phy`: `tb_phy.fst` (43 MB), the line, our PHY and its PIPE (`tb.g_ep_phy.dut.pipe_mac`), and the EP model's page.
- `EP=rtl`: `tb_rtl.fst` (`IFACE=serial`: `tb_rtl_serial.fst`), a decoder page at every layer boundary of our EP ([below](#viewing-the-ep-in-wavecrux)).
- [`tb.DLL-PIPE.wavecrux`](tb.DLL-PIPE.wavecrux) opens the tracked [`tb.fst`](tb.fst) with Ferrite's PIPE and DLL decoders. It binds signals by number: after the dumped signals change, run [`tools/wavecrux-rebind.py`](tools/wavecrux-rebind.py) on it.
- Verilator 5.055's own FST writer needs the lz4 headers (`liblz4-dev`).

**VIP.** VProc, pcieVHost and mem_model come from the openPCIE_BFM submodule ([`vip`](vip/README.md)); our own models are in `models/`. The first build compiles the VIP once into `~/.cache/opencologne-pcie/vip`, the Makefile's `$VIP_DIR` ([How to use it](https://github.com/chili-chips/openPCIE_BFM#how-to-use-it-in-your-project)). All simulators read the same sources: the BFM's lists (`2.rtl/bfm.filelist`, `$VIP_DIR/vip.filelist`), the EP's, then [`tb.f`](tb.f), rendered by [`filelist.sh`](../4.build/hw_build/filelist.sh) into `obj/<build>/hdl.f`. Thanks to the coroutine VProc, an `EP=model` run takes about 1 s; 100 seeds, 8 at a time, about 19 s.

**EP and host.** `EP=rtl` builds the EP RTL + firmware ([`pcie_top.filelist`](../2.rtl/pcie_top.filelist) plus [`ep_rtl.f`](ep_rtl.f)), with the host in the `phy_top` socket through [`models/phy_vproc_rc.sv`](models/phy_vproc_rc.sv). `EP=model` (default) uses the EP model at node 1 ([`stubs`](stubs/README.md)).

**A passing run** trains the link to L0, then sends the RC firmware's requests: Vendor and Device ID, the six BARs sized, BAR0 assigned, Memory Space and Bus Master enabled, a write and a read in BAR0. The tester's stages follow ([below](#the-host-openpcies-artix-7-rc-model)). With `EP=rtl`, our firmware serves the requests and sets `fw_pass`. The model prints `===> RC MODEL RESULT: PASS` and stops the simulation. A FAIL, or no result by the [`tb.sv`](tb.sv) limit `RUN_SIM_US`, ends in `$fatal`, so `make run` exits non-zero.

**Serial line.**

- `EP=rtl IFACE=serial`: `tb.sv` puts all of `top` under the host, instead of `pcie_top` in the `phy_top` socket: `phy_top` with `pipe_top` ([`top.filelist`](../2.rtl/top.filelist)) and the SerDes BFM (its `bfm.filelist`). The host becomes upstream's `PcieVhostSerial` at node 2: the same model, without our PIPE wrapper's transaction taps.
- It runs with `Gen2Clk = 1` and twice the Gen1 clocks (500 MHz, 5 GHz), divided by 2 at Gen1. Upstream's `Gen2Clk = 0` drove the bit clock twice ([issue 58](https://github.com/chili-chips/openPCIE_BFM/blob/main/1.upstream/README.md#simulation-issues)).
- `EP=model IFACE=serial`: the EP model is a second `PcieVhostSerial` (`EndPoint = 1`, node 1), as in openPCIE.
- `IFACE=phy`: [`models/ep_model_phy.sv`](models/ep_model_phy.sv) ([`ep_phy.f`](ep_phy.f)) is `phy_top` as in `top`, with the EP model (`PIPEx1__pcieVHost`, node 1) on its PIPE through openPCIE_BFM's `pipe_mac_adapter.sv` ([Layout](https://github.com/chili-chips/openPCIE_BFM#file-structure)). The PHY does 8b/10b; the EP model scrambles (`IFACE_PHY`). Resets come from `clk_rst_gen`: PIPE Reset# is also the SerDes PLL reset, so PCLK runs only after it, and the adapter's own PIPE reset stays open.

### The host: openPCIE's Artix-7 RC model

The [Artix-7 RC model](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md) sends what the lab RC sends, from link training to the RC firmware's requests and their pacing. On the serial line it does 8b/10b and scrambling. At the PIPE it scrambles too against our EP RTL (`A7RC_PIPE_SCRAMBLE`, as the lab RC does), and sets Disable Scrambling against the EP model. [`usercode/a7rc_ep.h`](usercode/a7rc_ep.h) says what it expects of our EP RTL.

The host, its checker, `ltssm.c` and the two build patches come from openPCIE_BFM (`3.sw/a7rc`, `3.sw/ltssm`, `1.upstream/patches`). To update: `git submodule update --remote 5.sim/vip/openPCIE_BFM`, then `bash run-sanity.sh`.

It replaced our first host, upstream's pcieVHost 1.9.3 in RC mode. Against our EP RTL:

| | Upstream pcieVHost 1.9.3 RC | Artix-7 RC model |
|---|---|---|
| Link training | to L0, shortened (`LTSSM_ABBREVIATED`: 16 TS1 in Polling.Active) | to L0 as the lab RC: full length, its TS counts and timeouts; Gen2 if the EP offers it |
| FC init, against the single InitFC1 and InitFC2 set our DLL sent then ([#5](https://github.com/chili-chips/openCologne-PCIE/issues/5)) | hangs: after FC_INIT1 it waits for all three InitFC types again | completes on our first InitFC2 or UpdateFC, as the spec has it |
| Requests | back to back, as fast as the model can send them ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)) | the RC firmware's, with its think times, as on the lab RC; then the tester's stages (`A7RC=1`: the lab RC's requests only) |
| Spec checks | none | every TLP and DLLP, against PCIe Base 2.1 rules ([drive and check](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#drive-and-check)) |
| Result | stops in FC init, no TLP sent | `RC MODEL RESULT: PASS`, `fw_pass` set, no violation, in both modes (`A7RC=1` and the default tester) |

**Tester and literal.** The default tester runs the lab RC's sequence, then what the spec allows but the lab firmware never sends. `A7RC=1` is literal: only what the lab RC sends. Stages and spec checker: [drive and check](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#drive-and-check). EP DMA under credit starvation runs only with `DMA=1`, on the EP model; our EP's DMA has its own stage (`LITEPCIE=1`). The MSI stage (`Msi()`) runs by default: our firmware answers its doorbell (`3.sw/EP/main.c`), the EP model through openPCIE_BFM's `ep_msi.h`, and both pass (`TL.MSI`, `CFG.MSI-CAP`).

Our EP passes the tester run on the PIPE and on the serial line. The tester found and we fixed: Device Status after faults ([#13](https://github.com/chili-chips/openCologne-PCIE/issues/13)), following the host's Recovery ([#9](https://github.com/chili-chips/openCologne-PCIE/issues/9)), Naks and replays ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3), [#29](https://github.com/chili-chips/openCologne-PCIE/issues/29)), the SKP interval ([#6](https://github.com/chili-chips/openCologne-PCIE/issues/6)), back-to-back TLPs ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)), the InitFC after every Recovery (`FC.INIT-ORDER`), UR for reads longer than 1 DW (`TL.UR`) and read ordering (`TL.ORDER`).

The host's faults (openPCIE_BFM `Faults()`): a lost TLP, a nullified one, a skipped sequence number, a bad ECRC, an Ack for a TLP never sent, a Nak that acknowledges, Acks held until REPLAY_NUM rolls over, and on the serial line a disparity and a code error. Our EP and the EP model pass them all, Device Status included.

**Spec checker.** 124 PCIe Base 2.1 rules (106 in the default `lite` profile) check every TLP and DLLP; any violation fails the run. The tester's random mix is seeded (`make SEED=N`, `make regress`). The EP model passes every rule, at the PIPE and on the line, over 100 seeds, and so does our EP. `TL.MALFORMED` passes: `tlp_rx` checks Length and TD to the DW, with the DLL marking a TLP that ends on a half word (tkeep `0Fh`).

**Link counters.** At the end, the tester reads our EP's [link counters](../6.test/README.md#link-counters) and compares them with its own: faults injected, Naks, replays and Recoveries (`===> Link counters of the endpoint`). Any difference fails the run.

**Error injection.** Built with `PLUS_ERR_INJ = 1` ([6.test](../6.test/README.md#error-injection)), our EP corrupts one TLP in 3 it sends (`err-inj`). The RC must Nak each one, the EP must replay it, and both counts must agree. In a copy: `bash top-copy.sh errinj PLUS_ERR_INJ=1`, then `make EP=rtl A7RC_CASE=err-inj run` (an LCRC bit; 1 min), or with `IFACE=serial` (also an invalid 8b/10b code; 4.5 min). The regression runs both (`inj-*`). All our test and debug features: [6.test](../6.test/README.md#test-and-debug-features).

**Endpoint probe.** Each run ends with `===> Probe:` lines, the EP's Data Link timing as the host sees it, against the limits ([openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#drive-and-check)). Our EP with `A7RC=1` (regression `rtl-noscr`, 2026-12-18): Ack latency 360-392 ns (limit 1688 ns), UpdateFC at most 30.1 µs apart (limit 45 µs). The tester run with faults and Recoveries (`rtl-tester`): 292-1480 ns (limit 2916 ns) and 30.7 µs.

The DLL's InitFC DLLPs and the TL's credits both come from `dll_pkg`'s `INIT_*`: the model once caught the two apart (an UpdateFC-NP that looked like a jump of 233 header credits).

### Make options

`EP`, `IFACE` and `CPU` choose the models ([Introduction](#introduction)). The rest set the simulator, the host's mode and the output; `make help` lists the main ones. Options marked *run time* are read when the simulation starts, with no rebuild.

| Switch | Values | Selects | Today |
|---|---|---|---|
| `SIM` | `verilator` (default), `icarus`, `janushdl` | the simulator. The C/C++ models talk DPI-C to Verilator and JanusHDL (`VProc.so`, `--sv-lib`), VPI to Icarus | all three, `EP=rtl` on JanusHDL from 0.34.0 ([#59](https://github.com/chili-chips/openCologne-PCIE/issues/59)) |
| `EP` | `model` (default), `rtl` | a second pcieVHost in EP mode, or our RTL with firmware | both pass, tester and `A7RC=1`, on all three simulators ([below](#verilator-icarus-and-janushdl-side-by-side)) |
| `IFACE` | `pipe` (default), `serial`, `phy` | where the host meets the EP ([Scope](#scope-unit-debug-then-top-level-validation)): at the PIPE, on the serial line, or on the line with the EP model behind our PHY | every `EP` x `IFACE` pair works. `phy` passes, tester and `A7RC=1`, 20 seeds; Verilator and Icarus print the same `===>` lines up to 0.7 ms, then a few µs apart |
| `CPU` | `rtl`, `vproc`, `iss` | the SOC CPU, with `EP=rtl`: eduBOS5 RTL, a native C/C++ program at node 0, or the rv32 ISS ([below](#the-cpu-node-three-ways-to-run-the-socs-software)) | all three |
| `A7RC` | `0` (default), `1` | the host's mode: the tester (the lab RC's sequence, then a config space sweep and back-to-back requests), or literal ([above](#the-host-openpcies-artix-7-rc-model)) | both pass with `EP=model` |
| `DMA` | `0` (default), `1` | the tester's EP DMA stage | the EP model passes it. Our EP's DMA speaks LitePCIe: `LITEPCIE=1` ([8.dma](../2.rtl/8.dma/README.md)) |
| `LITEPCIE` | `0` (default), `1` | the tester's LitePCIe stage (openPCIE_BFM `LitePcie()`): what LitePCIe's driver and `dma_test` do, on our DMA's registers at BAR0 `LITEPCIE_CSR` (`0x8000`). Needs `EP=rtl` and `PLUS_DMA = 1` in `top_pkg`. Buffers: `A7RC_LP_BYTES` each (default 512) from `A7RC_LP_BASE` (default `0x01000000`; 4 GB and up needs `PLUS_DMA_ADDR64 = 1`), both from the environment | passes ([8.dma](../2.rtl/8.dma/README.md#simulation)) |
| `SEED` | `1` (default), any | the seed of the tester's random stimulus; *run time* | |
| `SIM_FAULT` | `none` (default), `crs`, `nocpl`, `late` | the EP model misbehaves, to drive the host's error paths (as openPCIE's `SIM_FAULT`): CRS to the first 3 Configuration Requests; no Completion for the request after the BAR0 write; electrically idle for 200 µs after reset ([`usercode/VUserMain1.cpp`](usercode/VUserMain1.cpp)) | `nocpl` FAILs on its request alone, as designed ([below](#sanity-and-regression)) |
| `TL` | `0` (default), `1` | `EP=model IFACE=pipe`, Verilator: our TL (`tl_top`) beside the EP model, fed from its Data Link taps ([`models/tl_shadow.sv`](models/tl_shadow.sv), [`tl.f`](tl.f)). Each Configuration and I/O completion must match the EP model's header (the data differs with the config spaces) and carry the captured Completer ID. Prints `TL SHADOW: PASS` or `FAIL`; `SIM_ARGS=+tl_shadow_debug` traces each TLP | PASS: 444 completions, 0 differ |
| `PPM` | `0` (default), any | with our PHY on the line (`IFACE=phy`, `EP=rtl IFACE=serial`): the EP's REFCLK so many ppm faster than the host's, as with separate reference clocks (SRNS); a `tb` parameter, for use with `CDR=ACCURATE` | out of scope: this core runs from the host's REFCLK ([#26](https://github.com/chili-chips/openCologne-PCIE/issues/26)). With `EP=rtl IFACE=serial A7RC=1`, +300 passes (regression `rtl-buf`): the SerDes' RX buffer slips and is reset each time, and the host notices nothing ([#52](https://github.com/chili-chips/openCologne-PCIE/issues/52)) |
| `POL` | `0` (default), `1` | `EP=rtl IFACE=serial`: P and N swapped on the host -> EP pair, so our MAC must invert its lane in Polling (`RxPolarity`); a `tb` parameter. `SIM_ARGS=+serdes_rx_pol_lat=N` makes the SerDes BFM apply `RxPolarity` `N` words late, like a slow PHY | PASS with the inversion 0, 16, 64 and 256 words late; never applied, no link, as it must |
| `SSC` | `0` (default), `1` | `EP=rtl IFACE=serial`: a spread-spectrum REFCLK, common clock, as a slot and its card. One `ssc_refclk` (openSERDES_BFM) at the serial rate; the host's clocks and our REFCLK are divided from it. `SSC_PPM` down-spread (5000), `SSC_KHZ` modulation (31.5), *run time*. The SerDes BFM's PLL loop runs (`+serdes_pll_loop=1`); a PLL cycle slip fails the run (`SSC CHECK: FAIL`), and the end prints the phase range. `SIM_ARGS=+serdes_pll_ci=N` sets another `PLL_CI`. The loop's gain scale is an assumption fitted to one board run ([#82](https://github.com/chili-chips/openCologne-PCIE/issues/82)), so CI 1 slipping here only shows the model reacts to `PLL_CI`: it does not confirm CI 1 as the board's fault | CI 4 passes: 0 slips, phase within ±0.01 ns, no Recovery, no Nak (`rtl-ssc`). CI 1 slips after 12.8 µs (`rtl-ssc-ci1`) |
| `SCRAMBLE` | `1` (default), `0` | `EP=rtl` at the PIPE: the RC sets Disable Scrambling in its TS and does not scramble, so our EP must stop too and hold it (4.2.6.3.5, SVA #10) | passes ([#10](https://github.com/chili-chips/openCologne-PCIE/issues/10) fixed) |
| `RETIME` | `1` (default), `0` | the host's serial receiver, for a partner on its own clock (openPCIE_BFM `RX_RETIME`); `0` samples on the host's clock and slips at any offset | |
| `CDR` | `FAST` (default), `ACCURATE` | the SerDes BFM's receiver on our PHY's paths; `ACCURATE` tracks a frequency offset | both pass at 0 ppm |
| `BURST_ROUNDS` | `1` (default), any | R rounds of the burst, each but the last read back | |
| `ACK` | profile (default), any | the host's Ack delay in symbol times (92 at x1). 1000 is a slow host past the Ack latency limit, like the CM5; past the EP's replay timer (1400; 2480 at MPS 256) the EP must replay | |
| `RC_HOST` | `max_perf`, `cm5_rpi`, `linux_pc`; unset: `max_perf`'s host times, the link by `SEED` | the host behind the RC ([openPCIE_BFM host profiles](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#host-profiles-the-host-behind-the-rc)). `max_perf`: no host limit, our core's own rates (`run-perf.sh`'s default). `cm5_rpi`: a Raspberry Pi CM5, as on our board: its CPU, 950 ns memory latency, MPS-sized Completions, MPS 256, Acks 1000 symbol times late. `linux_pc`: an x86 desktop, estimated. A given `MPS` or `ACK` wins; *run time* | `EP=rtl` passes |
| `HOST_CPL_NS`, `HOST_CPL_BYTES` | ns; 64, 128, 256, 512 | the host's memory: from our MRd to its first CplD, and the largest CplD; over the profile's; *run time* | `EP=rtl` passes |
| `MRRS`, `HOST_FC_EAGER`, `MPS_POLICY`, `RP_MPS` | 128, 256, 512; `p,np,cpl` or `none`; `default`, `perf`; 128, 256, 512 | the host's read size, its UpdateFC per credit freed, Linux's MPS policy, the root port's MPS at reset ([openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md)); *run time* | |
| `MSI_EVERY` | 1 to 128; unset: 32, 64 with `RC_HOST=max_perf` | the driver's interrupt rate in LitePCIe's stage: an IRQ every N buffers each way, with any `RC_HOST` (a driver's choice, not the host's); its table holds 2 N buffers at least. `1`: an MSI per buffer, the stress case (regression `rtl-msi-every1`); *run time* | `EP=rtl` passes with 1, 2, 32, 64 |
| `MSI_PASS` | `0` (default), `1` | `EP=rtl` on Verilator: an MSI planted in our `cpl_gen` that passes the posted writes before it (`SIM_MSI_PASS`); a build of its own. With `MSI_EVERY=1`, LitePCIe's stage must catch it | caught (regression `rtl-msipass-bug`) |
| `MPS` | by seed: 256 odd, 128 even | the Max_Payload_Size the host sets, 128, 256 or 512 bytes, at most what the EP supports | |
| `STREAM` | 60 | the host's long transfers (openPCIE_BFM `Stream()`): µs of link time each way on BAR2, data checked; below 150 MB/s the run fails. Then 16 reads with the host's Acks held, so our DLL replays its whole ring back to back. `0`: none | |
| `START_US` | by seed (default), any | the host stays idle so many µs after reset before it trains, so the EP waits in Detect; by seed 0 to 100 µs, none for seed 1 | |
| `BURST` | `64` (default), any | the tester's posted burst: N 1-DW writes back to back, then read back; `0` skips it; *run time*. Its throughput is a `===> Probe:` line | |
| `MIX` | `64` (default), any | the tester's random mix of N writes and reads; *run time*. Sustained load, like the hardware BAR0 test | `MIX=1000` passes with the EP model |
| `SOAK` | `0` (default, off), any | the tester's read soak: N 1-DW reads at the highest rate, each one checked; *run time*. 5000 runs past the 4096 sequence-number wrap, in about 4 min | |
| `CFG_RACE` | `0` (default, off), any | the silent-endpoint trigger (openPCIE_BFM `CfgRace()`), which silenced pci_eerie on the board (TX arbiter race, 2026-12-15): N checked reads of BAR0 and BAR2, 1-16 DW (`CFG_RACE_DW`), all 32 tags busy, config reads of 00h-FFh among them, at random gaps (`CFG_RACE_GAP`, default 8), then densely. The EP must still answer at the end. `A7RC_CASE=cfg-race` runs it alone (4000 reads); *run time* | passes ([below](#sanity-and-regression)): also 4,000 reads and 398 config reads on the serial line, 4,000 on 3 hw_pio. `ep_sva` saw the race window 91 times at the PIPE, never with `CFG_RACE_DW=1` |
| `CFG_DMA` | `0` (default, off), any | config reads while our DMA runs both ways (openPCIE_BFM `CfgDma()`, `LITEPCIE=1`): the Reader's MRd and the host's CplDs, the Writer's MWr. N reads of 00h-FFh, steady, then in bursts of 8; each must complete within 50 us, the DMA data checked. `A7RC_CASE=cfg-dma` runs it alone (1000); *run time* | passes: 2000 reads, Completions in 2.7-24.0 us (mean 6.7), behind the DMA's writes |
| `CFG_DMA_C2H` | `0` (default), `1` | `CFG_DMA` while our EP streams C2H writes alone, without pause: the LitePCIe Writer fed by the source `C2H_SRC` starts (BAR0 writes, `offset=value,...`; `C2H_SRC_OFF` stops it), e.g. the DMA test's generator. Each read within `CFG_DMA_LIMIT_US` (default 50; `TL.CPL-WAIT`) | |
| `FC_RATE` | empty (default: 4), N | a slow host: the RC frees a credit every N symbol times | 24 passes, about 167 MB/s of our writes |
| `BAR_DMA` | `0` (default, off), N | host writes into BAR0 while our DMA reads host memory (openPCIE_BFM `BarDma()`, `LITEPCIE=1`; `A7RC_CASE=bar-dma`: 16): N KB of writes a phase, the H2C MB/s alone, with the writes, with D2a kept. `BAR_DMA_TLP` bytes a write (128), `BAR_DMA_BURST` bytes a burst (4096), `BAR_DMA_GAP_NS` between bursts (0) | |
| `TX_RACE` | `0` (default), `1` | `EP=rtl`, Verilator: pci_eerie's race planted in `tlp_tx` (`SIM_RACE`, simulation only, a build of its own): the user's first word popped in the clock cpl_gen's TLP takes the slot | caught by `CFG_RACE`: silent after 346 reads, 32 without a Completion; by `CFG_DMA`: the DMA and BAR reads stop |
| `IDLE_TO` | `0` (default), `1` | the RC sends no Idle data in Recovery.Idle; our EP must time out to Recovery.RcvrLock (`PL.IDLE-TO`, [#34](https://github.com/chili-chips/openCologne-PCIE/issues/34)); *run time* | passes, `EP=rtl` and `EP=model` |
| `LOCK_TO` | `0` (default), `1` | a disturbed link: in a Recovery the RC never sends 8 good TS1 in a row, for 24 ms. Our EP must go from Recovery.RcvrLock to Configuration with the link up, not to Detect ([#46](https://github.com/chili-chips/openCologne-PCIE/issues/46)). Needs `USRSIMFLAGS=-GRUN_SIM_US=40000`; *run time* | passes, `EP=rtl` |
| `PERST` | `0` (default), `1` | the host asserts PERST# mid-run (a Fundamental Reset, 6.6.1; openPCIE_BFM `Perst()`). Our EP stays silent through it, then trains from Detect at 2.5 GT/s and is enumerated again, its configuration at the defaults (`PL.PERST`); *run time* | passes, `EP=rtl` and `EP=model` |
| `NOISE` | `0` (default), µs | line noise (openPCIE_BFM `Noise()`) towards our EP, then towards the host, with reads outstanding. The link must return to L0 through Recovery, hold LinkUp and complete every read (`PL.NOISE`; [#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)). `20` is past four replay timers; *run time* | `NOISE=20` passes, `EP=rtl` (PIPE and serial) and `EP=model` |
| `SEEDS` | `10` (default) | `make regress`: seeds 1 to `SEEDS` | 100 seeds pass with `EP=model`. At about 1 s a seed, 1000 seeds take about 3 minutes with `REGRESS_JOBS=8` |
| `REGRESS_JOBS` | `1` (default), any | seeds run side by side, each in `<REGRESS_DIR>/<seed>/` (default `obj/regress`; it is emptied first, so never `5.sim` or above; openPCIE_BFM's `4.build/regress.sh`) | |
| `REGRESS_QUIET` | `1` (default), `0` | the packet display off in `regress` (`0`: as `hex/ContDisps.hex`) | |
| `REGRESS_S`, `REGRESS_TRIES` | `900`, `3` (default) | a seed's wall-clock limit in seconds, and how often it runs again after hitting it or a crash (not after the bench's own time limit) | |
| `REGRESS_DUMP` | `none` (default), `fail` | after `make regress`, every failing seed runs again with its waveform, in `<REGRESS_DIR>-wavecrux/<seed>/` (`make wavecrux`: `WCX_DIR`, default `obj/wavecrux`) | |
| `MUTANT_JOBS` | `3` (default), any | `make mutants`: the checker against broken EP models (`EP=model`, PIPE), side by side in `obj/mutants/<name>/`. Each must fail the rule it breaks ([openPCIE_BFM `4.build/mutants.py`](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md)) | 92 mutants: the 56 that apply here fail their rule; 36 n/a (Gen2, full profile, Hot Reset, Loopback, Compliance, cases of their own) |
| `SIM_ARGS` | e.g. `+verilator+error+limit+100` | run-time arguments for the simulation; with that one, our EP's assertions report and the run goes on | |
| `WCX_OPEN` | `1` (default), `0` | `make wavecrux SEED=N` reruns that seed with its waveform and opens it in WaveCrux at the checker's first violation (openPCIE_BFM's `4.build/wavecrux.py`; start WaveCrux with `--wcp-port 54321`). `0`: the waveform only | cursor and view set over WCP |
| `DUMP` | `0` (default), `1` | write the FST of the mode ([above](#running-the-co-simulation)) | |
| `USER_C`, `USRCODEDIR`, `OPTFLAG`, `USRSIMFLAGS` | | the user code, its compiler flags, extra simulator flags ([below](#choosing-the-user-code)) | `-O0` and `-O2` give the same result |
| `OBJ_TAG`, `RUN_DIR`, `VLT_J` | none, `5.sim`, `0` (default) | a build of its own in `obj/<build>_<tag>/`; the working directory of `make run`, with copies of the files the simulation reads, and its FST; Verilator's jobs (`0`: every core). `run-regression.sh` runs side by side with them | |

### Sanity and regression

Two scripts hold the lists: [`run-sanity.sh`](run-sanity.sh) and [`run-regression.sh`](run-regression.sh). They print one line per run, keep the logs in `obj/sanity/` and `obj/regression/`, and exit non-zero on a failure. Make variables pass through (`bash run-sanity.sh SIM=icarus`).

**CI.** [`sim.yml`](../.github/workflows/sim.yml) runs the Quick Start pair, `make run` and `make EP=rtl A7RC=1 run`, on every push to main and every pull request. It also runs the host tools' self-tests and 7.litex's Verilog generation.

**Sanity**, after every change: `bash run-sanity.sh`, ten runs, about 5 minutes. Each must end `RC MODEL RESULT: PASS`, and Verilator and Icarus must print the same `===>` lines. Our EP's runs stop at any SVA. They use the default `top_pkg` build: no CPU, no BAR2, no DMA ([2.rtl](../2.rtl/README.md#without-the-cpu-plus_edubos5--0)). `rtl-cpu` and `rtl-vproc` add the CPU and BAR2, in a copy of the checkout made by [`top-copy.sh`](top-copy.sh). `rtl-3bar`, in another copy, runs the tester on three `hw_pio` (BAR0 4 KB RAM + soc_if, BAR1 all soc_if, BAR2 4 KB RAM) with a memory model on soc_if ([`models/soc_user_model.sv`](models/soc_user_model.sv)). `CPU=vproc|iss` and `LITEPCIE=1` stop with an error in a build without the CPU or the DMA.

```sh
make run                          # EP model at the PIPE, Verilator
make SIM=icarus run               # the same on Icarus
make IFACE=serial run             # EP model on the serial line
make IFACE=phy run                # EP model behind our PHY, the host on the serial line
make EP=rtl A7RC=1 run            # our EP RTL (the default build), the lab RC's requests
make EP=rtl IFACE=serial A7RC=1 run # our EP with the real PHY, through top
make EP=rtl A7RC=1 SIM=icarus run # our EP on Icarus: the same ===> lines as on Verilator
make EP=rtl A7RC=1 run            # in a copy with the CPU and BAR2: our EP RTL + firmware
make EP=rtl CPU=vproc A7RC=1 run  # the same, the firmware compiled for the host
```

**Regression**, before a push: `bash run-regression.sh`, about 8 minutes, the Icarus serial run's own time.

- Runs go side by side, `JOBS` at a time (argument or environment; default half the cores, at most one per 1.5 GB free), each with its own directory and build; runs sharing a build wait for each other. `JOBS=1` takes about 12 minutes. One regression at a time per checkout.
- Block benches build in `~/.cache/opencologne-pcie/bench-<checkout hash>/`.
- A run that fails on an open issue is reported as known (`KNOWN` in the script); only an unexpected result fails the script.
- `PHY_REGRESS=1` adds 20 seeds with the EP model behind our PHY, for a PHY change.
- `cocotb` runs cocotbext-pcie's Root Complex from the openPCIE_BFM submodule: on our TL, and at the PIPE on our MAC, DLL and TL, with line faults, Hot Reset, Link Disable, Retrain and random traffic. It needs Python with cocotb 2.x, and fails without it; cocotbext-pcie comes with the submodule, as its copy cocotbext-openpcie.
- `hm-ocp` puts our EP behind the real Artix-7 `PCIE_2_1` hard macro, in openPCIE's XSIM bench. It needs an [openPCIE](https://github.com/chili-chips/openPCIE) checkout beside this one (or `OPENPCIE_DIR`) and Vivado; without the checkout it prints "not run".

What it runs:

```sh
make regress SEEDS=100 REGRESS_JOBS=8                 # 100 random seeds, EP model
make regress SEEDS=20 REGRESS_JOBS=8 IFACE=phy        # 20 seeds, EP model behind our PHY: only with PHY_REGRESS=1
make IFACE=serial run > v.log; make SIM=icarus IFACE=serial run > i.log   # Verilator against Icarus,
diff <(grep -a '===>' v.log) <(grep -a '===>' i.log)  #   the same lines, on the serial line
make EP=rtl run                                       # our EP against the tester (RUN_SIM_US=20000)
make EP=rtl IFACE=serial run                          # the same, with the real PHY
make EP=rtl run                                       # all our EP's runs again in a copy with the CPU and BAR2 (cpu-*)
make EP=rtl BAR_HI=1 run                              # ... BAR2 (64-bit, prefetchable) placed above 4 GB: 4-DW requests (cpu-rtl-bar-hi)
make EP=rtl run                                       # the tester on three hw_pio with soc_if, in a copy (3bar-tester)
bash run-perf.sh; bash run-perf.sh PLUS_EDUBOS5=0     # our EP's DMA: the full build, and without the CPU
bash run-perf.sh PLUS_EDUBOS5=0 PLUS_DMA_ADDR64=1     # ... with 64-bit addresses, its buffers above 4 GB (perf-a64)
make EP=rtl LITEPCIE=1 CPL_TO=1 run                   # ... the host never answers its Reader: its Completion Timeout, 50 us to 50 ms (rtl-cto)
make EP=rtl LITEPCIE=1 A7RC_CASE=d3-dma run           # ... D3hot while it runs: the PMCSR write completes, then no request (rtl-case-d3)
make EP=rtl A7RC_CASE=cfg-race CFG_RACE=20000 run     # config reads among BAR reads: our EP must not go silent (rtl-cfg-race, 3bar-cfg-race)
make EP=rtl TX_RACE=1 A7RC_CASE=cfg-race run          # ... with pci_eerie's TX arbiter race planted: must fail, silent (rtl-txrace-bug, known)
make EP=rtl LITEPCIE=1 A7RC_CASE=cfg-dma CFG_DMA=2000 run  # config reads during the DMA, both ways (rtl-cfg-dma; in the DMA copy)
make EP=rtl LITEPCIE=1 TX_RACE=1 A7RC_CASE=cfg-dma run   # ... with the race planted: must fail (rtl-dmarace-bug, known)
make EP=rtl LITEPCIE=1 RC_HOST=max_perf MSI_EVERY=1 A7RC_CASE=litepcie,cfg-dma CFG_DMA=1000 run   # an MSI per buffer, each after its data; config reads meet them (rtl-msi-every1)
make EP=rtl LITEPCIE=1 RC_HOST=max_perf MSI_EVERY=1 MSI_PASS=1 A7RC_CASE=litepcie run   # ... an MSI planted ahead of its data: must fail (rtl-msipass-bug, known)
make EP=rtl LITEPCIE=1 A7RC_CASE=cfg-dma CFG_DMA=1000 CFG_DMA_C2H=1 C2H_SRC=0xc808=0x01e00280,0xc804=1 C2H_SRC_OFF=0xc804=0 run   # C2H writes alone (rtl-cfg-c2h; PLUS_DMA_TEST copy); FC_RATE=24: rtl-cfg-c2h-slow
bash vip/openPCIE_BFM/4.build/rate-sweep.sh --bound -- make EP=rtl LITEPCIE=1 A7RC_CASE=cfg-dma CFG_DMA=300 CFG_DMA_C2H=1 C2H_SRC=... run   # ... the host ever slower, FC_RATE 4 to 70 (rtl-rate-sweep)
make EP=rtl LITEPCIE=1 A7RC_CASE=order-pc ORDER_PC=400 C2H_SRC=0xc808=0x01e00280,0xc804=1 C2H_SRC_OFF=0xc804=0 run   # producer and consumer: each buffer the Writer counts in memory (rtl-order-pc); without C2H_SRC the Reader feeds it (rtl-order-pc-lb)
make EP=rtl LITEPCIE=1 A7RC_CASE=bar-dma BAR_DMA_TLP=256 USRSIMFLAGS=-GRUN_SIM_US=20000 run   # host writes into BAR0 during H2C DMA: the DMA's slowdown (rtl-bar-dma, rtl-bar-dma-128; CPU and DMA copy)
make EP=rtl LITEPCIE=1 A7RC_CASE=dma-frame run        # the DMA test, both ways, each fault kind (PLUS_DMA_TEST = 1; 2.rtl/8.dma/test; needs openPCIE_BFM's A7RC_EP_CASES hook)
make EP=rtl IDLE_TO=1 run                             # our EP times out of Recovery.Idle (#34)
make EP=rtl NO_SKP=1 run                              # the RC stops its SKPs: our EP goes to Recovery (#48)
make EP=rtl HOT_RESET=1 run                           # the RC's Hot Reset: our EP resets and is enumerated again (regression: rtl-tester, cpu-rtl-tester)
make EP=rtl NOISE=20 PERST=1 run                      # line noise each way, then PERST#: our EP recovers, resets (rtl-tester, rtl-serial-tester, cpu-*)
make NOISE=20 PERST=1 run                             # the same, EP model (noise-perst)
make EP=rtl PROFILE=full run                          # every rule of the tester; default PROFILE=lite: what a Linux host and its driver use, our target
make EP=rtl IFACE=serial A7RC=1 run                   # our EP with the real PHY
make EP=rtl A7RC=1 SCRAMBLE=0 run                     # our EP, the RC sets Disable Scrambling
make MIX=1000 run                                     # sustained load, EP model
make TL=1 run                                         # our TL beside the EP model
make mutants                                          # the checker against broken EP models
make SIM_FAULT=crs run; make SIM_FAULT=late run; make SIM_FAULT=nocpl run  # the EP model misbehaves
(cd ../2.rtl/2.pipe/sim && bash run-pipe.sh)
(cd ../2.rtl/4.dll/sim && bash run-dll-phy.sh && bash run-dll-phy.sh --inject=stp && bash run-dll-phy.sh --inject=end && bash run-dll-rx.sh && bash run-retry.sh)
(cd ../2.rtl/3.mac/sim && bash run-ltssm.sh && bash run-mac.sh)
(cd ../2.rtl/5.tlp/sim && bash run-tl.sh && bash run-tlp-rx.sh && bash run-tlp-tx.sh && bash run-pio.sh && bash run-cnt.sh && bash run-rst.sh)
(cd ../2.rtl/7.soc/sim && bash run-soc.sh tx && bash run-soc.sh rx && bash run-soc.sh cpl)  # TX batch; RX ring in a loopback; EP split CplDs
make -C vip/openPCIE_BFM/5.sim-regression cocotb OC_RTL=$PWD/..   # cocotbext-pcie's RC on our TL, and at the PIPE
(cd $OPENPCIE_DIR && source 4.build/set-env.sh && make -C 5.sim run EP=ocp OCP_DIR=<this checkout>)  # XSIM, the hard macro
```

| Run | Time | Result |
|---|---|---|
| `make regress SEEDS=100 REGRESS_JOBS=8 DMA=1` | 20 s | 0 of 100 failed (the EP model answers CRS in one seed in four). 7 rules are checked in no seed (`TL.ORDER-PC`, `PL.PERST`, `PL.HOT-RESET`, `PL.NOISE`, `DL.DOWN`, `PL.IDLE-TO`, `TL.CPL-WAIT`: they need runs of their own); `PL.SPEED` and `PL.EIOS` do not apply at Gen1 |
| `make regress SEEDS=20 REGRESS_JOBS=8 IFACE=phy` | 76 s | 3 of 20 fail, not yet looked into |
| Verilator against Icarus | 3 min (Icarus serial) | the same `===>` lines, on the serial line |
| `make EP=rtl run` | 9 s | PASS: the tester's faults, Recovery stage and Device Status after them; `IFACE=serial` too (84 s) |
| `make EP=rtl IFACE=serial A7RC=1 run` | 76 s | PASS: 0 violations; SKP Ordered Sets 1168-1200 symbol times apart |
| `run-pipe.sh` | 5 s | PASS |
| `run-dll-phy.sh` | 6 s | PASS: a corrupted sequence number, TLP byte or LCRC is Naked and replayed, a DLLP with a bad CRC dropped |
| `run-dll-phy.sh --inject=stp`, `--inject=end` | 6 s each | PASS, 0 errors: a TLP with its STP or END hit |
| `run-tl.sh` | 26 s | PASS: 25 steps, among them MSI (step 23), the DLL's errors, ERR_COR and ERR_FATAL, and a poisoned MWr ([#13](https://github.com/chili-chips/openCologne-PCIE/issues/13)) |
| `run-tlp-rx.sh` | 1 s | PASS: 20,000 random TLPs through the TL's receive side, good and bad, against a model of the spec |
| `run-tlp-tx.sh` | 1 s | PASS: 20,000 random TLPs through the TL's transmit side, with random credits, against a model of the spec |
| `run-pio.sh` | 10 s | PASS: `hw_pio` three ways (RAM; RAM + soc_if; soc_if), each about 2,800 random MemWr/MemRd and 5,000 CplDs against a reference memory, a soc_if memory model with random latency, SOC TLPs alongside |
| `run-cnt.sh` | 3 s | PASS: the link counters against a model |
| `run-rst.sh` | 1 s | PASS: `clk_rst_gen`, PERST# and `phy_rdy` each reset the MAC (`bench rst` in `run-regression.sh`) |
| `make EP=rtl A7RC_CASE=cfg-race CFG_RACE=20000 run` | 76 s | PASS: 20,000 reads of 1-16 DW and 1,996 config reads, 7.9 ms of link time, none lost |
| `make EP=rtl TX_RACE=1 A7RC_CASE=cfg-race run` | 60 s | caught: the planted race silences our EP after 450 memory and 46 config reads (4,000 asked); without it the same run passes |
| `make EP=rtl LITEPCIE=1 A7RC_CASE=cfg-dma CFG_DMA=2000 run` | 7 s | PASS: 2,000 config reads during the DMA both ways, 6.9 ms of link time, 2,665 buffers of 512 bytes each way; Completions in 2.5-9.5 us. A config read waits for no stream of DMA Completions to the user ([5.tlp](../2.rtl/5.tlp/README.md)) |
| `make EP=rtl LITEPCIE=1 TX_RACE=1 A7RC_CASE=cfg-dma run` | 31 s | caught: the planted race stops the DMA and the BAR reads; config reads are still answered |
| `make EP=rtl LITEPCIE=1 A7RC_CASE=cfg-dma CFG_DMA=1000 CFG_DMA_C2H=1 C2H_SRC=... run` | 3 s | PASS: 1,000 config reads while the DMA test's generator streams C2H at 217 MB/s (8 buffers of 4 KB, MPS 256); Completions in 3.4-19.6 us (mean 9.5): each waits for the writes queued before its request, 3 at most (`DMA_TX_BACKLOG`; D2a, [5.tlp](../2.rtl/5.tlp/README.md#completions-and-posted-writes-d2a)) |
| `... FC_RATE=24 run` | 3 s | PASS: the host returns credits at about 167 MB/s and the write queue never empties; Completions in 3.4-11.4 us (mean 7.9) |
| `make EP=rtl LITEPCIE=1 A7RC_CASE=bar-dma BAR_DMA_TLP=256 run` (CPU and DMA copy) | 38 s | PASS: 16 KB of 256-byte writes into BAR0 (firmware, 5.9-7.8 MB/s) per phase. H2C 209.3 MB/s alone, 19.8 with the writes, 8.8 with D2a kept (4%); CplD gaps up to 224 us. At MPS 128 the same, 7.9 MB/s, and FC.RETURN-10US notes a slow consumer, not a failure (#67) |
| `make MIX=1000 run` | 2 s | PASS: 1000 mix requests, 0 violations |
| `make TL=1 run` | 45 s | PASS: our TL's 444 Configuration and I/O completions match the EP model's, 0 differ |
| `make SIM_FAULT=crs`, `late`, `nocpl` run | 5 s each | `crs`, `late` PASS; `nocpl` FAIL on its request alone (`TL.CPL-ALL`), as designed |
| `make mutants` | 100 s | 0 of 56 missed, 36 n/a here |

**Throughput**, after a change on the data path: `bash run-perf.sh [PLUS_EDUBOS5=0|1] [PLUS_BAR2_BURSTPIO=0|1] [PLUS_DMA=0|1] [PLUS_DMA_ADDR64=0|1] [RC_HOST=<profile>] [MSI_EVERY=N]`, about two minutes. It builds our EP in a copy in `~/.cache`; options not given are 1 (the full build), except `PLUS_DMA_ADDR64`, 0. With it at 1 the DMA's buffers go above 4 GB (`obj/perf-<options>-a64/`). It runs at Max_Payload_Size 128 and 256 and prints the MB/s behind the [chart](../2.rtl/8.dma/README.md#performance-the-numbers-behind-the-chart) and the [table of each way in](../6.test/README.md#speed-of-our-access-methods): a CPU's 4-, 8- and 64-byte writes and reads on BAR0 and BAR2, the long transfers per BAR (`Stream()`), and LitePCIe's `dma_test` with 8 KB buffers, every word checked, then 512-byte buffers (`lp512.log`). `RC_HOST` picks the host (default `max_perf`), `MSI_EVERY` the driver's interrupt rate (default 64 there, 32 elsewhere). The rest of the tester follows, so the limit is 80 ms of link time (`RUN_SIM_US`). Logs: `obj/perf-<options>[-<profile>][-msi<N>]/`, e.g. `obj/perf-111/`. The regression runs it too (`perf`).

**Assertions inside our EP** ([`models/ep_sva.sv`](models/ep_sva.sv), `EP=rtl`, Verilator `--assert`) are bound into `pcie_core`, simulation only. Each stops the run at the clock an issue happens, whatever the timing; the host's checker sees the effect later, if at all.

| Assertion | Fails when | Issue |
|---|---|---|
| `a_skp` | in L0, no SKP Ordered Set on the PIPE for 1538 + 128 + 28 Symbol Times (4.2.7.1) | [#6](https://github.com/chili-chips/openCologne-PCIE/issues/6), fixed; kept as a guard |
| `a_skp_out` | an SKP Ordered Set the MAC takes for sent is not on the PIPE | [#6](https://github.com/chili-chips/openCologne-PCIE/issues/6), fixed; kept as a guard |
| `a_replay`, `a_replay_256` | TLPs sent are not Acked, and for the REPLAY_TIMER limit, 2 × 711 Symbol Times at Max_Payload_Size 128 and 2 × 1248 at 256 (3.5.2.1) in L0, no Ack releases one and no replay starts | [#3](https://github.com/chili-chips/openCologne-PCIE/issues/3) |
| `a_release` | a TLP goes out again 4 PCLK or more after its Ack came in | [#3](https://github.com/chili-chips/openCologne-PCIE/issues/3), [#42](https://github.com/chili-chips/openCologne-PCIE/issues/42) |
| `a_fc_init` | the DLL enters DL_Active, but the TL does not hold the InitFC credit limits of P, NP and Cpl (3.2.1) | none: fixed, the TL runs on `mac_rst_n` |
| `a_rx_full` | a received word finds the TL's queue full, which the credits should never let happen | |
| `a_idle` | Configuration.Idle or Recovery.Idle goes on to L0 without eight D0.0 data symbols in a row received since it began (4.2.6.3.6, 4.2.6.4.4) | [#33](https://github.com/chili-chips/openCologne-PCIE/issues/33), fixed: the MAC took a TS2's body as Idle data |
| `a_dis_scr` | Disable Scrambling, once set by the partner's TS2, drops outside Detect and a new Configuration (4.2.6.3.5); run with `SCRAMBLE=0` | [#10](https://github.com/chili-chips/openCologne-PCIE/issues/10), fixed: the MAC took the bit from each PCLK of Configuration.Complete |
| `a_tx_os` | in Polling, Configuration or Recovery (not their Idle states), from the EP's first TS there, a PIPE word that is no TS half and no K word of two 4-symbol ordered sets: a TS cut short, data or an empty word next to an SKP (4.2.7.1) | [#7](https://github.com/chili-chips/openCologne-PCIE/issues/7), fixed: TS flag a PCLK early, empty words around an SKP and between states, half-empty SKP word |

### WaveCrux decoders

Three sets of decoders work together, each on its own layer:

| Decoders | Show | Where |
|---|---|---|
| Ferrite's PIPE, Data Link Layer and serial-line decoders (free) | ordered sets, DLLPs, Ack/Nak, flow control, LCRC, TLP framing | [wavecrux-decoders `decoders/pcie`](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie) |
| Our TLP decoder (free) | every TLP named, each completion paired with its request | [wavecrux-decoders `decoders/pcie-tlp`](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie-tlp) |
| WaveCrux Pro PCIe TLP analysis | latency, timeouts, Base Spec rule checks, bus statistics | [WaveCrux docs](https://github.com/Ferrite-Engineering/wavecrux/blob/main/docs-site/docs/protocol-decoders.md#pcie-tlp-analysis) |

Ferrite's DLL decoder names each TLP from the PIPE bits (`TLP seq=5 MWr32 len=1`). Our TLP decoder reads the host's TLP stream from `tb.g_rc.u_rc` (`tx_` RC -> EP, `rx_` EP -> RC), from transaction taps we added to pcieVHost ([below](#transaction-taps-a-test-platform-at-every-layer)). With `EP=rtl`, all three sets also decode our EP's own layers, from the PIPE to the firmware ([Viewing the EP in WaveCrux](#viewing-the-ep-in-wavecrux)).

### Transaction taps: a test platform at every layer

Each pcieVHost reports every TLP and DLLP it sends and receives on ports of its own, at the PIPE, Data Link and Transaction layers ([how it works](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#transaction-taps)). Both sides have them: the host `RCPIPEx1__pcieVHost` and the EP model `EPPIPEx1__pcieVHost_DUT`. Each gets a decoder page, `tb.g_rc.u_rc` and `tb.g_ep_model.dut.bfm_pcie`, with the same names by link direction (dn = RC -> EP, up = EP -> RC). With `EP=rtl`, the host's `dll_rx_*` can drive a TL under test, and its taps are the reference for the DUT's own TL and DLL.

### Viewing the EP in WaveCrux

With `EP=rtl`, `DUMP=1` gives our EP a WaveCrux decoder page at every layer boundary. A guided tour of one run, with pictures: [WAVECRUX.md](WAVECRUX.md).

### Choosing the user code

Each VProc node runs a C/C++ program with entry point `VUserMain<n>()`, `n` being the node number. The make file compiles them into `obj/<sim>/libuser.a` and links that into the simulation. Four command-line variables choose what goes in:

| Variable | Default | What it does |
|---|---|---|
| `USER_C` | `VUserMain1.cpp` (`EP=model`), none (`EP=rtl`) | our programs: one `VUserMain<n>` per node (1 = EP model, 0 = native CPU), plus any helper files they need. The host (openPCIE's `VUserMain2.cpp`, `a7rc_check.cpp` and `ltssm.c`) is always added |
| `USRCODEDIR` | `5.sim/usercode` | the directory all of `USER_C` is read from; it is also on the include path |
| `OPTFLAG` | `-O2 -g` | compiler flags for the models and the user code (the VIP libraries are built `-O2 -g` too); `-O0` and `-O2` must give the same result |
| `USRSIMFLAGS` | empty | extra simulator flags, e.g. a define: `+define+X` for Verilator and JanusHDL, `-DX` for Icarus |

```sh
make USER_C="VUserMain1.cpp my_checks.cpp" run   # add a helper file
make USRCODEDIR=$HOME/tests/ep run                # another EP model program, same file names
```

A different test is a different `USER_C` or `USRCODEDIR`, with no make file change. Run `make clean` after changing `OPTFLAG`: built object files are not recompiled.

### Verilator, Icarus and JanusHDL, side by side

The same bench on the three simulators, `EP=model`, tester ([tool versions](../4.build/README.md#tool-versions)):

| | Verilator | Icarus | JanusHDL |
|---|---|---|---|
| Host results (`===>` lines) | all rules pass | identical, line for line | identical, line for line |
| Packet display (every TLP, DLLP and ordered set) | reference | identical | identical |
| `IFACE=serial` | all rules pass | identical | identical |
| Simulation built | once, to a native executable | once, to `vvp` code | at every run (analysis and elaboration: 30 ms) |
| C models reached via | DPI-C | VPI | VPI, the Icarus build of the models |
| Waveform, `DUMP=1` | `--trace-fst`, the signals `tb.sv` picks | `vvp -fst`, the same | `--fst`, every signal |
| `EP=rtl` | yes | yes: `A7RC=1` gives the same `===>` lines as Verilator; `IFACE=serial` passes, timing lines a few ns apart (our PHY on 4 states). The RTL avoids what Icarus 14 cannot take: an instance in a generate block with the module's interface instances ([iverilog#1957](https://github.com/steveicarus/iverilog/issues/1957)), `?:` between enum values (if/else instead, [#18](https://github.com/chili-chips/openCologne-PCIE/issues/18)), an enum parameter set by a cast (`tl_pkg` `PCIE_MPS_SZ` names members, [iverilog#2288](https://github.com/steveicarus/iverilog/issues/2288)), a variable index into a struct member (a local copy, [iverilog#1895](https://github.com/steveicarus/iverilog/issues/1895)), a member of a struct parameter, a member of an interface port read after the port went on to an instance. The Makefile hands it copies for `unique if` ([iverilog#1820](https://github.com/steveicarus/iverilog/issues/1820)) and eduBOS5 through sv2v (`inside`, [iverilog#1092](https://github.com/steveicarus/iverilog/issues/1092), and its `?:` between enum values; `ICA_CPU`); the CSR structs are packed (`4.build/MakefileCSR`) | yes, from 0.34.0 ([#59](https://github.com/chili-chips/openCologne-PCIE/issues/59), [#24](https://github.com/chili-chips/openCologne-PCIE/issues/24), [#30](https://github.com/chili-chips/openCologne-PCIE/issues/30)) |
| Electrical idle on the line | `NOSIG` (the K flag and `0xFF`) per symbol on the PIPE; constant 0 on the serial line | the same | the same |
| Open source | yes | yes | no: free of charge, closed source |

Four fixes got there, all in openPCIE's `pcievhost-speed.patch`:

1. upstream's PIPE wrapper hid `Z` from the model (openPCIE issue 53);
2. electrical idle is a driven value, `NOSIG`, with no `Z` and no Verilator side-band ([#17](https://github.com/chili-chips/openCologne-PCIE/issues/17));
3. the wrapper put X and Z on the line at time 0 (issue 55);
4. its RX sample changed on the edge the model reads it on, so the read landed one symbol apart depending on each simulator's scheduling (issue 56).

### Build defines

| Define | Set in | Effect | Origin |
|---|---|---|---|
| `RC_GEN=2` | `Makefile` | the host advertises Gen2, and changes the link to Gen2 when the EP offers it | openPCIE |
| `A7RC_EP_EXPECT` | `Makefile` (`EP=rtl`) | the host's expectations of our EP: `usercode/a7rc_ep.h` | openPCIE |
| `SIM_SERIAL` | `Makefile` (`IFACE=serial`, `phy`) | the host does 8b/10b and scrambling itself, on the serial line | openPCIE |
| `A7RC_LITERAL` | `Makefile` (`A7RC`) | `1`: the host sends only what the lab RC sends; `0`: the tester | openPCIE |
| `VPROC` | `Makefile` | the HAL's VProc back end (`csr_regs.h`, `pcie.c`), compiled with `CPU=vproc` | ours |
| `IFACE_PHY` | `Makefile` (`IFACE=phy`) | `VUserMain1.cpp` scrambles at the PIPE, without 8b/10b | ours |
| `CDR_MODEL=FAST` | `Makefile` (`EP=rtl IFACE=serial`, `IFACE=phy`) | the SerDes BFM's CDR model | ours |
| `SOC_CPU_VPROC` | `Makefile` (`CPU=vproc`, `iss`) | `soc_top.sv` puts `soc_cpu.VPROC.sv` in the CPU socket | ours |
| `RISCV_FORMAL` | `Makefile` (`EP=rtl DUMP=1`) | eduBOS5 drives its RVFI outputs, for the CPU's WaveCrux page | ours |

`tb.sv` has no defines. Its settings are parameters, which the Makefile passes to each simulator (`TB_PARAMS`: Verilator `-G`, Icarus `-Ptb.`, JanusHDL `-g`):

| Parameter | Set by | Effect |
|---|---|---|
| `EP_RTL` | `EP=rtl` | our EP RTL instead of the EP model |
| `IFACE_SERIAL` | `IFACE=serial`, `phy` | the host on the serial line |
| `IFACE_PHY` | `IFACE=phy` | the EP model behind our PHY (`ep_model_phy`) |
| `DUMP` | `DUMP=1` | writes the FST of the mode ([above](#running-the-co-simulation); JanusHDL: its own `--fst`) |
| `PPM`, `RX_RETIME`, `POL_DN` | `PPM`, `RETIME`, `POL` | see the [make options](#make-options) |

The DUT and the host sit in generate blocks, one per setting (`tb.g_ep_model.dut`, `tb.g_ep_rtl.dut`, `tb.g_ep_rtl_serial.dut`, `tb.g_ep_phy.dut`, `tb.g_ep_serial.dut`; the host `tb.g_rc.u_rc` or `tb.g_rc_serial.u_rc`). A mode compiles only its own blocks' modules. Verilator resolves a dotted reference even in a block not taken, so the references into `top`, `pcie_top` and `ep_model_phy` (the SerDes pins of `top`, three dumps) live in [`models/tb_glue_*.sv`](models). The mode that compiles them binds them into `tb` (`TB_GLUE`).

The model's own defines (`EXCLUDE_LTSSM`, `VPROC_SV`, `ICARUS`, `VPROC_BYTE_ENABLE`, ...): [openPCIE_BFM, build defines](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#build-defines).

### From XSIM to Verilator, via Icarus

openPCIE runs its co-simulation on XSIM, for the encrypted Artix-7 hard macros. Here all RTL is open, so it moved to Verilator and Icarus. What that took (libraries per simulator, every module present, `NOSIG`, one LTSSM on both sides, macro order, portable delays): [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#from-xsim-to-verilator-via-icarus).

### VIP versions and local changes

VProc, pcieVHost and mem_model, their versions and our changes to them belong to openPCIE_BFM: [versions](https://github.com/chili-chips/openPCIE_BFM/blob/main/1.upstream/vip/README.md), [patches](https://github.com/chili-chips/openPCIE_BFM#file-structure). This repo carries only the rv32 ISS itself: [wyvernSemi/rv32](https://github.com/wyvernSemi/rv32) `main` 774d84fa, copied into [`vip/rv32`](vip/README.md) by [`tools/vip-import.sh`](tools/vip-import.sh) and **modified** as follows:

| File | Change | Why |
|---|---|---|
| rv32 `src/rv32csr_cpu.cpp` (in [`models/rv32/rv32-openpcie.patch`](models/rv32/rv32-openpcie.patch), from openPCIE) | the timer-compare check in `process_interrupts()` no longer charges cycles | it added 2 cycles to every instruction |
| rv32 `src/rv32i_cpu.cpp` (same patch) | `sw`, `sh` add the store extra cycles | upstream adds the load ones |
| [`models/rv32/usercode/rv32_timing_config.h`](models/rv32/usercode/rv32_timing_config.h) | PicoRV32, eduBOS5 2-/3-stage timing tables, measured on openPCIE's SOC RTL | see openPCIE's [Our Local VIP Improvements](https://github.com/chili-chips/openPCIE/blob/main/5.sim/README.md#our-local-vip-improvements) |
| [`models/rv32/usercode/VUserMain0.cpp`](models/rv32/usercode/VUserMain0.cpp) | no fetch/load wait states; bus credit; waits for reset release, restarts on reset | the same |

The rv32 integration code in `models/rv32/usercode` is openPCIE's, without its `COUNTERS` (Zicntr) option.

## VProc Software

A VProc program is C or C++ with `VUserMain<n>()` as its entry point. Its C++ API, and the `mem.h` API to the sparse memory: [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#vproc-and-memh-api). Headers are in `$VIP_DIR/include` ([Running the co-simulation](#running-the-co-simulation)).

<div align="center">
<img alt="soc_cpu VProc software stack" src="../0.doc/5.sim/soc-cpu-vproc-stack.png" width=800>
</div>

### The CPU node: three ways to run the SOC's software

With `EP=rtl`, node 0 can stand in for eduBOS5 in the SOC's CPU socket ([`models/soc_cpu.VPROC.sv`](models/soc_cpu.VPROC.sv), on the same `soc_if` bus). `CPU` picks one of three ways, as on openPCIE:

- **RTL** (`CPU=rtl`, default): eduBOS5 itself runs `firmware.hex`, as in the bitstream. This is the reference.
- **Native** (`CPU=vproc`): the firmware's own sources, compiled for the host, drive the bus ([HAL](#hal)); [`usercode/VUserMain0.cpp`](usercode/VUserMain0.cpp) calls them.
- **ISS** (`CPU=iss`): the [rv32](https://github.com/wyvernSemi/rv32) instruction set simulator runs the real RISC-V `firmware.elf`, interpreting real instructions rather than executing them in RTL. Its integration program ([`models/rv32/usercode`](models/rv32/usercode)) routes each load and store to the memory model, to a bus transaction on the SOC, or back to the ISS. The ISS sources, with openPCIE's fixes, are in [`vip/rv32`](vip/rv32).

The ISS reads its options from `vusermain.cfg`, as a command line for `vusermain0`. Timing models make it count cycles like a given core; `-V EDUBOS5STG2` (2-stage eduBOS5) or `-V EDUBOS5STG3` match ours.

**The ISS in WaveCrux.** The SOC's `rvfi` stays 0 under the ISS. It runs its instruction loop in C and calls back only for memory, unimplemented instructions and interrupts, so no retired instruction reaches the HDL. Its loads and stores to the SOC still show as bus transactions (`soc_if`). A subset (`rvfi_valid`, `rvfi_pc_rdata`, `rvfi_insn`) would need a per-instruction ISS hook and a VProc write per instruction, which slows it down. Not worth it: the ISS has better tools, `-r` (run-time disassembly in the log) and `-g` (gdb). WaveCrux matters for the RTL CPU, which has neither.

`-h` prints the help:
```
Usage:vusermain0 -t <test executable> [-hHebdrgxXRcI][-n <num instructions>]
      [-S <start addr>][-A <brk addr>][-D <debug o/p filename>][-p <port num>]
      [-l <line bytes>][-w <ways>][-s <sets>][-j <imem base addr>][-J <imem top addr>]
      [-P <cycles>][-x <base addr>][-X <top addr>][-V <core>]
   -t specify test executable/binary file (default test.exe)
   -B specify to load a raw binary file (default load ELF executable)
   -L specify address to load binary, if -B specified (default 0x00000000)
   -n specify number of instructions to run (default 0, i.e. run until unimp)
   -d Enable disassemble mode (default off)
   -r Enable run-time disassemble mode (default off. Overridden by -d)
   -C Use cycle count for internal mtime timer (default real-time)
   -a display ABI register names when disassembling (default x names)
   -T Use external memory mapped timer model (default internal)
   -H Halt on unimplemented instructions (default trap)
   -e Halt on ecall instruction (default trap)
   -E Halt on ebreak instruction (default trap)
   -b Halt at a specific address (default off)
   -A Specify halt address if -b active (default 0x00000040)
   -D Specify file for debug output (default stdout)
   -R Dump x0 to x31 on exit (default no dump)
   -c Dump CSR registers on exit (default no dump)
   -g Enable remote gdb mode (default disabled)
   -p Specify remote GDB port number (default 49152)
   -S Specify start address (default 0)
   -I Enable instruction cache timing model (default disabled)
   -l Specify number of bytes in icache line (default 8)
   -w Specify number of ways in icache (default 2)
   -s Specify number of sets in icache (default 256)
   -j Specify cached IMEM base address (default 0x00000000)
   -J Specify cached IMEM top address (default 0x7fffffff)
   -P Specify penalty, in cycles, of one slow mem access (default 4)
   -x Specify base address of external access region (default 0xFFFFFFFF)
   -X Specify top address of external access region (default 0xFFFFFFFF)
   -V Specify RISC-V core timing model to use (default "DEFAULT")
   -h display this help message
```

## Debugging Code

The simulation is one native process that includes the user programs, so the host `gdb` debugs them directly. Build with `-g` (the default `OPTFLAG`):

```sh
gdb --args obj/verilator/Vtb                                          # Verilator
gdb --args vvp -n -M obj/icarus -m VProc obj/icarus/sim               # Icarus
(gdb) break VUserMain2
(gdb) run
```

Unlike XSIM, there is no simulator kernel to attach to. The breakpoint stops the whole simulation, and you inspect the host program's C++ state (a TLP it built, the BAR values it read) as in any program.

Code on the rv32 ISS uses the RISC-V `gdb`. With `-g` in `vusermain.cfg`, the ISS opens a TCP port and prints its number (e.g. `RV32GDB: Using TCP port number: 49152`); `(gdb) target remote :49152` connects. Details: [ISS manual](https://github.com/wyvernSemi/rv32/blob/main/iss/doc/iss_manual.pdf).

## The mem_model Co-Simulation Sparse Memory Model

A sparse memory in C, part of pcieVHost, shared by VProc programs and the `mem_model` HDL component: [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#vproc-and-mem_model). How this repo builds it in: [`models/cosim/README.md`](models/cosim/README.md).

## Driving the PCIE Link

The EP has a single x1 PIPE port, 64 bits wide (`pipe_top`). `pcieVHostPipex1`, the PIPE wrapper of the pcieVHost model, drives it at Gen1 (Gen2 only when the EP offers it; ours is Gen1). A 64-bit PIPE carries eight symbols per PIPE clock, so `pclk` runs at `pcieclk`/8: 31.25 MHz against Gen1's 250 MHz symbol clock. Configuring and driving the model: [the HDL component](https://github.com/chili-chips/openPCIE_BFM/blob/main/1.upstream/pcievhost-guide/README.md#the-hdl-component) in openPCIE_BFM.

## HAL

One HAL, [`csr_regs.h`](../4.build/csr_build/csr_regs.h), serves the firmware both on eduBOS5 and compiled for the host in co-simulation. Only its back end changes: the lines under `#ifdef VPROC` turn each access into a _VProc_ bus cycle. The design is openPCIE's ([HAL](https://github.com/chili-chips/openPCIE/blob/main/5.sim/README.md#hal)).

- `make -f MakefileCSR` in `4.build` generates the CSR RTL and the C header `csr.h` from the single register map, `csr_build/csr.rdl`.
- The accessors take register offsets and the CSR base address from `csr.h`: `CSR_REG32()` and `CSR_WR32()` for a whole register; `CSR_GET()`, `CSR_SET()` and `CSR_RMW()` for one field.
- On eduBOS5 they become loads and stores (`lw`, and `sb`, `sh` or `sw` as wide as the field's bytes).
- On the host (C with `VPROC` defined) they become _VProc_ bus cycles: `VRead`, `VWrite`, or `VWriteBE` with the byte enables of the core's store, each followed by `CSR_VP_GAP` (8) idle SOC cycles.

Two more host differences:

- **Entry point:** every _VProc_ node starts at `VUserMain<n>`, and the simulator has its own `main()`. So the firmware is compiled with `-Dmain=fw_main`, and a `VUserMain0` shim calls it.
- **Halt:** `halt()` in [`3.sw/common/pcie.c`](../3.sw/common/pcie.c) ends in an endless loop. Under `VPROC` the loop ticks the _VProc_ node, so the simulation runs on to its end.

`make EP=rtl CPU=vproc run` runs it on node 0 ([above](#the-cpu-node-three-ways-to-run-the-socs-software)).

## References
- [Logic sim using pcieVHost and 3rd Party PCIe](https://www.linkedin.com/pulse/case-study-logic-simulation-environment-using-third-party-southwell-tyere)
- [VProc](https://github.com/wyvernSemi/vproc)
- [mem_model](https://github.com/wyvernSemi/mem_model)
- [PCIe VHost Model](https://github.com/wyvernSemi/pcievhost)
- [rv32 RISC-V ISS](https://github.com/wyvernSemi/rv32/tree/main/iss)
- [cocotbext-pcie](https://github.com/alexforencich/cocotbext-pcie): Alex Forencich's PCIE models for cocotb (Python)
- [qemu-PCIe-AI](https://github.com/intergalaktik/qemu-PCIe-AI): this bench's RTL and host as a PCIe card in a QEMU Linux guest, for real drivers and CI ([how we use it](../README.md#-qemu-for-driver-development-and-ci))
- [WaveCrux PCIE decoders](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie): PIPE and DLL traffic as transactions in the waveform
- [WaveCrux TLP decoder](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie-tlp): our TLP plugin, every TLP named, each completion paired with its request
- [WaveCrux RV32 ISA decoder](https://github.com/Ferrite-Engineering/wavecrux/tree/main/assets/decoders/isa/riscv): RISC-V instructions in the waveform
- [SystemRDL](https://www.accellera.org/downloads/standards/systemrdl)
- [PeakRDL and SystemRDLcompiler](https://github.com/SystemRDL)

--------------------
#### End of Document
