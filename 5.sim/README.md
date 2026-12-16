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

The top-level test bench drives the DUT's PCIE link with [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM), our PCIE model on Simon Southwell's pcieVHost and VProc, in the submodule [`vip/openPCIE_BFM`](vip): the host, its PIPE wrappers and the Artix-7 RC model come from there. How the model works: [its README](https://github.com/chili-chips/openPCIE_BFM#openpcie_bfm).

<div align=center>
<img alt="openCologne-PCIE test bench: the host RCPIPEx1__pcieVHost at VProc node 2 on top, driving the DUT at its 64-bit PIPE interface below it: MAC, DLL and TL RTL, the CSR registers and the SOC CPU socket (soc_cpu.VPROC at node 0, or eduBOS5)" width=1000 src="../0.doc/5.sim/tb-structure.drawio.png">
</div>

`CPU=rtl | vproc | iss` picks the SOC CPU ([below](#the-cpu-node-three-ways-to-run-the-socs-software)). Two switches set the rest:

- **`EP`:** the endpoint, our RTL or a model.
- **`IFACE`:** where the host meets it, the PIPE or the serial line. `IFACE=serial` adds the PHY: with `EP=rtl`, `tb.sv` puts all of `top` under the host instead of `pcie_top` in the `phy_top` socket; with `EP=model`, the EP model serialises itself. `IFACE=phy` puts the EP model behind our PHY, the host on the serial line.

Each VProc instance is a node with its own program, `VUserMain<n>` for node `n`:

| Node | Model | Program | Role |
|---|---|---|---|
| 2 | `RCPIPEx1__pcieVHost` | openPCIE_BFM's [`3.sw/a7rc/VUserMain2.cpp`](https://github.com/chili-chips/openPCIE_BFM/tree/main/3.sw/a7rc) | the host, openPCIE's [Artix-7 RC model](#the-host-openpcies-artix-7-rc-model): trains the link, then sends the RC firmware's requests: IDs, BAR sizing and assignment, a write and a read in BAR0; then, as the tester, the stages [below](#the-host-openpcies-artix-7-rc-model) |
| 1 | `EPPIPEx1__pcieVHost_DUT` (`IFACE=serial`: `PcieVhostSerial`; `IFACE=phy`: `ep_model_phy`) | [`usercode/VUserMain1.cpp`](usercode/VUserMain1.cpp) | the EP model ([`stubs`](stubs/README.md)), an option next to the EP RTL + firmware: `EP=model` |
| 0 | `soc_cpu.VPROC` | native C/C++, or the rv32 ISS | the SOC's CPU, in place of eduBOS5, with `CPU=vproc` or `CPU=iss` (below) |

The model can print the traffic of both link directions to the console, layer by layer; [`hex/ContDisps.hex`](hex/ContDisps.hex) selects what is shown.

## Scope: unit debug, then top-level validation

Every layer is covered twice, on purpose: block-level test benches debug each unit alone; the top level validates them together, with an independent host. This matters most for the PHY: only the top level checks it against our MAC, DLL, TL and firmware.

| Level | Where | Purpose | Link partner |
|---|---|---|---|
| Top | `5.sim` (here) | validates the units together: MAC + DLL + TL RTL and firmware (enumeration, configuration, PIO); with `IFACE=serial`, also our PIPE and the SerDes BFM | openPCIE's Artix-7 RC model, in `RCPIPEx1__pcieVHost` |
| DLL over PIPE + PHY | [`2.rtl/4.dll/sim`](../2.rtl/4.dll/sim) | unit debug: DLL, MAC/LTSSM, PIPE and SerDes BFM on the serial line | a second copy of the same stack |
| PIPE | [`2.rtl/2.pipe/sim`](../2.rtl/2.pipe/sim) | unit debug: `pipe_top` | a SerDes that answers late, wrong or not at all |

How to run each, and today's status: [Simulation, layer by layer](../2.rtl/README.md#simulation-layer-by-layer).

`IFACE` sets the top level's depth:

- **`pipe`**: the host sits at the PIPE. Fast (eight symbols per 31.25 MHz clock), and a failure points at MAC, DLL, TL or firmware.
- **`serial`**, `EP=rtl`: the real PHY is in; the host drives the serial line. Slower (2.5 Gb/s bit rate), but covers the whole stack, on the open-source [SerDes BFM](https://github.com/chili-chips/openSERDES_BFM), so anyone can run it.
- **`serial`**, `EP=model`: the serial line without the GateMate PHY; EP model and host are both upstream's `PcieVhostSerial`. Checks the host and its spec checker on the line (8b/10b, scrambling, the speed change), on Verilator and Icarus, against a known-good EP.
- **`phy`** (`EP=model` only): the real PHY of `EP=rtl IFACE=serial`, with the EP model on its PIPE in place of our MAC, DLL, TL and SOC. Both ends are known-good models, so a failure points at the PHY: `pipe_top`, the SerDes BFM or `phy_top`.

### A host already proven against real silicon

`RCPIPEx1__pcieVHost` is openPCIE_BFM's x1 PIPE wrapper fixed to the RC role ([Layout](https://github.com/chili-chips/openPCIE_BFM#file-structure)). On openPCIE the same model was validated against the AMD `PCIE_2_1` hard macro ([Credits](https://github.com/chili-chips/openPCIE_BFM#credits-and-acknowledgments)).

- An EP that passes against this model in simulation stands a better chance of working first time in hardware, when a physical Artix-7 running openPCIE as the RC drives our GateMate EP over the [openPCIE backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb).

### An Artix-7 RC profile for the host

Speaking the same PCIE is not behaving the same: as the RC, pcieVHost runs its own LTSSM, timers and credits. On openPCIE the model was measured against the `PCIE_2_1` hard macro, profiled and checked against it, so our EP meets the RC it meets in the lab: [openPCIE_BFM, calibrated against the hard macro](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#calibrated-against-the-hard-macro).

## Block-level flows

The layers below have their own flows, next to their RTL: [PIPE](../2.rtl/2.pipe/sim/), [MAC](../2.rtl/3.mac/sim/), [DLL](../2.rtl/4.dll/sim/), the last one with two link partners over their PHYs.

## Running the co-simulation

Open-source simulators: Verilator (default) or Icarus Verilog. [JanusHDL](https://que.no/janushdl/), free but closed source, is an option. From `5.sim`, on Linux or WSL:

```sh
make run                     # Verilator
make SIM=icarus run          # Icarus Verilog
make SIM=janushdl run        # JanusHDL (0.34.0, --strict); EP=model and EP=rtl
make DUMP=1 run              # also write tb.fst
make IFACE=serial run        # the EP model and the host on the serial line
make EP=rtl run              # our EP RTL (the default build), the host at the PIPE (needs yosys-config: GateMate cell models)
make EP=rtl IFACE=serial run # the same with the real PHY, the host on the serial line
make IFACE=phy run           # the EP model behind the real PHY, the host on the serial line
make EP=rtl DUMP=1 run       # also write tb_rtl.fst: every layer of the EP, for WaveCrux
```

`DUMP=1` writes the FST natively (Verilator `--trace-fst`, Icarus `vvp -fst`, JanusHDL `--fst`: every signal):

- **`EP=model`: `tb.fst`.** The PIPE link both ways, its clock and reset, and one decoder page per pcieVHost (`tb.g_rc.u_rc`, `tb.g_ep_model.dut.bfm_pcie`): every decoder input (PIPE, DLL, TLPs), under the names WaveCrux auto-binds. `IFACE=serial`: `tb_serial.fst`, the serial line (`tb.ser_dn_line`, `tb.ser_up_line`); on Icarus also the ports of both models (Verilator: `tb.vlt` keeps the upstream models out). `IFACE=phy`: `tb_phy.fst`, the line, the PIPE of our PHY (`tb.g_ep_phy.dut.pipe_mac`), the PHY inside, and the EP model's page (`tb.g_ep_phy.dut.bfm_pcie`), about 43 MB.
- **`EP=rtl`: `tb_rtl.fst`** (`IFACE=serial`: `tb_rtl_serial.fst`). A decoder page at every layer boundary of our EP ([below](#viewing-the-ep-in-wavecrux)).
- **Session.** [`tb.DLL-PIPE.wavecrux`](tb.DLL-PIPE.wavecrux) opens the tracked [`tb.fst`](tb.fst) (Verilator run) with Ferrite's PIPE and DLL decoders on both directions. It binds signals by number: after a change to the dumped signals, run [`tools/wavecrux-rebind.py`](tools/wavecrux-rebind.py) on it.
- **lz4.** Verilator 5.055 has its own FST writer, which needs the lz4 headers (`liblz4-dev`).

**VIP.** VProc, pcieVHost and mem_model come from the openPCIE_BFM submodule ([`vip`](vip/README.md)); our own models are in `models/`. The first build compiles the VIP once into `~/.cache/opencologne-pcie/vip`, the Makefile's `$VIP_DIR`, with the BFM's `4.build/build-vip.sh` ([How to use it](https://github.com/chili-chips/openPCIE_BFM#how-to-use-it-in-your-project)). Every simulator reads the same sources: the BFM's lists (`2.rtl/bfm.filelist`, then `$VIP_DIR/vip.filelist`), the EP's, then [`tb.f`](tb.f), rendered by [`filelist.sh`](../4.build/hw_build/filelist.sh) into `obj/<build>/hdl.f`. With its coroutine VProc, an `EP=model` run takes about 1 s, and 100 seeds, 8 at a time, about 19 s, all PASS.

**EP and host.**

- `EP=rtl`: the EP RTL + firmware ([`pcie_top.filelist`](../2.rtl/pcie_top.filelist), plus [`ep_rtl.f`](ep_rtl.f)), the host in the `phy_top` socket through [`models/phy_vproc_rc.sv`](models/phy_vproc_rc.sv).
- `EP=model` (default): the EP model `EPPIPEx1__pcieVHost_DUT`, a second pcieVHost in EP mode at node 1 ([`stubs`](stubs/README.md)).
- The host is `RCPIPEx1__pcieVHost` at node 2, running openPCIE's Artix-7 RC model ([below](#the-host-openpcies-artix-7-rc-model)).

**A passing run** trains the link to L0, then sends the RC firmware's requests: Vendor and Device ID, the six BARs sized, BAR0 assigned, Memory Space and Bus Master enabled, a write and a read in BAR0; in the default tester mode, then the tester's stages ([below](#the-host-openpcies-artix-7-rc-model)). It ends with `===> RC MODEL RESULT: PASS`; with `EP=rtl` our firmware serves the requests and sets `fw_pass`. The model ends the simulation itself; a FAIL, or no result by the [`tb.sv`](tb.sv) time limit `RUN_SIM_US`, ends it with `$fatal`, so `make run` exits non-zero.

**Serial line.**

- `EP=rtl IFACE=serial`: `tb.sv` puts `top` under the host: `phy_top` with `pipe_top` ([`top.filelist`](../2.rtl/top.filelist)) and the open-source SerDes BFM (its `bfm.filelist`), on a 2.5 Gb/s serial line. The host is then upstream's `PcieVhostSerial`, at node 2 with the same model, without our PIPE wrapper's transaction taps.
- It runs with `Gen2Clk = 1` and twice the Gen1 clocks (500 MHz, 5 GHz), divided by 2 at Gen1 (upstream's `Gen2Clk = 0` drove the bit clock twice: [issue 58](https://github.com/chili-chips/openPCIE_BFM/blob/main/1.upstream/README.md#simulation-issues)).
- `EP=model IFACE=serial`: the same host; the EP model is a second `PcieVhostSerial` (`EndPoint = 1`, node 1), as in openPCIE's `IFACE=serial` run.
- `IFACE=phy`: the same host; under it [`models/ep_model_phy.sv`](models/ep_model_phy.sv) ([`ep_phy.f`](ep_phy.f)): `phy_top` as in `top`, with the EP model (`PIPEx1__pcieVHost`, node 1, `VUserMain1.cpp`) on its PIPE through openPCIE_BFM's `pipe_mac_adapter.sv`, the MAC side of a PIPE ([Layout](https://github.com/chili-chips/openPCIE_BFM#file-structure)). The PHY does 8b/10b, the EP model scrambles (`IFACE_PHY`). The resets are those of `clk_rst_gen`: PIPE Reset# here is also the SerDes PLL reset, so PCLK runs only after it, and the adapter's own PIPE reset stays open. Measured (2026-11-14, `tb_phy.fst`): PCLK from 0.56 µs, PhyStatus low 1.17 µs, receiver found 1.52 µs, P0 granted 1.62 µs, RxValid from 12.05 µs to the end of the run.

### The host: openPCIE's Artix-7 RC model

The host is openPCIE's [Artix-7 RC model](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md): what the lab RC sends, from link training to the RC firmware's requests and their pacing. It runs at the PIPE or, with `IFACE=serial`, on the serial line, with 8b/10b and scrambling on. At the PIPE it scrambles too against our EP RTL (`A7RC_PIPE_SCRAMBLE`, as the lab RC); against the EP model it sets Disable Scrambling. [`usercode/a7rc_ep.h`](usercode/a7rc_ep.h) says what it expects of our EP RTL; the EP model matches the RC model's own EP.

**From the submodule.** The host, its checker, `ltssm.c` and the two build patches are openPCIE_BFM's (`3.sw/a7rc`, `3.sw/ltssm`, `1.upstream/patches`; [Layout](https://github.com/chili-chips/openPCIE_BFM#file-structure)). To update: `git submodule update --remote 5.sim/vip/openPCIE_BFM`, then `bash run-sanity.sh`.

It replaced our own host: upstream's pcieVHost 1.9.3 in RC mode, unmodified, with host programs of ours. Against our EP RTL:

| | Upstream pcieVHost 1.9.3 RC | Artix-7 RC model |
|---|---|---|
| Link training | to L0, shortened (`LTSSM_ABBREVIATED`: 16 TS1 in Polling.Active) | to L0 as the lab RC: full length, its TS counts and timeouts; Gen2 if the EP offers it |
| FC init against the one InitFC1 and one InitFC2 set our DLL sent then ([#5](https://github.com/chili-chips/openCologne-PCIE/issues/5)) | hangs: after FC_INIT1 it waits for all three InitFC types again | completes on our first InitFC2 or UpdateFC, as the spec has it |
| Requests | as fast as the model can send them, back to back ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)) | the RC firmware's, with its think times, as on the lab RC; then, in the default tester mode, the tester's stages, below (`A7RC=1`: the lab RC's requests only) |
| Spec checks | none | every TLP and DLLP, against PCIe Base 2.1 rules ([drive and check](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#drive-and-check)) |
| Result | stops in FC init, no TLP sent | `RC MODEL RESULT: PASS`, `fw_pass` set, no violation, in both modes (`A7RC=1` and the default tester) |

**Tester and literal.** The default tester runs the lab RC's sequence, then what the spec allows but its firmware never sends; `A7RC=1` is literal, only what the lab RC sends. Its stages and its spec checker: [openPCIE_BFM, drive and check](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#drive-and-check). EP DMA under credit starvation runs only with `DMA=1`, on the EP model; our EP's DMA has its own stage (`LITEPCIE=1`). The MSI stage (`Msi()`) runs by default: the firmware answers its doorbell (`3.sw/EP/main.c`), the EP model through openPCIE_BFM `ep_msi.h`; both pass (`TL.MSI`, `CFG.MSI-CAP`).

- **Against our EP** (2026-11-29) the tester run passes, on the PIPE and on the serial line. Fixed: Device Status after the host's faults: Correctable and Fatal Error Detected, and no UR Detected for a poisoned write (`CFG.ERR-STATUS`, [#13](https://github.com/chili-chips/openCologne-PCIE/issues/13)); the host's Recovery: the EP follows it, retrains when REPLAY_NUM rolls over, and starts no packet until it is back in L0 ([#9](https://github.com/chili-chips/openCologne-PCIE/issues/9)); Receiver Errors, a disparity or code error on the serial line, Naked ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3)); the Nak after a nullified TLP ([#29](https://github.com/chili-chips/openCologne-PCIE/issues/29)), no replay after held Acks or a lost TLP ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3)), an Ack of a TLP never sent taken as one, and the SKP interval (`PL.SKP`, [#6](https://github.com/chili-chips/openCologne-PCIE/issues/6)). Back-to-back TLPs and the host's posted burst pass since the DLL's RX ring (2026-11-27, [#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)). The InitFC after every Recovery (`FC.INIT-ORDER`), Unsupported Request for reads longer than 1 DW (`TL.UR`) and reads that return data older than an earlier write (`TL.ORDER`) are fixed.
- **The host faults** (openPCIE_BFM `Faults()`: a lost TLP, a nullified one, a skipped sequence number, a bad ECRC, an Ack for a TLP never sent, a Nak that acknowledges, Acks held until REPLAY_NUM rolls over, and on the serial line a disparity and a code error). Our EP and the EP model pass all of them, and the Device Status after them.

**Spec checker.** Every TLP and DLLP is checked against 97 PCIe Base 2.1 rules; any violation fails the run. The tester's random mix is seeded (`make SEED=N`, `make regress`). The EP model passes them all, at the PIPE and on the serial line, over 100 seeds; our EP passes them all too, in both modes; `TL.MALFORMED` since `tlp_rx` checks Length and TD to the DW, the DLL marking a TLP that ends on a half word (`rx_tlp.half`).

**Link counters.** At the end, the tester reads our EP's [link counters](../6.test/README.md#link-counters) and compares them with the faults it injected and the Naks, replays and Recoveries the checker saw (`===> Link counters of the endpoint`). A difference fails the run.

**Error injection.** Built with `PLUS_ERR_INJ = 1` ([6.test](../6.test/README.md#error-injection)), the tester then has our EP corrupt one TLP in 3 it sends (`err-inj`): each must be Naked by the RC, replayed, and counted alike by the EP's count and its Naks received. In a copy: `bash top-copy.sh errinj PLUS_ERR_INJ=1`, then in it `make EP=rtl A7RC_CASE=err-inj run` (an LCRC bit; 1 min) or with `IFACE=serial` (also an invalid 8b/10b code; 4.5 min). The regression runs both (`inj-*`). All our test and debug features, board and simulation: [6.test](../6.test/README.md#test-and-debug-features).

**Endpoint probe.** Each run ends with `===> Probe:` lines: the EP's Data Link timing as the host sees it (Ack latency, Nak and Ack after the host's faults, replay timer, UpdateFC period), against the limits ([openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#drive-and-check)). Our EP, `A7RC=1` (2026-11-23): Ack latency 720-752 ns (limit 1688 ns with the link), UpdateFC at most 31.0 µs apart (limit 45 µs). Its tester run, with the faults and 8 Recoveries (2026-11-29): Ack latency 720-828 ns, UpdateFC at most 31.2 µs apart.

The model also found that our DLL's InitFC advertised P 32/1008 and NP 32/1, while the TL has 8/32 and 8/8, so its first UpdateFC-NP (9 after 32) looked to the host like a jump of 233 header credits. Fixed in the DLL (`dll_tx.sv` builds the InitFC DLLPs from `INIT_*`): both the DLL and the TL take them from `dll_pkg`.

### Make options

`EP`, `IFACE` and `CPU` choose the models ([block diagram](#introduction)); the rest set the simulator, the host's mode and the output. `make help` lists the main ones.

| Switch | Values | Selects | Today |
|---|---|---|---|
| `SIM` | `verilator` (default), `icarus`, `janushdl` | the simulator; the C/C++ models talk DPI-C to Verilator and JanusHDL (`VProc.so`, `--sv-lib`), VPI to Icarus (no DPI-C) | all three, with `EP=model`; `EP=rtl` on all three (JanusHDL since 0.34.0, [#59](https://github.com/chili-chips/openCologne-PCIE/issues/59)) |
| `EP` | `model` (default), `rtl` | the EP: a second pcieVHost in EP mode (`EPPIPEx1__pcieVHost_DUT`, node 1), or our MAC + DLL + TL RTL with firmware | `model` passes; `rtl` passes, tester and `A7RC=1` ([above](#the-host-openpcies-artix-7-rc-model)); `rtl` on Verilator, Icarus 14 and JanusHDL 0.34.0 ([below](#verilator-icarus-and-janushdl-side-by-side)); JanusHDL ran it first in 0.34.0 ([#59](https://github.com/chili-chips/openCologne-PCIE/issues/59)) |
| `IFACE` | `pipe` (default), `serial`, `phy` | where the host meets the EP: the PIPE (`RCPIPEx1__pcieVHost`, node 2; with `EP=rtl` in the `phy_top` socket), or the serial line (`PcieVhostSerial`), which adds the PHY: the real one with `EP=rtl`, the EP model's own with `EP=model`; `phy`: the serial line, the EP model behind the real PHY (`EP=model`; Verilator and Icarus both pass, the same `===>` lines up to 0.7 ms, then a few us apart) | all four `EP` x `IFACE` work; `EP=rtl` gives the same results on both, [above](#running-the-co-simulation); `phy` passes, tester and `A7RC=1`, 20 seeds |
| `CPU` | `rtl`, `vproc`, `iss` | the SOC CPU, with `EP=rtl`: eduBOS5 RTL, a native C/C++ program at node 0, or the rv32 ISS ([below](#the-cpu-node-three-ways-to-run-the-socs-software)) | all three, with `EP=rtl` |
| `A7RC` | `0` (default), `1` | the host's mode: the tester (the lab RC's sequence, then a config space sweep and back-to-back requests), or literal, only what the lab RC sends ([above](#the-host-openpcies-artix-7-rc-model)) | both pass with `EP=model` |
| `DMA` | `0` (default), `1` | the tester's EP DMA stage: off, or on | for the EP model, which passes it. Our EP's DMA speaks LitePCIe's protocol: `LITEPCIE=1`, with `PLUS_DMA` ([8.dma](../2.rtl/8.dma/README.md)) |
| `LITEPCIE` | `0` (default), `1` | the tester's LitePCIe stage (openPCIE_BFM `LitePcie()`): a model of what LitePCIe's driver and `dma_test` do, on our DMA's registers at BAR0 `LITEPCIE_CSR` (`0x8000`). Needs `EP=rtl` and `PLUS_DMA = 1` in `top_pkg`. Its buffers: `A7RC_LP_BYTES` each (default 512), from `A7RC_LP_BASE` on (default `0x01000000`; at or above 4 GB needs `PLUS_DMA_ADDR64 = 1`), both in the environment | passes with `EP=rtl`, `PLUS_DMA = 1` ([8.dma](../2.rtl/8.dma/README.md#simulation)) |
| `SEED` | `1` (default), any | the seed of the tester's random stimulus, read at run time (no rebuild) | |
| `SIM_FAULT` | `none` (default), `crs`, `nocpl`, `late` | with `EP=model`, the EP model misbehaves, to drive the host's error paths (as openPCIE's `SIM_FAULT` for its RC firmware): CRS to the first 3 Configuration Requests; no Completion for the request after the BAR0 write; electrically idle for 200 µs after reset ([`usercode/VUserMain1.cpp`](usercode/VUserMain1.cpp)) | `crs`, `late`: PASS; `nocpl`: FAIL on that request alone (`TL.CPL-ALL`), as designed (2026-11-23) |
| `TL` | `0` (default), `1` | with `EP=model IFACE=pipe`, Verilator: our TL (`tl_top`) beside the EP model, without MAC or DLL, fed the EP model's Data Link taps, what its DLL hands its TL ([`models/tl_shadow.sv`](models/tl_shadow.sv), [`tl.f`](tl.f)). Each Configuration and I/O completion must match the EP model's, header for header (not the data: the config spaces differ), and carry the captured Completer ID. Ends with `TL SHADOW: PASS` or `FAIL`; `SIM_ARGS=+tl_shadow_debug` traces each TLP | PASS (2026-12-15): 434 completions compared, 0 differ |
| `PPM` | `0` (default), any | with our PHY on the line (`IFACE=phy`, `EP=rtl IFACE=serial`): the EP's REFCLK so many ppm off the host's clocks (+ faster), as with separate reference clocks (SRNS); a `tb` parameter. Use it with `CDR=ACCURATE` | out of scope: this core runs from the host's REFCLK. As expected, +300 and +1000 FAIL: the RX buffer underflows and the link goes deaf both ways; -90 and -300 pass a run only because the overflow comes later ([#26](https://github.com/chili-chips/openCologne-PCIE/issues/26); 2026-11-23) |
| `POL` | `0` (default), `1` | `EP=rtl IFACE=serial`: P and N swapped on the host -> EP pair, so our MAC must invert its lane in Polling (`RxPolarity`); a `tb` parameter. With `SIM_ARGS=+serdes_rx_pol_lat=N` the SerDes BFM applies `RxPolarity` `N` words late, as a slow PHY | PASS with the inversion at 0, 16, 64 and 256 words late; never applied: no link, as it must (2026-11-24) |
| `SCRAMBLE` | `1` (default), `0` | `EP=rtl` at the PIPE: the RC sets Disable Scrambling in its TS and does not scramble, so our EP must stop too and hold it (4.2.6.3.5, SVA #10) | passes since [#10](https://github.com/chili-chips/openCologne-PCIE/issues/10) is fixed |
| `RETIME` | `1` (default), `0` | the host's serial receiver: for a partner on its own clock (openPCIE_BFM `RX_RETIME`), or `0`, sampling on its own clock (slips at any offset) | |
| `CDR` | `FAST` (default), `ACCURATE` | the SerDes BFM's receiver on our PHY's paths; `ACCURATE` tracks a frequency offset | both pass at 0 ppm |
| `BURST_ROUNDS` | `1` (default), any | R rounds of the burst, each but the last read back | |
| `ACK` | profile (default), any | the host's Ack delay in symbol times (92 at x1); a slow host past the Ack latency limit, as the CM5 (1000); past the EP's replay timer (1400, at MPS 256 2480), it must replay | |
| `RC_HOST` | `none` (default), `rpi_cm5` | the host behind the RC ([openPCIE_BFM host profiles](vip/openPCIE_BFM/3.sw/a7rc/README.md#host-profiles-the-cpu-behind-the-rc)): `rpi_cm5`, a Raspberry Pi CM5 as on our board, its CPU timing, MPS 256 and Acks 1000 symbol times late; `MPS` and `ACK` given win; read at run time | `EP=rtl` passes |
| `MPS` | by seed: 256 odd, 128 even | the Max_Payload_Size the host sets, 128 or 256 bytes, at most what the EP supports | |
| `STREAM` | 60 | the host's long transfers (openPCIE_BFM `Stream()`): µs of link time each way on BAR2, data checked; below 150 MB/s the run fails. Then 16 reads with the host's Acks held: our DLL replays its whole ring back to back. `0`: none | |
| `START_US` | by seed (default), any | the host idle so many µs after reset before it trains, so the EP waits in Detect; by seed 0 to 100 µs, none for seed 1 | |
| `BURST` | `64` (default), any | the tester's posted burst: N 1-DW writes back to back, then read back; `0` skips it; read at run time. Its throughput is a `===> Probe:` line | |
| `MIX` | `64` (default), any | the tester's random mix: N writes and reads, read at run time (no rebuild); sustained load, as the hardware BAR0 test | `MIX=1000` passes with the EP model |
| `SOAK` | `0` (default, off), any | the tester's read soak: N 1-DW reads at the highest rate, every one checked, read at run time (no rebuild); with 5000 it runs past the 4096 sequence-number wrap, about 4 min | |
| `CFG_RACE` | `0` (default, off), any | the tester's silent-endpoint trigger (openPCIE_BFM `CfgRace()`): N reads of BAR0 and BAR2 of 1-16 DW (`CFG_RACE_DW`), all 32 tags busy, config reads of 00h-FFh among them, at random gaps (`CFG_RACE_GAP`, default 8), then densely. Every read checked; the EP must still answer at the end. `A7RC_CASE=cfg-race` runs it alone (4000 reads); read at run time. pci_eerie went silent so on the board (TX arbiter race, 2026-12-15) | our EP passes (2026-12-15): 20,000 reads and 1,983 config reads at the PIPE, 4,000 and 398 on the serial line, 4,000 on BAR0 and BAR2 (3 hw_pio). `ep_sva` prints how often the race window came: 91 times at the PIPE; with 1-DW reads alone (`CFG_RACE_DW=1`) never |
| `TX_RACE` | `0` (default), `1` | `EP=rtl`, Verilator: pci_eerie's TX arbiter race planted in `tlp_tx` (`SIM_RACE`, simulation only, a build of its own): the user's first word popped in the clock cpl_gen's TLP takes the slot | caught by `CFG_RACE`: silent after 346 reads, 32 reads without a Completion |
| `IDLE_TO` | `0` (default), `1` | the RC sends no Idle data in Recovery.Idle; our EP must time out to Recovery.RcvrLock (`PL.IDLE-TO`, [#34](https://github.com/chili-chips/openCologne-PCIE/issues/34)), read at run time | passes, `EP=rtl` and `EP=model` |
| `LOCK_TO` | `0` (default), `1` | a disturbed link: in a Recovery the RC never sends 8 good TS1 in a row, for 24 ms; our EP must go from Recovery.RcvrLock to Configuration with the link up, not to Detect ([#46](https://github.com/chili-chips/openCologne-PCIE/issues/46)). Needs `USRSIMFLAGS=-GRUN_SIM_US=40000`; read at run time | passes, `EP=rtl` |
| `PERST` | `0` (default), `1` | the host asserts PERST# in the run (a Fundamental Reset, 6.6.1; openPCIE_BFM `Perst()`): our EP silent through it, then trained from Detect at 2.5 GT/s and enumerated again, its configuration at the defaults (`PL.PERST`); read at run time | passes, `EP=rtl` and `EP=model` |
| `NOISE` | `0` (default), µs | line noise for so many µs (openPCIE_BFM `Noise()`), towards our EP, then towards the host, reads outstanding: the link back in L0 through Recovery, LinkUp held, every read completed (`PL.NOISE`; [#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)); `20` is past four replay timers; read at run time | `NOISE=20` passes, `EP=rtl` (PIPE and serial) and `EP=model` |
| `SEEDS` | `10` (default) | `make regress`: seeds 1 to `SEEDS` | 100 seeds pass with `EP=model`; at about 1 s a seed, 1000 seeds per regression are practical (about 3 minutes with `REGRESS_JOBS=8`) |
| `REGRESS_JOBS` | `1` (default), any | seeds run side by side, each in `<REGRESS_DIR>/<seed>/` (default `obj/regress`; not `5.sim` or above it: it is emptied first; openPCIE_BFM's `4.build/regress.sh`) | a seed takes about 1 s with the EP model (coroutine VProc, below) |
| `REGRESS_QUIET` | `1` (default), `0` | the packet display off in `regress` (`0`: as `hex/ContDisps.hex`) | |
| `REGRESS_S`, `REGRESS_TRIES` | `900`, `3` (default) | the wall-clock limit of a seed in seconds, and how often a seed runs again after hitting it or a crash (not after the test bench's own time limit) | |
| `REGRESS_DUMP` | `none` (default), `fail` | after `make regress`: every failing seed run again with its waveform, in `<REGRESS_DIR>-wavecrux/<seed>/` (`make wavecrux`: `WCX_DIR`, default `obj/wavecrux`) | |
| `MUTANT_JOBS` | `3` (default), any | `make mutants`: the checker against broken EP models (`EP=model`, at the PIPE), side by side, each in `obj/mutants/<name>/`; each must fail the rule it breaks ([openPCIE_BFM `4.build/mutants.py`](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md)) | 62 mutants: the 39 that apply here fail their rule; 23 n/a (Gen2, full profile, Hot Reset, Loopback, Compliance) (2026-12-09) |
| `SIM_ARGS` | e.g. `+verilator+error+limit+100` | run-time arguments for the simulation: with that one, our EP's assertions report and the run goes on | |
| `WCX_OPEN` | `1` (default), `0` | `make wavecrux SEED=N`: that seed with its waveform, opened in WaveCrux at the checker's first violation (openPCIE_BFM's `4.build/wavecrux.py`; WaveCrux started with `--wcp-port 54321`); `0`: the waveform only | cursor and view set over WCP |
| `OPTFLAG` | `-O2 -g` (default) | the C/C++ of the models and our user code; the VIP libraries are built `-O2 -g` too | `-O0` and `-O2` give the same result |
| `DUMP` | `0` (default), `1` | write the FST: `tb.fst`, `tb_serial.fst`, `tb_phy.fst`, `tb_rtl.fst` or `tb_rtl_serial.fst`, by `EP` and `IFACE` | |
| `USRSIMFLAGS` | none (default) | extra simulator flags, such as defines | |
| `OBJ_TAG`, `RUN_DIR`, `VLT_J` | none, `5.sim`, `0` (default) | a build of its own, in `obj/<build>_<tag>/`; the working directory of `make run`, with copies of the files the simulation reads there (its FST goes there too); Verilator's jobs (`0`: every core). With them runs go side by side (`run-regression.sh`) | |

### Sanity and regression

Two lists, each a script in `5.sim`: [`run-sanity.sh`](run-sanity.sh) and [`run-regression.sh`](run-regression.sh). They print one line per run, keep the logs in `obj/sanity/` and `obj/regression/`, and exit non-zero on a failure. Make variables pass through (`bash run-sanity.sh SIM=icarus`). The EP DMA stage runs only in the regression's seeds (`DMA=1`, on the EP model). Our EP's own DMA is off by default (`PLUS_DMA`); its test is `make EP=rtl LITEPCIE=1` ([8.dma](../2.rtl/8.dma/README.md)).

**Sanity**, after every change: `bash run-sanity.sh`, ten runs, about 5 minutes. Each must end `RC MODEL RESULT: PASS`, and Verilator and Icarus must print the same `===>` lines, for the EP model and for our EP. Our EP's runs stop at any SVA; the dropped SKP ([#6](https://github.com/chili-chips/openCologne-PCIE/issues/6)) is fixed. Our EP runs as `top_pkg` has it, the default build: no CPU, no BAR2, no DMA ([2.rtl](../2.rtl/README.md#without-the-cpu-plus_edubos5--0)); `rtl-cpu` and `rtl-vproc` with the CPU and BAR2, in a copy of the checkout made by [`top-copy.sh`](top-copy.sh); `rtl-3bar`, the tester on three `hw_pio` (BAR0 4 KB RAM + soc_if, BAR1 all soc_if, BAR2 64 KB RAM) with a memory model on soc_if ([`models/soc_user_model.sv`](models/soc_user_model.sv)), in another copy. `CPU=vproc|iss` and `LITEPCIE=1` stop with an error in a build without the CPU or the DMA.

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

How it runs:

- **Side by side**, `JOBS` at a time (an argument or in the environment; default: half the cores, at most one per 1.5 GB free). Each run has its own directory and build; runs that share a build wait for each other. `JOBS=1`: about 12 minutes. One regression at a time per checkout.
- **Block benches** build in `~/.cache/opencologne-pcie/bench-<checkout hash>/`.
- **Known failures:** a run that fails on open issues is reported as known (`KNOWN` in the script). The script fails only on an unexpected result.
- **Optional:** `PHY_REGRESS=1` adds 20 seeds with the EP model behind our PHY, for a PHY change (3 of 20 fail since 2026-11-30, not yet looked into).

Two runs need more than the simulators:

- **cocotb** (`cocotb`): cocotbext-pcie's Root Complex on our TL, from the openPCIE_BFM submodule. Needs Python with cocotb 2.x and cocotbext-pcie. Without them, the run fails.
- **XSIM** (`hm-ocp`): our EP behind the real Artix-7 `PCIE_2_1` hard macro, in openPCIE's bench. Needs an [openPCIE](https://github.com/chili-chips/openPCIE) checkout beside this one (or `OPENPCIE_DIR`) and Vivado. Without the checkout, the regression prints "not run" and goes on.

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
make EP=rtl A7RC_CASE=cfg-race CFG_RACE=20000 run     # config reads among BAR reads: our EP must not go silent (rtl-cfg-race, 3bar-cfg-race)
make EP=rtl TX_RACE=1 A7RC_CASE=cfg-race run          # ... with pci_eerie's TX arbiter race planted: must fail, silent (rtl-txrace-bug, known)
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
(cd ../2.rtl/5.tlp/sim && bash run-tl.sh && bash run-tlp-rx.sh && bash run-tlp-tx.sh && bash run-pio.sh && bash run-cnt.sh)
(cd ../2.rtl/7.soc/sim && bash run-soc.sh tx && bash run-soc.sh rx && bash run-soc.sh cpl)  # TX batch; RX ring in a loopback; EP split CplDs
make -C vip/openPCIE_BFM/5.sim-regression cocotb OC_RTL=$PWD/..   # cocotbext-pcie's RC on our TL
(cd $OPENPCIE_DIR && source 4.build/set-env.sh && make -C 5.sim run EP=ocp OCP_DIR=<this checkout>)  # XSIM, the hard macro
```

| Run | Time | Last result (date per row) |
|---|---|---|
| `make regress SEEDS=100 REGRESS_JOBS=8 DMA=1` | 20 s | 0 of 100 failed; every rule checked in some seed (the EP model answers CRS in one seed in four), but `PL.SPEED` and `PL.EIOS`: not applicable, our EP and the EP model are Gen1 |
| `make regress SEEDS=20 REGRESS_JOBS=8 IFACE=phy` | 76 s | 0 of 20 failed on 2026-11-14; 3 of 20 fail since 2026-11-30, not yet looked into. Then, the PIPE logic and the SerDes BFM passed every checker rule against a known-good EP; a tester run takes 14 s (826 µs simulated), `A7RC=1` 7 s |
| Verilator against Icarus | 3 min (Icarus serial) | the same `===>` lines, on the serial line |
| `make EP=rtl run` | 9 s | PASS (2026-11-29): the tester's faults, Recovery stage and Device Status after them ([#13](https://github.com/chili-chips/openCologne-PCIE/issues/13) fixed); `IFACE=serial` too (84 s) |
| `make EP=rtl IFACE=serial A7RC=1 run` | 76 s | PASS (2026-11-24): 0 violations; SKP Ordered Sets 1168-1216 symbol times apart ([#6](https://github.com/chili-chips/openCologne-PCIE/issues/6) fixed) |
| `run-pipe.sh` | 5 s | PASS |
| `run-dll-phy.sh` | 6 s | PASS: a corrupted sequence number, TLP byte or LCRC is Naked and replayed, a DLLP with a bad CRC dropped |
| `run-dll-phy.sh --inject=stp`, `--inject=end` | 6 s each | PASS (2026-11-29), 0 errors: a TLP with its STP or END hit ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3) fixed) |
| `run-tl.sh` | 26 s | PASS (2026-11-29): 23 steps (the 23rd, MSI, since 2026-12-01), among them the DLL's errors, ERR_COR and ERR_FATAL, a poisoned MWr ([#13](https://github.com/chili-chips/openCologne-PCIE/issues/13)) |
| `run-tlp-rx.sh` | 1 s | PASS (2026-12-05): 20,000 random TLPs through the TL's receive side, good and bad, against a model of the spec |
| `run-tlp-tx.sh` | 1 s | PASS (2026-12-05): 20,000 random TLPs through the TL's transmit side, with random credits, against a model of the spec |
| `run-pio.sh` | 10 s | PASS (2026-12-08): `hw_pio` three ways (RAM; RAM + soc_if; soc_if), each about 2,800 random MemWr/MemRd and 5,000 CplDs against a reference memory, a soc_if memory model with random latency, SOC TLPs alongside |
| `run-cnt.sh` | 3 s | PASS (2026-12-03): the link counters against a model |
| `make EP=rtl A7RC_CASE=cfg-race CFG_RACE=20000 run` | 76 s | PASS (2026-12-15): 20,000 reads of 1-16 DW and 1,983 config reads, 7.9 ms of link time, none lost; the race window 91 times. `IFACE=serial`, 4,000 reads: PASS, 220 s |
| `make EP=rtl TX_RACE=1 A7RC_CASE=cfg-race run` | 60 s | caught (2026-12-15): the planted race silences our EP after 346 reads; without it the same run passes |
| `make MIX=1000 run` | 2 s | PASS (2026-11-23): 1000 mix requests, 0 violations |
| `make TL=1 run` | 45 s | PASS (2026-11-24): our TL's 156 Configuration completions match the EP model's; 115 UR for memory reads outside its BAR0 (4 KB then, 64 KB now) |
| `make SIM_FAULT=crs`, `late`, `nocpl` run | 5 s each | `crs`, `late` PASS; `nocpl` FAIL on its request alone (`TL.CPL-ALL`), as designed (2026-11-23) |
| `make mutants` | 100 s | 0 of 39 missed, 23 n/a here (2026-12-09, `MUTANT_JOBS=6`) |

`make DMA=1 run` adds the DMA stage: the EP model passes it.

**Throughput**, after a change on the data path: `bash run-perf.sh [PLUS_EDUBOS5=0|1] [PLUS_BAR2_BURSTPIO=0|1] [PLUS_DMA=0|1] [PLUS_DMA_ADDR64=0|1]`, about a minute. Our EP in a copy in `~/.cache` with those options (each 1 if not given: the full build; `PLUS_DMA_ADDR64` 0, and with 1 the DMA's buffers above 4 GB, `obj/perf-<options>-a64/`), one run at Max_Payload_Size 128 and one at 256. It prints the MB/s behind the [chart](../2.rtl/8.dma/README.md#performance-the-numbers-behind-the-chart) and the [table of each way in](../README.md#speed-of-each-way-in): a CPU's 4-, 8- and 64-byte writes and reads on BAR0 and BAR2, the long transfers per BAR (`Stream()`), and with the DMA LitePCIe's `dma_test` with 8 KB buffers, every word checked; then a check with 512-byte buffers (`lp512.log`). Each run then goes through the rest of the tester, so its limit is 40 ms of link time (`RUN_SIM_US`). Logs in `obj/perf-<options>/`, e.g. `obj/perf-111/`. The regression runs it too (`perf`).

**Assertions inside our EP** ([`models/ep_sva.sv`](models/ep_sva.sv), `EP=rtl`, Verilator `--assert`), bound into `pcie_core`, simulation only. Each stops the run at the clock an open issue happens, so it is reached whatever the timing; the host's checker sees the effect only later, if at all:

| Assertion | Fails when | Issue |
|---|---|---|
| `a_skp` | in L0, no SKP Ordered Set on the PIPE for 1538 + 128 + 28 Symbol Times (4.2.7.1) | [#6](https://github.com/chili-chips/openCologne-PCIE/issues/6), fixed: a guard now |
| `a_skp_out` | an SKP Ordered Set the MAC takes for sent is not on the PIPE | [#6](https://github.com/chili-chips/openCologne-PCIE/issues/6), fixed: a guard now |
| `a_replay`, `a_replay_256` | TLPs sent are not Acked, and for the REPLAY_TIMER limit, 2 × 711 Symbol Times at Max_Payload_Size 128 and 2 × 1248 at 256 (3.5.2.1) in L0, no Ack releases one and no replay starts | [#3](https://github.com/chili-chips/openCologne-PCIE/issues/3) |
| `a_release` | a TLP goes out again 4 PCLK or more after its Ack came in | [#3](https://github.com/chili-chips/openCologne-PCIE/issues/3), [#42](https://github.com/chili-chips/openCologne-PCIE/issues/42) |
| `a_fc_init` | the DLL enters DL_Active, but the TL does not hold the InitFC credit limits of P, NP and Cpl (3.2.1) | none: fixed, the TL runs on `mac_rst_n` |
| `a_rx_full` | a received word finds the TL's queue full, which the credits should never let happen | |
| `a_idle` | Configuration.Idle or Recovery.Idle goes on to L0 without eight D0.0 data symbols in a row received since it began (4.2.6.3.6, 4.2.6.4.4) | [#33](https://github.com/chili-chips/openCologne-PCIE/issues/33), fixed: the MAC took a TS2's body as Idle data |
| `a_dis_scr` | Disable Scrambling, once set by the partner's TS2, drops outside Detect and a new Configuration (4.2.6.3.5); run with `SCRAMBLE=0` | [#10](https://github.com/chili-chips/openCologne-PCIE/issues/10), fixed: the MAC took the bit from each PCLK of Configuration.Complete |
| `a_tx_os` | in Polling, Configuration or Recovery (not their Idle states), from the EP's first TS there, a PIPE word that is no TS half and no K word of two 4-symbol ordered sets: a TS cut short, data or an empty word next to an SKP (4.2.7.1) | [#7](https://github.com/chili-chips/openCologne-PCIE/issues/7), fixed: TS flag a PCLK early, empty words around an SKP and between states, half-empty SKP word |

### WaveCrux decoders

Three complementary sets, one per layer:

| Decoders | Show | Where |
|---|---|---|
| Ferrite's PIPE, Data Link Layer and serial-line decoders (free) | ordered sets, DLLPs, Ack/Nak, flow control, LCRC, TLP framing | [wavecrux-decoders `decoders/pcie`](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie) |
| Our TLP decoder (free) | every TLP named, each completion paired with its request | [wavecrux-decoders `decoders/pcie-tlp`](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie-tlp) |
| WaveCrux Pro PCIe TLP analysis | latency, timeouts, Base Spec rule checks, bus statistics | [WaveCrux docs](https://github.com/Ferrite-Engineering/wavecrux/blob/main/docs-site/docs/protocol-decoders.md#pcie-tlp-analysis) |

- Ferrite's DLL decoder names each TLP from the PIPE bits (`TLP seq=5 MWr32 len=1`).
- Our TLP decoder reads the host's TLP stream from `tb.g_rc.u_rc` (`tx_` RC -> EP, `rx_` EP -> RC), from transaction taps we added to pcieVHost ([below](#transaction-taps-a-test-platform-at-every-layer)).
- With `EP=rtl`, all three sets decode our EP's own layers, from the PIPE to the firmware ([Viewing the EP in WaveCrux](#viewing-the-ep-in-wavecrux)).

### Transaction taps: a test platform at every layer

Each pcieVHost reports every TLP and DLLP it sends and receives on ports of its own, offered at the PIPE, Data Link and Transaction layers ([how it works](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#transaction-taps)). Both sides use it: the host `RCPIPEx1__pcieVHost` and the EP model `EPPIPEx1__pcieVHost_DUT`, each with its decoder page, `tb.g_rc.u_rc` and `tb.g_ep_model.dut.bfm_pcie`, with the same names by link direction (dn = RC -> EP, up = EP -> RC). With `EP=rtl`, the host's `dll_rx_*` can drive a TL under test, and its taps are the reference for the DUT's own TL and DLL.

### Viewing the EP in WaveCrux

With `EP=rtl`, `DUMP=1` gives our EP a decoder page at every layer boundary:

- [`models/ep_wavecrux_view.sv`](models/ep_wavecrux_view.sv), bound into `pcie_core` as `wavecrux` (`tb.g_ep_rtl.dut.u_core.wavecrux`; with `IFACE=serial` `tb.g_ep_rtl_serial.dut.u_pcie_top.u_core.wavecrux`);
- the CPU's retired instructions, `soc_top.cpu_view` (`DUMP=1` builds eduBOS5 with `RISCV_FORMAL`).

[`wavecrux.f`](wavecrux.f) lists the view files. Verilator does not limit the trace to the `$dumpvars` scopes, so the FST also holds all of `pcie_top`, six levels deep: the RTL behind every decoded packet is in the same file.

| Boundary | Names | Decoder | Sessions |
|---|---|---|---|
| PIPE, PHY ↔ MAC | `pipe_dn_*`, `pipe_up_*` | wcx-pcie: PCIe PIPE and PCIe Data Link Layer, 64-bit, `scrambling` auto | layers, free |
| MAC ↔ DLL | `mac_dn_*`, `mac_up_*` | wcx-pcie: PCIe Data Link Layer, `scrambling` off | layers, free |
| DLL ↔ TL, `dll_if` | `dll_*` | WaveCrux Pro: PCIe TLP, generic, Data Width 64 | layers, serial |
| TL ↔ `trn_bridge`, `trn_rx_if`, `trn_tx_if` | `trn_*` | the same | layers, serial |
| `trn_bridge` ↔ SOC, AXI-Stream | `m_axis_rx_*`, `s_axis_tx_*` | WaveCrux Pro: PCIe TLP, Xilinx 7 Series AXIS preset | layers, serial |
| | `tlp_view.tx_*`, `tlp_view.rx_*` | our [TLP decoder](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie-tlp) (free), one DW per clock | free |
| SOC CPU | `tb.g_ep_rtl.dut.u_soc.cpu_view.rvfi_*` | WaveCrux: RISC-V instruction trace | all |
| serial line, `IFACE=serial` | `tb.ser_dn_line`, `tb.ser_up_line` | wcx-pcie: PCIe serial line, symbols and Data Link Layer | serial |
| host taps, `IFACE=pipe` | `tb.g_rc.u_rc` `tx_*`, `rx_*` | our TLP decoder | layers, free |

As on the host's page, dn is RC -> EP and up is EP -> RC. The Pro TLP decoder takes both directions in one instance, `tlp_*` RC -> EP and `peer_*` EP -> RC, and pairs every completion with its request. Its Data Width has to be 64: at its default, 32, it reads only the lower DW of each beat, and the completions come out wrong.

The sessions open the FST from this directory: [`tb_rtl.EP-layers.wavecrux`](tb_rtl.EP-layers.wavecrux) (all boundaries, Pro), [`tb_rtl.EP-free.wavecrux`](tb_rtl.EP-free.wavecrux) (the free decoders only) and, for `IFACE=serial`, [`tb_rtl_serial.EP-serial.wavecrux`](tb_rtl_serial.EP-serial.wavecrux) and [`tb_rtl_serial.SERDES.wavecrux`](tb_rtl_serial.SERDES.wavecrux) (the SerDes BFM's serializer: core clock, parallel words, K flags and serial pin per direction, with a PIPE decoder on the words; the picture in [openSERDES_BFM](https://github.com/chili-chips/openSERDES_BFM#waveforms)). They need WaveCrux 1.1.0 or later, and:

- the [wcx-pcie](https://github.com/Ferrite-Engineering/wavecrux-decoders/releases/tag/pcie-v0.3.0) 0.3.0 and [pcie-tlp](https://github.com/Ferrite-Engineering/wavecrux-decoders/releases/tag/pcie-tlp-v0.1.1) 0.1.1 plugins (0.2.0 and 0.1.0 work too), added under **Settings -> Extensions -> Decoder Plugins**;
- the plugin notice accepted: until then the decoder rows stay empty, without a message;
- a Pro licence, for the Pro rows;
- after an RTL change, [`tools/wavecrux-rebind.py`](tools/wavecrux-rebind.py): a session binds its decoders by signal number (the FST handle), and the RTL can renumber them.

**Pictures from 2026-11**, WaveCrux Pro 1.1.0 with wcx-pcie 0.2.0, the build with the CPU. They predate the Artix-7 RC host: the host is upstream's, with its abbreviated LTSSM, and #5 shows as a hang.

- **Layer column.** The column on the far left, with the layer of every row, is ours, added to the screenshots: WaveCrux names a decoder row only by its decoder (`PCIe TLP #1`, in its own name column next to ours).
- **Which run.** From before #4 and #5 were fixed. Link training, flow-control init and the MAC findings: the repo as it was then. The rest: a run with three DLL issues of that time worked around locally, as without them no TLP got through: InitFC repeated every 0.1 µs ([#5](https://github.com/chili-chips/openCologne-PCIE/issues/5)), the TL given the DLL's fixed InitFC credits and a gap after every host write ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)).
- **Zoom.** A stretch too long for the decoders' labels is followed by a zoomed picture. WaveCrux rounds its time-ruler labels, so several ticks can carry the same label; the text gives exact times.

**The whole run.** Host on top, then the request path down to the CPU, then the answer path back up:

<img alt="WaveCrux, the whole EP=rtl run: link training, enumeration, PIO" src="../0.doc/5.sim/wavecrux-ep-overview.png" width=900 />

- 0 to 72 µs, link training. Most of it is Polling.Active: the EP sends the 1024 TS1 the specification asks for (65.5 µs), while the host, with its abbreviated LTSSM, already waits in Polling.Configuration sending TS2 (`TS2 ×1047`). L0 at 72.2 µs (a), DL_Active at 73.4 µs.
- 74 to 103 µs, enumeration (b): 22 configuration requests. `dll_if` is busy, TRN and the AXI-Stream stay quiet: the TL answers them itself.
- 103 µs, the first MWr32 and MRd32 to BAR0 (c) go on to the SOC. The SOC takes the MRd32 only at 345 µs (d): until then eduBOS5 clears its PIO memory (`pio_mem` in [`main.c`](../3.sw/EP/main.c), 256 words, 11 instructions each: the firmware was built without `-O` then). The CPU leaves reset with the link; from then on its row is full.
- 345 to 499 µs, PIO, one request at a time, 24 µs each, almost all of it in the firmware; `fw_pass` at 370.7 µs (e).

Zoomed in on the CPU row, the loop that clears `pio_mem`. Top: a later turn (80 to 82 µs), the PC running through `0x58c` to `0x5b4` again and again. Bottom: the RISC-V decoder's table with its first turn, from 74.29 µs: 11 instructions per word, the loop counter read from the stack and written back every turn (`lw a4, -20(s0)`, `sw a5, -20(s0)`), as a build without `-O` makes it. One word takes 1 µs, the 256 about 250 µs. WaveCrux 1.1.0 draws this table's headings out of line with its columns; we moved them over their columns in the picture:

<img alt="WaveCrux, the CPU clearing pio_mem: PC, instruction and store address, and the RISC-V decoder's disassembly of one turn of the loop" src="../0.doc/5.sim/wavecrux-ep-cpu-loop.png" width=900 />

**Link training and flow-control init** (the repo before #5 was fixed). The PIPE decoder names every training sequence with its fields: the host's `TS2 link=PAD lane=PAD n_fts=4`, the EP's `TS1 link=PAD lane=PAD n_fts=0`, then `TS1 link=0 lane=PAD` (Config.Linkwidth), `TS1 link=0 lane=0` (Config.Lanenum), `TS2 link=0 lane=0` (Config.Complete) and L0, where the DLLPs start:

<img alt="WaveCrux, LTSSM from Polling to L0 and the first DLLPs" src="../0.doc/5.sim/wavecrux-ep-link.png" width=900 />

Zoomed in on 68.85 to 70.45 µs, through Configuration: the host's `TS1 link=0 lane=PAD` and `TS1 link=0 lane=0`, the EP's `TS1 link=PAD lane=PAD n_fts=0`, then `link=0 lane=PAD` and `link=0 lane=0`, under the LTSSM states of the EP; the red box on the EP's side is the cut TS2 of *Found with the decoders*, below:

<img alt="WaveCrux, the TS1 of Config.Linkwidth and Config.Lanenum, both sides" src="../0.doc/5.sim/wavecrux-ep-link-zoom.png" width=900 />

The flow-control init is [#5](https://github.com/chili-chips/openCologne-PCIE/issues/5) as it was before its fix: the EP sends one InitFC1 set on entering DL_Init FC1, one InitFC2 set in FC2, and goes to DL_Active at 73.55 µs on the host's InitFC2 (0.2 µs later than in the run above, where #5 is worked around). The host repeats its InitFC2 set every 0.18 µs, waiting for one more EP set that never comes; for the rest of the run the EP sends only an UpdateFC every 30 µs, and no TLP crosses `dll_if`:

<img alt="WaveCrux, flow-control init: one InitFC1 set and one InitFC2 set from the EP, the host repeating its InitFC2" src="../0.doc/5.sim/wavecrux-ep-fc-init.png" width=900 />

Zoomed in on the two sets of the EP, with the earlier fixed credits (H=32 for P and NP, Cpl infinite): `InitFC1-P`, `-NP`, `-Cpl` in DL_Init FC1 (top), `InitFC2-*` in FC2 (bottom), on DLL -> MAC and on the PIPE. The host is still sending InitFC1 then. On the PIPE TX row of the top half, the decoder's `Scrambling: on (detected)` notice is drawn over the first DLLP ([wavecrux#52](https://github.com/Ferrite-Engineering/wavecrux/issues/52)):

<img alt="WaveCrux, the InitFC1 and InitFC2 sets of the EP" src="../0.doc/5.sim/wavecrux-ep-fc-init-zoom.png" width=900 />

**Found with the decoders.** Red rows are the decoders' error flags. Two point at our MAC, transmit and receive side; the first also shows a gap in the decoder.

Every SKP the EP sent in Polling cut a TS1 short ([#7](https://github.com/chili-chips/openCologne-PCIE/issues/7), fixed 2026-11-30: ordered sets only now, word by word, and SVA #7 in `models/ep_sva.sv` checks it; the pictures are from before the fix): its first 8 symbols, 16 data symbols (`f527f4ec622438c8`, `e2d32ce6a740be8d`), the SKP ordered set with 4 data symbols behind it (`14c017ff1c1c1cbc`, K `0f`), 8 zero symbols, then the next TS1. The same every 4.77 µs, 14 times before L0:

<img alt="WaveCrux, a TS1 cut short at an SKP in Polling.Active: data symbols outside a packet" src="../0.doc/5.sim/wavecrux-ep-skp.png" width=900 />

Once more with a TS2 ([#7](https://github.com/chili-chips/openCologne-PCIE/issues/7)), on the step from Polling.Configuration to Config.Linkwidth.Start (68.88 µs): its first half (`4545000200f7f7bc`), then data (`fa28fbe36d2b37c7`) and 8 zero symbols instead of its second half, then TS1. Only ordered sets may be sent in Polling and Configuration. pcieVHost does not mind; a link partner that counts consecutive TS1 or TS2 may:

<img alt="WaveCrux, a TS2 cut short on the step to Configuration" src="../0.doc/5.sim/wavecrux-ep-ts2.png" width=900 />

The MAC's receive side passed the SKP ordered sets the host sends on to the DLL, as data ([#8](https://github.com/chili-chips/openCologne-PCIE/issues/8), no error: since December 2026 the DLL takes the words as they come and ignores what is between packets): at 80.3 µs MAC -> DLL carries `f00308c05c1c1c1c` with K `08`, so `1c 1c 1c` as data before the SDP of the next DLLP (the COM is in the word before, which does not reach the DLL), and the decoder flags `Data outside a packet`. It happens every 80 µs, the host's SKP interval, at 160.3 µs with the COM too (`001c1c1cbcfdeda2`, K `04`); the DLL ignores them:

<img alt="WaveCrux, the SKP symbols of a received SKP ordered set reaching the DLL as data" src="../0.doc/5.sim/wavecrux-ep-macrx-skp.png" width=900 />

The gap in the decoder: it shows the cut TS1 above as whole, the 16 data symbols as its tail, with no error, as it does not check the TS1 identifiers in symbols 8 to 15 (same for the TS2). Only the data after the SKP is flagged.

**A configuration read, layer by layer.** The host's first request, CfgRd0 of the Vendor and Device ID. The TL answers it from its configuration space, so it goes no further than `dll_if`:

<img alt="WaveCrux, CfgRd0 from the PIPE to dll_if and its CplD back" src="../0.doc/5.sim/wavecrux-ep-cfgrd.png" width=900 />

Zoomed in, from top to bottom: the CfgRd0 at the PIPE and after the MAC (74.08 to 74.46 µs), the TL at `dll_if` and the `Ack seq=0` going out (74.66 to 75.10 µs), the `UpdateFC-NP VC0 H=33 D=1` (75.15 to 75.26 µs) and the CplD going out (75.14 to 75.52 µs). The Pro decoder's labels at `dll_if` stay cut here; they are whole in the [TL's table](../2.rtl/5.tlp/README.md#viewing-the-tl-in-wavecrux), rows 1 and 2:

<img alt="WaveCrux, the CfgRd0 zoomed in at each step" src="../0.doc/5.sim/wavecrux-ep-cfgrd-zoom.png" width=900 />

| Time | Where | Decoded | Step |
|---|---|---|---|
| 74.096 µs | PIPE RX | `TLP seq=0 CfgRd0 len=1` | STP on the link, scrambled |
| 74.320 µs | MAC -> DLL | `TLP seq=0 CfgRd0 len=1` | MAC receive, 7 PCLK |
| 74.704 µs | `dll_if` | `CfgRd0 Vendor ID/Device ID · 00:00.2 tag 0x00` | DLL receive with the LCRC check, 12 PCLK; `Ack seq=0` goes back at 74.74 µs |
| 75.056 µs | `dll_if` | `CplD [SC] Vendor ID/Device ID = 0x00011234` (1397h:CC00h now) | the TL, 11 PCLK; `UpdateFC-NP H=33` gives the credit back at 75.18 µs |
| 75.280 µs | DLL -> MAC | `TLP seq=0 CplD len=1` | DLL transmit, 7 PCLK |
| 75.408 µs | PIPE TX | `TLP seq=0 CplD len=1` | MAC transmit, 4 PCLK |

1.31 µs, 41 PCLK, from STP in to STP out. The times in this table and the next are the PCLK edge that samples the STP, or the first beat at `dll_if`, TRN and the AXI-Stream; the PCIe TLP decoders' rows start one PCLK, 32 ns, earlier, at the start of that clock (74.672 µs for the CfgRd0 at `dll_if`).

**A memory read, down to the firmware and back.** The last request, MRd32 of BAR0 + 0x010 (a: the host sends it, b: the SOC takes it, c: the SOC sends the CplD, d: the host has it):

<img alt="WaveCrux, MRd32 to BAR0 and its CplD: 26 us, almost all of it firmware" src="../0.doc/5.sim/wavecrux-ep-mrd.png" width=900 />

Its two ends, zoomed in: on top a to b, the MRd32 from the link down to the SOC; below c to d, the CplD from the SOC back to the link:

<img alt="WaveCrux, the two ends of the MRd32: down to the SOC, and the CplD back up" src="../0.doc/5.sim/wavecrux-ep-mrd-ends.png" width=900 />

Zoomed in on the PIPE and the MAC, `TLP seq=29 MRd32 len=1` coming in (472.98 to 473.32 µs) and `TLP seq=25 CplD len=1` going out (498.62 to 498.96 µs):

<img alt="WaveCrux, the MRd32 coming in and its CplD going out, zoomed in" src="../0.doc/5.sim/wavecrux-ep-mrd-zoom.png" width=900 />

The Pro decoders' table, filtered on address 0x2A784010: the first MWr32 and MRd32 to it (tags 0x16, 0x17) and this MRd32 (tag 0x1D), at `dll_if` (`PCIe TLP #1`), TRN (`#2`) and the AXI-Stream (`Xilinx 7 Series AXIS`). Each CplD names the request it answers; requests at the AXI-Stream have `bar_hit` BAR0; latency is request to CplD at that boundary. The `bar_hit`, `latency` and `tag` columns are further right in the same table; we put them next to the label:

<img alt="WaveCrux Pro PCIe TLP decoders, the requests to BAR0 + 0x010 and their completions at dll_if, TRN and the AXI-Stream" src="../0.doc/5.sim/wavecrux-ep-mrd-table.png" width=900 />

| Time | Where | Decoded | Step |
|---|---|---|---|
| 473.008 µs | PIPE RX | `TLP seq=29 MRd32 len=1` | STP on the link |
| 473.232 µs | MAC -> DLL | `TLP seq=29 MRd32 len=1` | MAC receive, 7 PCLK |
| 473.616 µs | `dll_if` | `MRd32 0x2A784010 · 00:00.2 tag 0x1D` | DLL receive, 12 PCLK |
| 473.808 µs | TRN | `MRd32 0x2A784010` | the TL: queue, ordering, BAR0 hit, 6 PCLK |
| 474.384 µs | AXI-Stream | `MRd32 0x2A784010`, `bar_hit` BAR0 | the SOC takes it once the firmware has released the previous request |
| 498.192 µs | AXI-Stream | `CplD [SC] 0x2A784010 = 0x0DF0FECA` | the firmware, 23.8 µs |
| 498.224 µs | TRN | `CplD [SC]` | `trn_bridge`, 1 PCLK |
| 498.448 µs | `dll_if` | `CplD [SC] 0x2A784010` | the TL's TX buffer, which takes a TLP whole before it sends it, 7 PCLK |
| 498.672 µs | DLL -> MAC | `TLP seq=25 CplD len=1` | DLL transmit, 7 PCLK |
| 498.800 µs | PIPE TX | `TLP seq=25 CplD len=1` | MAC transmit, 4 PCLK |

25.8 µs from STP in to STP out, 23.8 µs of it in the firmware: the latency of this MRd32 is 24.8 µs at `dll_if`, 24.4 µs at TRN and 23.8 µs at the AXI-Stream. The payload reads `0x0DF0FECA`, byte 0 first: the host wrote 0xcafef00d little-endian. Every layer shows the same tag, 0x1D, and the Pro decoders pair the CplD with this MRd32 at each of them. The first MRd32 to this address (tag 0x17) waited 264 µs; the [TL section](../2.rtl/5.tlp/README.md#viewing-the-tl-in-wavecrux) shows where.

**On the serial line** (`IFACE=serial`). The first CfgRd0 again, with the PIPE logic and the SerDes BFM below the MAC: the serial-line decoders recover it from the 1-bit line. It is on the line at 80.47 µs and at the PIPE about 0.4 µs later (STP at 80.864 µs: bit lock, 8b/10b, word alignment, elastic buffer); its CplD leaves the PIPE at 82.176 µs and is on the line about 0.13 µs after:

<img alt="WaveCrux, IFACE=serial: CfgRd0 on the serial line, at the PIPE, at dll_if, and its CplD back on the line" src="../0.doc/5.sim/wavecrux-ep-serial.png" width=900 />

Zoomed in on the line: the CfgRd0 coming in, `TLP frame seq=0 (18 symbols)` and `TLP seq=0 CfgRd0 len=1` (80.43 to 80.62 µs), and its CplD going out, `TLP seq=0 CplD len=1` at the PIPE and then on the line, `TLP frame seq=0 (22 symbols)` (82.14 to 82.40 µs):

<img alt="WaveCrux, IFACE=serial: the CfgRd0 and its CplD on the serial line, zoomed in" src="../0.doc/5.sim/wavecrux-ep-serial-zoom.png" width=900 />

### Choosing the user code

Each VProc node runs a C/C++ program with entry point `VUserMain<n>()`, `n` the node number. The make file compiles them into `obj/<sim>/libuser.a`, linked into the simulation. Four command-line variables choose what goes in:

| Variable | Default | What it does |
|---|---|---|
| `USER_C` | `VUserMain1.cpp` (`EP=model`), none (`EP=rtl`) | our programs: one `VUserMain<n>` per node (1 = EP model, 0 = native CPU), plus any helper files they need; the host, openPCIE's `VUserMain2.cpp`, `a7rc_check.cpp` and `ltssm.c`, is always added |
| `USRCODEDIR` | `5.sim/usercode` | the directory all of `USER_C` is read from; it is also on the include path |
| `OPTFLAG` | `-O2 -g` | compiler flags for the user code; `-O0` and `-O2` must give the same result |
| `USRSIMFLAGS` | empty | extra simulator flags, e.g. a define: `+define+X` for Verilator and JanusHDL, `-DX` for Icarus |

```sh
make USER_C="VUserMain1.cpp my_checks.cpp" run   # add a helper file
make USRCODEDIR=$HOME/tests/ep run                # another EP model program, same file names
```

A different test is a different `USER_C` or `USRCODEDIR`, with no make file change. Run `make clean` after changing `OPTFLAG`: built object files are not recompiled.

### Verilator, Icarus and JanusHDL, side by side

The same test bench on the three simulators, `EP=model`, tester (2026-11-23, WSL2, Verilator 5.055, Icarus Verilog 14.0 devel `addeab31d`, JanusHDL 0.22.0; today's versions: [4.build](../4.build/README.md#tool-versions)):

| | Verilator | Icarus | JanusHDL |
|---|---|---|---|
| Host results (`===>` lines) | 135, all rules pass | identical, line for line | identical, line for line |
| Packet display (every TLP, DLLP and ordered set) | 6269 lines | identical | identical |
| `IFACE=serial` | 135, all rules pass; 6263 display lines | identical | identical |
| Wall-clock time, `make run` (PIPE, serial) | 1 s, 3 s | 4 s, 168 s | 22 s, 655 s |
| Simulation built | once, to a native executable | once, to `vvp` code | at every run (analysis and elaboration: 30 ms) |
| C models reached via | DPI-C | VPI | VPI, the Icarus build of the models |
| Waveform, `DUMP=1` | `--trace-fst`, the signals `tb.sv` picks | `vvp -fst`, the same | `--fst`, every signal |
| `EP=rtl` | yes | yes (Icarus 14.0 devel `837b0c0e5`, 2026-12-07): `A7RC=1` passes with the same `===>` lines as Verilator, 68 s (Verilator 38 s); `IFACE=serial` passes, 763 s (Verilator 86 s), its timing lines a few ns apart (our PHY on 4 states, as with the EP model behind it). The RTL avoids what Icarus 14 cannot take: no instance in a generate block with the module's interface instances ([iverilog#1957](https://github.com/steveicarus/iverilog/issues/1957)), if/else for `?:` between enum values ([#18](https://github.com/chili-chips/openCologne-PCIE/issues/18)), no member of a struct parameter, no member of an interface port read after the port went on to an instance; the Makefile hands it copies for `unique if` ([iverilog#1820](https://github.com/steveicarus/iverilog/issues/1820)) and casts in eduBOS5's `?:` (`ICA_CPU_SED`); the CSR structs are packed (`4.build/MakefileCSR`) | yes, 0.34.0: the tester passes (0.33.0 stopped at elaboration, [#59](https://github.com/chili-chips/openCologne-PCIE/issues/59)); 0.24.0 elaborated it ([#24](https://github.com/chili-chips/openCologne-PCIE/issues/24) fixed), but every LCRC was X: a constant function's local array had its dimensions swapped, [#30](https://github.com/chili-chips/openCologne-PCIE/issues/30) |
| Electrical idle on the line | `NOSIG` (the K flag and `0xFF`) per symbol on the PIPE; constant 0 on the serial line | the same | the same |
| Open source | yes | yes | no: free of charge, closed source |

Four fixes got there, all in openPCIE's `pcievhost-speed.patch`:

1. upstream's PIPE wrapper hid `Z` from the model (openPCIE issue 53);
2. electrical idle is now a driven value, `NOSIG`, with no `Z` and no Verilator side-band ([#17](https://github.com/chili-chips/openCologne-PCIE/issues/17));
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

`tb.sv` has no defines: its settings are parameters, which the Makefile passes to each simulator (`TB_PARAMS`: Verilator `-G`, Icarus `-Ptb.`, JanusHDL `-g`):

| Parameter | Set by | Effect |
|---|---|---|
| `EP_RTL` | `EP=rtl` | our EP RTL instead of the EP model |
| `IFACE_SERIAL` | `IFACE=serial`, `phy` | the host on the serial line |
| `IFACE_PHY` | `IFACE=phy` | the EP model behind our PHY (`ep_model_phy`) |
| `DUMP` | `DUMP=1` | writes `tb.fst`, `tb_serial.fst`, `tb_phy.fst`, `tb_rtl.fst` or `tb_rtl_serial.fst` (JanusHDL: its own `--fst`) |
| `PPM`, `RX_RETIME`, `POL_DN` | `PPM`, `RETIME`, `POL` | see the make variables above |

The DUT and the host sit in generate blocks, one per setting (`tb.g_ep_model.dut`, `tb.g_ep_rtl.dut`, `tb.g_ep_rtl_serial.dut`, `tb.g_ep_phy.dut`, `tb.g_ep_serial.dut`; the host `tb.g_rc.u_rc` or `tb.g_rc_serial.u_rc`). A mode compiles only its own blocks' modules. Verilator resolves a dotted reference even in a block not taken, so the references into `top`, `pcie_top` and `ep_model_phy` (the SerDes pins of `top`, three dumps) are in [`models/tb_glue_*.sv`](models), bound into `tb` by the mode that compiles them (`TB_GLUE`).

The model's own defines (`EXCLUDE_LTSSM`, `VPROC_SV`, `ICARUS`, `VPROC_BYTE_ENABLE`, ...): [openPCIE_BFM, build defines](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#build-defines).

### From XSIM to Verilator, via Icarus

openPCIE runs its co-simulation on XSIM, for the encrypted Artix-7 hard macros; here all RTL is open, so it moved to Verilator and Icarus. What that took (libraries per simulator, every module present, `NOSIG`, one LTSSM on both sides, macro order, portable delays): [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#from-xsim-to-verilator-via-icarus).

### VIP versions and local changes

VProc, pcieVHost and mem_model, their versions and our changes to them are openPCIE_BFM's: [versions](https://github.com/chili-chips/openPCIE_BFM/blob/main/1.upstream/vip/README.md), [patches](https://github.com/chili-chips/openPCIE_BFM#file-structure). What this repo still carries itself is the rv32 ISS, copied into [`vip/rv32`](vip/README.md) by [`tools/vip-import.sh`](tools/vip-import.sh):

| Component | In use | Source |
|---|---|---|
| rv32 ISS **(modified, see below)** | `main` 774d84fa | [wyvernSemi/rv32](https://github.com/wyvernSemi/rv32) |

| File | Change | Why |
|---|---|---|
| rv32 `src/rv32csr_cpu.cpp` (in [`models/rv32/rv32-openpcie.patch`](models/rv32/rv32-openpcie.patch), from openPCIE) | the timer-compare check in `process_interrupts()` no longer charges cycles | it added 2 cycles to every instruction |
| rv32 `src/rv32i_cpu.cpp` (same patch) | `sw`, `sh` add the store extra cycles | upstream adds the load ones |
| [`models/rv32/usercode/rv32_timing_config.h`](models/rv32/usercode/rv32_timing_config.h) | PicoRV32, eduBOS5 2-/3-stage timing tables, measured on openPCIE's SOC RTL | see openPCIE's [Our Local VIP Improvements](https://github.com/chili-chips/openPCIE/blob/main/5.sim/README.md#our-local-vip-improvements) |
| [`models/rv32/usercode/VUserMain0.cpp`](models/rv32/usercode/VUserMain0.cpp) | no fetch/load wait states; bus credit; waits for reset release, restarts on reset | the same |

The rv32 integration code in `models/rv32/usercode` is openPCIE's, without its `COUNTERS` (Zicntr) option.

## VProc Software

A VProc program is C or C++ with `VUserMain<n>()` as its entry point. Its C++ API, and the `mem.h` API to the sparse memory: [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#vproc-and-memh-api). Headers in `$VIP_DIR/include` ([Running the co-simulation](#running-the-co-simulation)).

<div align="center">
<img alt="soc_cpu VProc software stack" src="../0.doc/5.sim/soc-cpu-vproc-stack.png" width=800>
</div>

### The CPU node: three ways to run the SOC's software

With `EP=rtl`, node 0 can stand in for eduBOS5 in the SOC's CPU socket ([`models/soc_cpu.VPROC.sv`](models/soc_cpu.VPROC.sv), on the same `soc_if` bus), in the same three ways as on openPCIE, chosen with `CPU`:

- **RTL** (`CPU=rtl`, default): eduBOS5 itself runs `firmware.hex`, as in the bitstream. The reference.
- **Native** (`CPU=vproc`): the firmware's own sources, compiled for the host, drive the bus ([HAL](#hal)); [`usercode/VUserMain0.cpp`](usercode/VUserMain0.cpp) calls them.
- **ISS** (`CPU=iss`): the [rv32](https://github.com/wyvernSemi/rv32) instruction set simulator runs the real RISC-V `firmware.elf`: real instructions, interpreted rather than executed by RTL. Its integration program ([`models/rv32/usercode`](models/rv32/usercode)) routes each load and store to the memory model, to a bus transaction on the SOC, or back to the ISS. The ISS sources, with openPCIE's fixes, are in [`vip/rv32`](vip/rv32).

The ISS reads its options from `vusermain.cfg`, as a command line for `vusermain0`. Timing models make it count cycles like a given core; `-V EDUBOS5STG2` (2-stage eduBOS5) or `-V EDUBOS5STG3` match ours.

**The ISS in WaveCrux.** The SOC's `rvfi` stays 0 under the ISS: it runs its instruction loop in C and calls back only for memory, unimplemented instructions and interrupts, so no retired instruction reaches the HDL. Its loads and stores to the SOC still show as bus transactions (`soc_if`). A subset (`rvfi_valid`, `rvfi_pc_rdata`, `rvfi_insn`) would need a per-instruction ISS hook and a VProc write per instruction, slowing it down. Not worth it: the ISS has better tools, `-r` (run-time disassembly in the log) and `-g` (gdb). WaveCrux matters for the RTL CPU, which has neither.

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

The simulation is a native process including the user programs, so the host `gdb` debugs them directly; build with `-g` (the default `OPTFLAG`):

```sh
gdb --args obj/verilator/Vtb                                          # Verilator
gdb --args vvp -n -M obj/icarus -m VProc obj/icarus/sim               # Icarus
(gdb) break VUserMain2
(gdb) run
```

No simulator kernel to attach to, unlike XSIM: the breakpoint stops the whole simulation, and the host program's C++ state (a TLP it built, the BAR values it read) is inspected as in any program.

Code on the rv32 ISS uses the RISC-V `gdb`: with `-g` in `vusermain.cfg`, the ISS opens a TCP port and prints its number (e.g. `RV32GDB: Using TCP port number: 49152`); `(gdb) target remote :49152` connects. Details: [ISS manual](https://github.com/wyvernSemi/rv32/blob/main/iss/doc/iss_manual.pdf).

## The mem_model Co-Simulation Sparse Memory Model

A sparse memory in C, part of pcieVHost, shared by VProc programs and the `mem_model` HDL component: [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM/blob/main/2.rtl/README.md#vproc-and-mem_model). Its integration here: [`models/cosim/README.md`](models/cosim/README.md).

## Driving the PCIE Link

The EP has a single x1 PIPE port, 64 bits wide (`pipe_top`). `pcieVHostPipex1`, the PIPE wrapper of the pcieVHost model, drives it at Gen1 (Gen2 only when the EP offers it; ours is Gen1). On a 64-bit PIPE, eight symbols travel per PIPE clock, so `pclk` runs at `pcieclk`/8: 31.25 MHz against the 250 MHz symbol clock of Gen1. Configuring and driving the model: [the HDL component](https://github.com/chili-chips/openPCIE_BFM/blob/main/1.upstream/pcievhost-guide/README.md#the-hdl-component) in openPCIE_BFM.

## HAL

One HAL, [`csr_regs.h`](../4.build/csr_build/csr_regs.h), serves the firmware on eduBOS5 and compiled for the host in co-simulation. Only its back end changes: the lines under `#ifdef VPROC` turn each access into a _VProc_ bus cycle. The design is openPCIE's ([HAL](https://github.com/chili-chips/openPCIE/blob/main/5.sim/README.md#hal)).

- **Generation:** `make -f MakefileCSR` in `4.build` generates the CSR RTL and the C header `csr.h` from the single register map `csr_build/csr.rdl`.
- **Accessors** take register offsets and the CSR base address from `csr.h`: `CSR_REG32()` for a whole register, `CSR_GET()`, `CSR_SET()` and `CSR_RMW()` for one field.
- **On eduBOS5:** loads and stores (`lw`, and `sb`, `sh` or `sw` as wide as the field's bytes).
- **On the host** (C++ with `VPROC` defined): _VProc_ bus cycles: `VRead`, `VWrite`, or `VWriteBE` with the byte enables of the core's store, each followed by `CSR_VP_GAP` (8) idle SOC cycles.

Two more host differences:

- **Entry point:** every _VProc_ node starts at `VUserMain<n>`, and the simulator has its own `main()`, so the firmware is compiled with `-Dmain=fw_main`, called by a `VUserMain0` shim.
- **Halt:** `halt()` in [`3.sw/common/pcie.c`](../3.sw/common/pcie.c) ends in an endless loop. Under `VPROC` the loop ticks the _VProc_ node, so the simulation runs on to its end.

`make EP=rtl CPU=vproc run` runs it on node 0 ([above](#the-cpu-node-three-ways-to-run-the-socs-software)).

## References
- [Logic sim using pcieVHost and 3rd Party PCIe](https://www.linkedin.com/pulse/case-study-logic-simulation-environment-using-third-party-southwell-tyere)
- [VProc](https://github.com/wyvernSemi/vproc)
- [mem_model](https://github.com/wyvernSemi/mem_model)
- [PCIe VHost Model](https://github.com/wyvernSemi/pcievhost)
- [rv32 RISC-V ISS](https://github.com/wyvernSemi/rv32/tree/main/iss)
- [cocotbext-pcie](https://github.com/alexforencich/cocotbext-pcie): Alex Forencich's PCIE models for cocotb (Python)
- [WaveCrux PCIE decoders](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie): PIPE and DLL traffic as transactions in the waveform
- [WaveCrux TLP decoder](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie-tlp): our TLP plugin, every TLP named, each completion paired with its request
- [WaveCrux RV32 ISA decoder](https://github.com/Ferrite-Engineering/wavecrux/tree/main/assets/decoders/isa/riscv): RISC-V instructions in the waveform
- [SystemRDL](https://www.accellera.org/downloads/standards/systemrdl)
- [PeakRDL and SystemRDLcompiler](https://github.com/SystemRDL)

--------------------
#### End of Document
