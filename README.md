[![NLnet:Funded](https://badgen.net/badge/NLnet/Funded/08C)](https://nlnet.nl/project/OpenCologne-PCIe/)
[![Stars](https://badgen.net/github/stars/chili-chips/openCologne-PCIE?label=Stars)](https://github.com/chili-chips/openCologne-PCIE/stargazers)
[![GitLab:Mirror](https://badgen.net/badge/GitLab/Mirror/08C)](https://gitlab.com/chili-chips/openCologne-PCIE)
[![License:BSD-3/CC-BY-SA](https://badgen.net/badge/License/BSD-3%2FCC-BY-SA/blue)](LICENSES)
[![REUSE:Compliant](https://badgen.net/badge/REUSE/Compliant/green)](REUSE.toml)
[![eduBOS5:YES](https://badgen.net/badge/eduBOS5/YES/green)](https://github.com/chili-chips/eduBOS5)
[![pcievhost:YES](https://badgen.net/badge/pcievhost/YES/green)](https://github.com/chili-chips/openPCIE_BFM)
[![WaveCrux:YES](https://badgen.net/badge/WaveCrux/YES/green)](2.rtl/4.dll/README.md#viewing-the-dll-in-wavecrux)
[![JanusHDL:YES](https://badgen.net/badge/JanusHDL/YES/green)](https://que.no/janushdl/)
[![cocotb:YES](https://badgen.net/badge/cocotb/YES/green)](https://www.cocotb.org)
[![fCAPZ:Planned](https://badgen.net/badge/fCAPZ/UART%2C%20then%20SPI/grey)](https://github.com/lcapossio/fpgacapZero/issues/89)
[![Lint](https://badgen.net/github/checks/chili-chips/openCologne-PCIE/main/run-lint?label=Lint)](https://github.com/chili-chips/openCologne-PCIE/actions/workflows/lint.yml)
[![Verible](https://badgen.net/github/checks/chili-chips/openCologne-PCIE/main/verible?label=Verible)](https://github.com/chili-chips/openCologne-PCIE/actions/workflows/verible.yml)
[![Firmware](https://badgen.net/github/checks/chili-chips/openCologne-PCIE/main/firmware?label=Firmware)](https://github.com/chili-chips/openCologne-PCIE/actions/workflows/firmware.yml)
[![QEMU](https://badgen.net/github/checks/chili-chips/openCologne-PCIE/main/qemu?label=QEMU)](https://github.com/chili-chips/openCologne-PCIE/actions/workflows/qemu.yml)
[![Co-sim](https://badgen.net/github/checks/chili-chips/openCologne-PCIE/main/cosim?label=Co-sim)](https://github.com/chili-chips/openCologne-PCIE/actions/workflows/sim.yml)
[![8b10b-Formal:Pass](https://badgen.net/badge/8b10b%20Formal/Pass/green)](https://github.com/chili-chips/openSERDES_BFM/tree/main/1.gatemate/2.formal)
[![DLL+PHY-Sim:Pass](https://badgen.net/badge/DLL%2BPHY%20Sim/Pass/green)](2.rtl/4.dll/sim)
[![TopSim:Pass](https://badgen.net/badge/TopSim/Pass/green)](5.sim)
[![PCIE:Gen1x1](https://badgen.net/badge/PCIE/Gen1%20x1%20on%20board/green)](#project-status)
[![BurstPIO:YES](https://badgen.net/badge/BurstPIO/YES/green)](2.rtl/README.md#burst-pio-bar2-in-hardware)
[![DMA:YES](https://badgen.net/badge/DMA/YES/green)](2.rtl/8.dma/README.md)
[![LiteX:YES](https://badgen.net/badge/LiteX/YES/green)](7.litex/README.md)

**openCologne-PCIE** is a **soft PCIE EndPoint core** for the Cologne Chip GateMate FPGA, built with the fully opensource [nextpnr-himbaechel](https://github.com/YosysHQ/nextpnr) and [Project Peppercorn](https://github.com/YosysHQ/prjpeppercorn) tools. It continues [openCologne](https://github.com/chili-chips/openCologne) and complements the [openPCIE](https://github.com/chili-chips/openpcie) RootComplex.

> **To our knowledge, the only open-source soft PCIE EndPoint stack for GateMate that's built from scratch.**

<div align="center">
  <img alt="openCologne-PCIE logo" width="30%" src="0.doc/artwork/openCologne-PCIE.hex.png">
</div>

#### 🧱 Clearly layered and portable
- The SerDes PHY is the only Hard Macro (HM): the rest of the RTL stack can move to other FPGA families and [OpenROAD](https://github.com/The-OpenROAD-Project) ASICs.
- The Transaction Layer's user interface is compatible with the Artix-7 `PCIE_2_1` HM.

#### 🔬 End-to-end simulated
- Comes with its own open-source **Verification IP (VIP)**.
- Four simulators: _Verilator, Icarus, JanusHDL, XSIM_ (XSIM runs our EP behind the Artix-7 `PCIE_2_1` HM, in openPCIE).
- Waveforms read as PCIE transactions in the _WaveCrux_ decoders.

#### 🔌 Hardware PCBs
- Two PCIE cards for GateMate: M.2 and "Slot".
- Each takes any GateMate die (A1, A2, A4) as a BOM variant.
- They plug into 3rd-party carriers, and into our open-source [PCIE Backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb/openpci2-backplane).

#### 🧪 Lab-tested for interoperability
- A Raspberry Pi CM5 host ran PIO and DMA over 15 loads, then 44 more. No data was corrupted, even through line errors ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58), [board campaign](6.test/README.md#board-campaign-2026-12-10)).
- On the CM5, the bit error rate meets the spec (1e-12): below 9.8e-14 on one 4.2 h load under DMA. Card to host, 327 GB of DMA frames arrived with 0 bad ([more](6.test/README.md#bit-error-rate)).
- openPCIE's AMD/Xilinx Artix-7 Root Complex, direct on the backplane: PIO and DMA both ways, DMA at 219.2 MB/s to the host and 222.3 from it, and 355.5 GB in 34 minutes with no errors ([videos and stress test](6.test/README.md#interoperability-with-artix7-rc), [one command](6.test/2.a7rc-tests/README.md)). A picture, a game and a drawing page go from one PC to another over the link.
- Next: a Linux PC, and behind a PCIE Gen2.1 Switch (ASM1184e).

#### 🧩 LiteX integration
- Our core is LitePCIe for GateMate: [LitePCIe](https://github.com/enjoy-digital/litepcie)'s DMA is already inside, and a thin gasket connects it to a LiteX SoC. Part 1 is merged ([PR #73](https://github.com/chili-chips/openCologne-PCIE/pull/73)), a step toward a community-maintained _openCompute_ PCIE ecosystem.

#### 🎁 Beyond the original scope
- Burst PIO, LitePCIe-compatible DMA, MSI, performance and robust error handling: [Bonus Features](#bonus-features).

### Design Blueprint: Minimal, yet functional PCIE EP core

<div align="center">
  <img alt="PCIe EndPoint top-level stack" width="35%" src="0.doc/2.rtl/pcie-ep-top-stack.png">
</div>

PCIE is complex, and most users need little of it. So we build a barebones EP that still works with real PCIE hardware and software.

| Area | Scope |
|---|---|
| Application | **PIO** reads and writes, plus one MSI. **DMA** (LitePCIe's) is an option, off by default. The difference: [Access Types](#access-types). |
| Speed | **`Gen1`**. Gen2 (5 Gbps) is future work: the GateMate SerDes struggles at 5 Gbps ([1.pcb](1.pcb/README.md)), and Gen2 needs the rate change in Recovery.Speed, since every link trains at Gen1 first. |
| Width | **`x1 (single-lane)`** only. Width training just wakes the link from its down state. |
| Functions | **`One Physical Function (PF0)`**. No _Virtual Functions_ (VF), _Traffic Classes_ (TC) or _Virtual Channels_ (VC). |
| Configuration Space | Bare minimum, mostly hard-coded. **BAR0** (PIO, in hardware or firmware) and **BAR2** (Burst PIO), programmed by the Root Port. BAR0 is 32-bit. BAR2 is 64-bit prefetchable when it is only RAM (`BAR2_PF`, BAR3 its upper half), else 32-bit. One MSI vector. |
| Power states | As few as possible, mainly for the SerDes, the largest consumer. See [PHY](2.rtl/1.phy/README.md). |

> The GateMate A1 die has one SerDes. A 2-lane link on the two-die A2 would split the stack across two dice: a project of its own. The PCIE stack fills most of the A1, so on the A2 and A4 the other dies hold the user app.

### Project Structure

<table align="center">
  <tr><th>Go to</th><th>For</th></tr>
  <tr><td><a href="1.pcb/README.md">1.pcb</a></td><td>EP card and test setup</td></tr>
  <tr><td><a href="2.rtl/README.md">2.rtl</a></td><td>RTL: PHY, PIPE, MAC, DLL, TL, trn_bridge, SOC, DMA</td></tr>
  <tr><td><a href="3.sw/README.md">3.sw</a></td><td>EP firmware</td></tr>
  <tr><td><a href="4.build/README.md">4.build</a></td><td>Build flow</td></tr>
  <tr><td><a href="5.sim/README.md">5.sim</a></td><td>Test bench and VIP</td></tr>
  <tr><td><a href="6.test/README.md">6.test</a></td><td>Lab test from the host</td></tr>
  <tr><td><a href="7.litex/README.md">7.litex</a></td><td>LiteX integration</td></tr>
  <tr><td><a href="CHANGELOG.md">CHANGELOG</a></td><td>What changed, release by release (now: v0.2, release candidate)</td></tr>
</table>

### Quick Start

Linux or WSL. You need:
- **to simulate:** Verilator 5.055 devel (with `liblz4-dev`), Icarus Verilog 14.0 devel and sv2v (Icarus reads eduBOS5 through it), a C/C++ compiler, and the OSS CAD Suite 2026-12-17 (its `yosys-config` supplies the GateMate cell models)
- **to lint:** Verible too
- **for a bitstream:** the OSS CAD Suite (Yosys + slang, nextpnr-himbaechel, gmpack)

The CSR files and `firmware.hex` are checked in. PeakRDL and the xPack RISC-V GCC are needed only to change them. Exact versions: [4.build, Tool versions](4.build/README.md#tool-versions).

```sh
git clone --recurse-submodules https://github.com/chili-chips/openCologne-PCIE
cd openCologne-PCIE/5.sim
make run                  # the EP model, Verilator: ends "RC MODEL RESULT: PASS"
make EP=rtl A7RC=1 run    # our EP RTL, the default build
bash run-sanity.sh        # ten runs, about 5 minutes
cd ../4.build/hw_build
bash run-lint.sh && bash run-format.sh --check
bash ../sw_build/run-fw-qa.sh          # firmware QA (a report: non-zero until its findings are cleared)
bash ../../qa-kit/hygiene/run-hygiene.sh   # reuse, line endings, local paths, AI credits
bash run-synth.sh && bash run-pnr.sh   # the bitstream, ~/.cache/opencologne-pcie/synth/top.bit
```

On the board: [Load the bitstream](4.build/README.md#load-the-bitstream).

### References:

- **[PCIE Primer](http://www.anita-simulators.org.uk/wyvernsemi/articles/pci_express.pdf) by Simon Southwell**
- **[openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM)**, our PCIe RC/EP model on Simon's pcieVHost, with openPCIE's A7RC driver + checker: the test bench's host
- **[openSERDES_BFM](https://github.com/chili-chips/openSERDES_BFM)**, our open model of the GateMate SerDes, for simulation with the serial line
- **[eduBOS5](https://github.com/chili-chips/eduBOS5)**, our open-source RISC-V CPU (RV32I here, M optional), the SOC's CPU with `PLUS_EDUBOS5`

--------------------

# HW Architecture

### EP card: Intergalaktik ULX5M-M2

<div align="center">
  <a href="https://canva.link/vyykwt6k7odhs3t" target="_blank" rel="noopener"><img width="70%" alt="ULX5M-M2 promo video (click to watch with sound)" src="0.doc/1.pcb/Intergalaktik-ULX5M.png"></a>
</div>

Our M.2 card is the [ULX5M-M2](1.pcb/README.md) by [Intergalaktik](https://intergalaktik.eu) and [Radiona](https://radiona.org) ([sources](https://github.com/intergalaktik/ulx5m-m2)). The slot card is in [1.pcb](1.pcb/README.md#pcie-edgeslot-card), and so is the [ULX5M-GS](1.pcb/README.md#cm4-module-ulx5m-gs) CM4 module. How we test them: [Hosts](#hosts).

--------------------

# PIPE is not a dream!

<div align="center">
  <img alt="PCIe physical layer sub-blocks" width="90%" src="2.rtl/1.phy/0.doc/PHY-Layers.drawio.png">
</div>

Nobody had used the GateMate SerDes for PCIE before us, so expect PHY issues (signal integrity, jitter). The PHY lives in **`2.rtl/1.phy`**, the **P**hysical **I**nterface for **P**CI **E**xpress (PIPE) in **`2.rtl/2.pipe`**.

> PIPE keeps the generic logic apart from the FPGA-specific RTL. A port to another vendor only revisits the thin layer behind PIPE.

--------------------

# RTL Architecture

Two major parts:
- **PCIE-capable SerDes:** Cologne Chip's **proprietary** mixed-signal hard IP, in a thin soft wrapper (_phy_top_) with a standard PIPE interface. In simulation, our open [openSERDES_BFM](https://github.com/chili-chips/openSERDES_BFM) stands in for it, and runs faster.
- **PCIE protocol stack:** soft RTL. PIPE and MAC/LTSSM started in [gatemate-pipe](https://github.com/colognechip/gatemate-pipe), a repo Cologne Chip hosts; we rewrote both in December 2026. The eduBOS5 RISC-V SOC is optional (`PLUS_EDUBOS5`); by default, BAR0 is answered in hardware (`hw_pio`).

> **TRN-compatible:** the TL's user interface is AXI-Stream with the handshakes of the TRN interface of AMD's Artix-7 `PCIE_2_1` in EndPoint mode, cut to the signals we use. `trn_compat` maps it to TRN for user logic written for that hard macro, and lists what is not supported ([details](2.rtl/README.md#compatibility-goal-an-artix-7-endpoint-in-open-source)).

<div align="center">
  <img alt="RTL blocks of the EndPoint: SOC, trn_bridge, soft TL+DLL+MAC, the DMA and BAR2 Burst PIO on the TL's streams, phy_top with pipe_top and the GateMate SerDes, its BFM below; SerDes analog knobs, power and PCB lines tuned by Intergalaktik" src="0.doc/2.rtl/block-diagram.drawio.png" width="100%">
</div>

Details: [2.rtl/README.md](2.rtl/README.md)

### Feature Matrix

A PCIE 2.1 EndPoint, Gen1 x1. ✅ yes, 🟠 partly, ❌ no, ⬜ planned. 🎁 **bonus**: beyond the original scope ([all of them](#bonus-features)). Full tables per layer: [MAC](2.rtl/README.md#2-mac-physical-layer-to-pipe), [DLL](2.rtl/README.md#3-dll-dll_if), [TL](2.rtl/README.md#4-tl-axis_if), [configuration space](2.rtl/README.md#5-type-0-configuration-space).

| Layer | Feature | | Notes |
|---|---|---|---|
| PHY | Gen1, x1 | ✅ | Gen2 is future work |
| PHY | [Clock tolerance compensation](2.rtl/2.pipe/README.md#clock-tolerance-compensation) | ✅ | not needed: a common REFCLK keeps both ends synchronous ([#26](https://github.com/chili-chips/openCologne-PCIE/issues/26)); our MAC sends SKP and takes 1 to 5 |
| PHY | 🎁 [Spread Spectrum Clocking (SSC)](2.rtl/1.phy/README.md) support | ✅ | common clock, down to -5000 ppm at 30-33 kHz: the SerDes PLL tracks it with `PLL_CI` 4; clean on the Artix7-RC backplane ([#82](https://github.com/chili-chips/openCologne-PCIE/issues/82), [6.test](6.test/README.md#interoperability-with-artix7-rc)); simulated with `make SSC=1` |
| MAC | [LTSSM](2.rtl/3.mac/README.md#state-and-transition-table) | 🟠 | no L0s, L1, L2, Loopback, Compliance (Hot Reset and Disabled from the host: yes) |
| MAC | Scrambling, lane polarity inversion | ✅ | |
| MAC | 🎁 [Extended Synch](2.rtl/3.mac/README.md#a-disturbed-link-back-without-going-down) | ✅ | Link Control bit 7: 1024 TS1 in Recovery, so a protocol analyzer can lock; Linux leaves it off |
| DLL | Ack/Nak, LCRC, sequence numbers, replay | ✅ | |
| DLL | 🎁 Large retry buffer | ✅ | 14 TLPs in flight: EP → host 3 times faster |
| DLL | Flow control: InitFC, UpdateFC | ✅ | |
| DLL | Power management DLLPs | ❌ | no ASPM, no L1 |
| DLL | 🎁 [Error injection](6.test/README.md#error-injection) | ✅ | corrupts one TLP in N to the host (LCRC or 8b/10b), to prove the host's error count; `PLUS_ERR_INJ`, simulated, and on a Raspberry Pi CM5 (2026-12-21); [all test and debug features](6.test/README.md#test-and-debug-features) |
| TL | Memory Read and Write | ✅ | 3- and 4-DW headers; BAR0 32-bit; BAR2 64-bit prefetchable when it is only RAM |
| TL | Configuration Type 0 | ✅ | in RTL, no firmware needed |
| TL | I/O, Locked, AtomicOp, Configuration Type 1 | ❌ | Unsupported Request |
| TL | 🎁 Messages | 🟠 | in: PME_Turn_Off, Set_Slot_Power_Limit; out: PME_TO_Ack, ERR_* |
| TL | Ordering, transmit credit gate | ✅ | 2.4.1, 2.6.1.1 |
| TL | 🎁 Max_Payload_Size, Max_Read_Request_Size | ✅ | MPS 128 or 256; MRRS up to 512 |
| TL | 🎁 Reads outstanding (tags), the DMA's | ✅ | 8, in a 2 KB buffer cut by MRRS (4 at 512): 2 KB in flight, full speed while the host answers within about 5 µs; [`DMA_TAGS`](2.rtl/8.dma/README.md) 2 to 16 |
| TL | ECRC, Traffic Classes, Virtual Channels | ❌ | TC0, VC0 |
| TL | 🎁 Requests only with Bus Master Enable | ✅ | the SOC's and the DMA's |
| TL | 🎁 Completion Timeout | 🟠 | the DMA's reads only |
| TL | 🎁 User interface: TRN, Artix-7 compatible | ✅ | as Artix-7 `PCIE_2_1` (`trn_compat`) |
| Config | 🎁 MSI | ✅ | one vector, 64-bit; no INTx, no MSI-X |
| Config | 🎁 Power Management | 🟠 | D0, D3hot |
| Config | 🎁 [AER](#-aer-and-link-counters) | ✅ | sticky status and First Error Pointer at 100h; masks and severities fixed at their defaults, no Header Log |
| Config | 🎁 Vendor-Specific: [link counters](#-aer-and-link-counters) | ✅ | five 16-bit counters at A0h: 8b/10b errors, Naks received, Recoveries, replay timeouts, link downs |
| Data | Singular PIO: BAR0, firmware on eduBOS5 (`PLUS_EDUBOS5`) | ✅ | 4 KB, aliased over the BAR; control only while DMA runs ([why](#access-types)) |
| Data | 🎁 Singular PIO: BAR0, in hardware ([`hw_pio`](2.rtl/README.md#without-the-cpu-plus_edubos5--0)) | ✅ | the default build; 4 KB, aliased over the BAR |
| Data | 🎁 [Burst PIO](2.rtl/README.md#burst-pio-bar2-in-hardware): BAR2, hardware | ✅ | 4 KB block RAM, aliased over the 64 KB BAR, no CPU; off by default (`PLUS_BAR2_BURSTPIO`) |
| Data | 🎁 [DMA](2.rtl/8.dma/README.md): LitePCIe's | ✅ | its driver unchanged; `PLUS_DMA`, run on a board |
| Data | 🎁 [DMA test](6.test/README.md#dma-test-plus_dma_test): picture generator and checker | ✅ | a moving picture both ways over the DMA, checked pixel by pixel; `PLUS_DMA_TEST`; simulated, and on a Raspberry Pi CM5 (2026-12-21); built from @goran-mahovlic's seed |
| Data | 🎁 [SPI access port for PCIE DMA](2.rtl/8.dma/test/README.md#dma_spi_tap-the-loopbacks-data-on-the-jtag-pins): what the host sends by DMA, out over SPI on the JTAG pins | ✅ | no word lost: the DMA waits while the 32 KB FIFO is full; `PLUS_DMA_SPI`; simulated, and on the boards with openPCIE's RC ([demos](6.test/2.a7rc-tests/README.md#demos)) |
| Test | 🎁 [QEMU](#-qemu-for-driver-development-and-ci): real Linux drivers on our RTL | ✅ | a QEMU Linux guest sees our EP as a PCIe card; `lspci`, `litepcie.ko`, DMA and MSI run on the RTL under Verilator; in CI ([qemu.yml](.github/workflows/qemu.yml)); emulator by Goran Mahovlic / [Intergalaktik](https://intergalaktik.eu), CI by Milan Mitch Jelicanin / [Fractas Labs](https://www.fractas.com) |
| Test | 🎁 [IBERT in ngscopeclient](6.test/README.md#eye-scan-jitter-and-protocol-analysis): the SerDes eye scan | ⬜ | a 2-D eye at the receiver, swept over JTAG on a live link, no logic in the FPGA |
| SoC | 🎁 [LiteX](7.litex/README.md): LitePCIe for GateMate, our core with a thin gasket | ✅ | merged ([PR #73](https://github.com/chili-chips/openCologne-PCIE/pull/73)); [status](7.litex/README.md) |
| SoC | 🎁 Artix-7 `PCIE_2_1` HM compatibility wrapper ([`trn_compat`](2.rtl/README.md#compatibility-goal-an-artix-7-endpoint-in-open-source)) | ✅ | user logic written for the AMD hard macro's TRN runs on our core; the gaps are listed |

--------------------

# Bonus Features

The original scope was a minimal EndPoint with PIO. Everything below goes beyond it, and is marked 🎁 in the [Feature Matrix](#feature-matrix) and [Project Status](#project-status).

<table>
<tr><th><sub>Bonus</sub></th><th><sub>What it gives</sub></th><th><sub>Status</sub></th></tr>
<tr><td><sub><a href="2.rtl/README.md#burst-pio-bar2-in-hardware">Burst PIO</a></sub></td><td><sub>BAR2 in hardware, up to 256 bytes a TLP: 220/197 MB/s, no CPU</sub></td><td><sub>✅ simulation, Raspberry Pi CM5 and openPCIE's Artix-7 RC</sub></td></tr>
<tr><td><sub><a href="2.rtl/8.dma/README.md">DMA</a>, LitePCIe-compatible</sub></td><td><sub>LitePCIe's Linux driver and <code>dma_test</code>, unchanged; 32- and 64-bit host addresses; 206 MB/s each way in simulation with no host limit; on a Raspberry Pi CM5, 219.1 EP to host and 224.3 host to EP; on openPCIE's Artix-7 RC, 219.2 and 222.3</sub></td><td><sub>✅ simulation, Raspberry Pi CM5 and openPCIE's Artix-7 RC</sub></td></tr>
<tr><td><sub>Singular PIO in hardware (<a href="2.rtl/README.md#without-the-cpu-plus_edubos5--0"><code>hw_pio</code></a>)</sub></td><td><sub>BAR0 answered with no CPU: the default build, 40.6/3.2 MB/s with 4 bytes</sub></td><td><sub>✅</sub></td></tr>
<tr><td><sub>Spec extras</sub></td><td><sub>MSI (one vector, 64-bit) ✅, requests only with Bus Master Enable ✅, Messages 🟠, Completion Timeout 🟠, Power Management 🟠: details in the <a href="#feature-matrix">Feature Matrix</a></sub></td><td><sub>✅ / 🟠</sub></td></tr>
<tr><td><sub><a href="7.litex/README.md">LiteX integration</a></sub></td><td><sub>LitePCIe for GateMate: our core with a thin gasket</sub></td><td><sub>✅ merged (<a href="https://github.com/chili-chips/openCologne-PCIE/pull/73">PR #73</a>); <a href="7.litex/README.md">status</a></sub></td></tr>
<tr><td><sub><a href="2.rtl/README.md#compatibility-goal-an-artix-7-endpoint-in-open-source">Artix-7 compatibility</a></sub></td><td><sub>the TL's user interface is TRN, as the Artix-7 <code>PCIE_2_1</code> hard macro; <code>trn_compat</code> maps it back for logic written for it</sub></td><td><sub>✅</sub></td></tr>
<tr><td><sub><a href="2.rtl/1.phy/README.md">Spread Spectrum Clocking (SSC)</a></sub></td><td><sub>a spread REFCLK (down to -5000 ppm at 30-33 kHz, common clock): the SerDes PLL tracks it with <code>PLL_CI</code> 4; <code>make SSC=1</code> checks it never slips</sub></td><td><sub>✅ simulation and Artix7-RC backplane (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/82">#82</a>)</sub></td></tr>
<tr><td><sub><a href="2.rtl/3.mac/README.md#a-disturbed-link-back-without-going-down">Extended Synch</a></sub></td><td><sub>with Link Control bit 7 set, Recovery sends at least 1024 TS1, so a protocol analyzer can lock</sub></td><td><sub>✅ simulation</sub></td></tr>
<tr><td><sub>Performance</sub></td><td><sub>Max_Payload_Size 256, Max_Read_Request_Size up to 512, a retry buffer of 14 TLPs (EP → host 3 times faster)</sub></td><td><sub>✅</sub></td></tr>
<tr><td><sub>Robust error handling</sub></td><td><sub>a bad symbol becomes EDB, the DLL Naks the TLP, the host replays it. No data lost at a bit error rate of 3.6e-9 on a board (<a href="6.test/README.md#board-campaign-2026-12-10">board campaign</a>). <a href="#-aer-and-link-counters">AER and link counters</a> tell the host which errors happened, and how often</sub></td><td><sub>✅</sub></td></tr>
<tr><td><sub><a href="#-aer-and-link-counters">AER and link counters</a></sub></td><td><sub>AER at 100h: a sticky status bit per error, the first one, ERR_* Messages, seen by <code>lspci</code> and Linux's AER driver. Five 16-bit counters at A0h (Code, Nak RX, Recovery, Replay timeout, Link down), read by <code>ep-link-test</code></sub></td><td><sub>✅ simulation</sub></td></tr>
<tr><td><sub><a href="6.test/README.md#error-injection">Error injection</a></sub></td><td><sub>the EP corrupts one TLP in N it sends (an LCRC bit or a bad 8b/10b code), never the replay. The host must Nak and count each, so a clean count from it is a real EP → host error bound (<code>PLUS_ERR_INJ</code>; <a href="6.test/README.md#test-and-debug-features">all test and debug features</a>)</sub></td><td><sub>✅ simulated, and on a Raspberry Pi CM5 (2026-12-21)</sub></td></tr>
<tr><td><sub><a href="6.test/README.md#dma-test-plus_dma_test">DMA test</a></sub></td><td><sub>a picture generator before the DMA writer, a checker after the reader: every pixel checked, both ways, at full rate, and shown on a screen (<code>PLUS_DMA_TEST</code>)</sub></td><td><sub>✅ simulated, and on a Raspberry Pi CM5 (2026-12-21); built from @goran-mahovlic's seed (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/58">#58</a>)</sub></td></tr>
<tr><td><sub><a href="2.rtl/8.dma/test/README.md#dma_spi_tap-the-loopbacks-data-on-the-jtag-pins">SPI access port for PCIE DMA</a></sub></td><td><sub>what the host sends by DMA, read out over SPI on the card's JTAG pins, with no word lost (<code>PLUS_DMA_SPI</code>)</sub></td><td><sub>✅ simulated, and on the boards with openPCIE's RC: a picture, a game and a drawing page from one PC to another (<a href="6.test/2.a7rc-tests/README.md#demos">demos</a>)</sub></td></tr>
<tr><td><sub><a href="#-qemu-for-driver-development-and-ci">QEMU</a></sub></td><td><sub>real Linux drivers (<code>lspci</code>, <code>litepcie.ko</code>, <code>dma_test</code>) in a QEMU guest, on our RTL under Verilator: DMA and MSI included, before any board</sub></td><td><sub>✅ simulation, in CI (<a href=".github/workflows/qemu.yml">qemu.yml</a>); emulator by Goran Mahovlic / <a href="https://intergalaktik.eu">Intergalaktik</a>, CI by Milan Mitch Jelicanin / <a href="https://www.fractas.com">Fractas Labs</a></sub></td></tr>
<tr><td><sub><a href="6.test/README.md#eye-scan-jitter-and-protocol-analysis">IBERT in ngscopeclient</a></sub></td><td><sub>the SerDes eye, swept over JTAG on a live link (phase × threshold), shown in ngscopeclient as a BERT: a step toward a GateMate PCIe protocol analyzer</sub></td><td><sub>⬜ planned (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/58#issuecomment-7762916023">the idea, in #58</a>)</sub></td></tr>
</table>

--------------------

# Access Types

There are two ways to move data over PCIE:

- **PIO** (programmed I/O): the host's CPU moves the data, reading and writing a window of our EP, a BAR.
- **DMA** (direct memory access): our EP moves the data. It reads and writes host memory itself, and raises an interrupt (MSI) when a block is done.

Our core has two kinds of PIO, so three access types in all:

<table>
<tr><th><sub>Access type</sub></th><th><sub>Who moves the data</sub></th><th><sub>What answers in our EP</sub></th><th><sub>Good for</sub></th></tr>
<tr><td><sub><b>PIO</b> (BAR0)</sub></td><td><sub>the host's CPU</sub></td><td><sub>hardware (<code>hw_pio</code>, the default), or firmware on our small RISC-V CPU (<code>PLUS_EDUBOS5 = 1</code>: Firmware PIO)</sub></td><td><sub>control, status, a few bytes</sub></td></tr>
<tr><td><sub><b>Burst PIO</b> (BAR2)</sub></td><td><sub>the host's CPU</sub></td><td><sub>hardware, a 4 KB block RAM</sub></td><td><sub>small blocks; large ones if the host can send full packets</sub></td></tr>
<tr><td><sub><b>DMA</b></sub></td><td><sub>our EP</sub></td><td><sub>hardware</sub></td><td><sub>large blocks, with any host</sub></td></tr>
</table>

**Firmware PIO and DMA: no bulk writes to BAR0.** The firmware takes about 30 µs for a 128-byte write. Block writes into BAR0 during DMA use up our posted credits, and the host must hold the Completions for our DMA reads behind them (PCIe ordering, D2a). In simulation H2C DMA fell from 210 to 9 MB/s ([`rtl-bar-dma`](5.sim/README.md)). Send bulk writes to BAR2 (Burst PIO), or build without the CPU (`hw_pio` on BAR0). Control writes are fine: 4-byte writes 20 µs apart cost 4%.

**Full packets make an access fast.** A PCIE packet (TLP) carries up to 256 bytes of data here, or 128 if the host [says so](2.rtl/8.dma/README.md#max_payload_size-128-or-256-bytes). Each also costs 20 to 24 bytes of overhead, however little it carries. Who builds the packet decides how full it is:

<table>
<tr><th><sub>Who sends the packets</sub></th><th><sub>Data per packet</sub></th><th><sub>Why</sub></th></tr>
<tr><td><sub><b>Linux CPU</b>: a PC, a Raspberry Pi</sub></td><td><sub>4 or 8 bytes</sub></td><td><sub>each load or store becomes a packet of its own. User space gets up to 64 bytes: BAR2 is prefetchable, so Linux maps it write-combined (<code>resource2_wc</code>)</sub></td></tr>
<tr><td><sub><b>Embedded CPU</b> whose software builds them, such as the eduBOS5 in <a href="https://github.com/chili-chips/openPCIE">openPCIE</a>'s Root Complex</sub></td><td><sub>up to 128 bytes</sub></td><td><sub>the software fills the packet a 4-byte word at a time, then sends it</sub></td></tr>
<tr><td><sub><b>Hardware</b> in the host</sub></td><td><sub>up to 256 bytes</sub></td><td><sub>it sends full packets back to back</sub></td></tr>
<tr><td><sub><b>Our EP</b>, with DMA</sub></td><td><sub>up to 256 bytes</sub></td><td><sub>the same, and any host will do</sub></td></tr>
</table>

So Burst PIO is almost a poor man's DMA. Our hardware takes full packets as fast as the line brings them. The catch: the host has to send them.

**Which one to use:**

<table>
<tr><th><sub>Your host</sub></th><th><sub>Control, status, up to a packet</sub></th><th><sub>Many packets</sub></th></tr>
<tr><td><sub>Linux</sub></td><td><sub>PIO: BAR0, or Burst PIO for speed</sub></td><td><sub><b>DMA</b></sub></td></tr>
<tr><td><sub>Embedded CPU, builds its own packets</sub></td><td><sub>PIO, with full packets where it can</sub></td><td><sub><b>DMA</b> if its CPU should be free, else Burst PIO</sub></td></tr>
<tr><td><sub>Hardware that sends full packets</sub></td><td><sub>PIO</sub></td><td><sub><b>Burst PIO</b>: on par with DMA, and nothing to set up</sub></td></tr>
</table>

> The DMA is off by default (`PLUS_DMA = 0`) to keep the build small. It meets timing ([with a recent nextpnr](4.build/README.md#tool-versions)). On a Raspberry Pi CM5 host, LitePCIe's driver and `dma_test` ran unchanged with 0 errors ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)). A host with RAM above 4 GB needs `PLUS_DMA_ADDR64`, or a 32-bit DMA window (on the CM5: `dtoverlay=pcie-32bit-dma-pi5`). `PLUS_DMA_ADDR64` without the overlay ran 4 of 4 loads on the CM5, `dma_test` 0 errors ([the driver fix](2.rtl/8.dma/README.md#64-bit-addresses)).

More: [Burst PIO](2.rtl/README.md#burst-pio-bar2-in-hardware), [DMA](2.rtl/8.dma/README.md), [firmware](3.sw/README.md).

--------------------

# SW Architecture

<div align="center">
 <img alt="EP firmware layers: application, PCIE driver, HAL, register map and startup, talking to the CSR block over the CPU memory bus, then through pcie_top, directly or behind the backplane switch, to the host Root Complex" src="0.doc/3.sw/sw-structure.drawio.png" width="100%">
</div>

With `PLUS_EDUBOS5 = 1`, firmware on eduBOS5 answers the host's Memory requests (PIO). The soft TL answers configuration requests either way. The default build has no CPU and answers BAR0 in hardware (`hw_pio`).

## HAL

One SystemRDL file, [`4.build/csr_build/csr.rdl`](4.build/csr_build/csr.rdl), gives both the CSR RTL and its HAL, through [`peakrdl`](https://peakrdl-cheader.readthedocs.io/en/latest/) ([how](5.sim/README.md#hal)). The firmware reaches every register through four accessors: `CSR_REG32()` for a register, `CSR_GET()`, `CSR_SET()` and `CSR_RMW()` for a field. On eduBOS5 they are loads and stores; compiled for the host in co-simulation, *VProc* bus cycles.

Details: [3.sw/README.md](3.sw/README.md)

--------------------

# Simulation Architecture

*Full end2end functional sim with multiple opensource simulators*

<div align="center">
    <img alt="openCologne-PCIE test bench: the host, openPCIE's A7RC driver + checker on RCPIPEx1__pcieVHost, on top, driving our DUT at its PIPE interface below it: MAC, DLL and TL RTL, CSR registers and the SOC CPU socket" width="100%" src="0.doc/5.sim/tb-structure.drawio.png">
</div>

The [test bench](5.sim/README.md) runs on Verilator or Icarus Verilog, or on JanusHDL (free, closed source). The host is openPCIE's A7RC driver + checker ([its PCIe 2.1 rules](5.sim/README.md#the-host-openpcies-artix-7-rc-model)). It sits on [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM), our model built on Simon Southwell's [_pcieVHost VIP_](https://github.com/wyvernSemi/pcievhost), as the RC (`RCPIPEx1__pcieVHost`). It drives our DUT at PIPE, trains the link and enumerates the EP. The same model already ran against AMD's `PCIE_2_1` hard macro in openPCIE. That raises the odds our EP works first time with a real Artix-7 RC.

<div align="center">
  <a href="https://github.com/chili-chips/openPCIE_BFM"><img width="13%" alt="openPCIE_BFM logo" src="0.doc/artwork/openPCIE_BFM.hex.png"></a>
  <a href="https://github.com/chili-chips/openSERDES_BFM"><img width="13%" alt="openSERDES_BFM logo" src="0.doc/artwork/openSERDES_BFM.hex.png"></a>
</div>

### Coverage plan: every layer, against a known-good partner

Either half of the design can be swapped for pcieVHost:

1. **`phy_top` → `RCPIPEx1__pcieVHost`** (pcieVHost as the RC): our MAC, DLL, TL and firmware get a full link partner at PIPE. The top-level run.
2. **`pcie_top` → `EPPIPEx1__pcieVHost_DUT`** (pcieVHost as the EP, `EP=model`): a known-good EP checks the host and the bench. `make`'s default.
3. **`phy_top` alone**, in its [block-level benches](2.rtl/README.md#simulation-layer-by-layer) ([scope](5.sim/README.md#scope-unit-debug-then-top-level-validation)), on our open SerDes BFM.

Waveforms decode as transactions in the [WaveCrux PCIE decoders](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie) and the [RV32 ISA decoder](https://github.com/Ferrite-Engineering/wavecrux/tree/main/assets/decoders/isa/riscv):

| View | Where |
|---|---|
| PIPE and DLL, block level | [DLL in WaveCrux](2.rtl/4.dll/README.md#viewing-the-dll-in-wavecrux) |
| Hai Luong's first MAC + DLL bench with pcieVHost | [pictures](2.rtl/4.dll/README.md#simulation-with-pcievhost) |
| Top level, every layer from PIPE to firmware | [EP in WaveCrux](5.sim/README.md#viewing-the-ep-in-wavecrux), [TL in WaveCrux](2.rtl/5.tlp/README.md#viewing-the-tl-in-wavecrux) |

* In place of the RTL CPU, [`soc_cpu.VPROC`](5.sim/models/README.md#soc_cpuvproc), built on the [_VProc_](https://github.com/wyvernSemi/vproc) virtual processor, runs native test code, the firmware itself (through the same [HAL](5.sim/README.md#hal)), or RISC-V code on the [rv32 ISS](5.sim/models/rv32/README.md).
* A C [sparse memory model](https://github.com/wyvernSemi/mem_model) is shared by logic and _VProc_ code ([notes](5.sim/models/cosim/README.md)).

Both BFMs are submodules: clone with `--recurse-submodules`, or run `git submodule update --init`.

Details: [5.sim/README.md](5.sim/README.md)

<div align="center">
  <img alt="WaveCrux: the whole EP=rtl run, every layer from the PIPE to the eduBOS5 firmware, from link training to firmware PASS" src="0.doc/5.sim/wavecrux-ep-overview.png" width="100%">
</div>

One run in [WaveCrux](https://wavecrux.app), from PIPE to firmware: link training, enumeration, PIO, PASS. The [walkthrough](5.sim/README.md#viewing-the-ep-in-wavecrux) zooms in layer by layer.

## 🎁 QEMU for Driver Development and CI

Real Linux drivers can meet our RTL before they meet the board. [qemu-PCIe-AI](https://github.com/intergalaktik/qemu-PCIe-AI) turns our EP into a PCIe card inside a QEMU Linux guest. The guest runs its usual tools and drivers; our RTL answers them under Verilator.

Credits: the emulator is by Goran Mahovlic / [Intergalaktik](https://intergalaktik.eu). Milan Mitch Jelicanin / [Fractas Labs](https://www.fractas.com) brought it into CI on GitHub Actions, and wrote `blink.py`, tested on a Linux PC and a Raspberry Pi.

How it works: the guest's PCIE accesses travel down this chain, one process per box.

```
Debian 13 guest ──vfio-user──► card_vfu (libvfio-user) ──CMP──► openPCIE_BFM RC ──PIPE──► our EP RTL (Verilator)
lspci, litepcie.ko,                                              (the same host as                 MAC, DLL, TL, SOC + firmware,
ep-link-test                                                      our top-level bench)              Burst PIO, DMA, MSI
```

- A guest load or store becomes an MRd or MWr from the BFM's RC. Our DMA reads and writes guest RAM. Our MSI raises an interrupt in the guest.
- The BFM's spec checker watches the whole run, as in our [top-level bench](5.sim/README.md#the-host-openpcies-artix-7-rc-model).
- The build is the full one: `make prepare` turns on `PLUS_EDUBOS5`, `PLUS_BAR2_BURSTPIO` and `PLUS_DMA` in the copy it builds.

<table>
  <tr><th>It gives us</th><th>It does not give</th></tr>
  <tr><td>Linux drivers on our RTL: LitePCIe's <code>litepcie.ko</code> and <code>litepcie_util</code>, our <a href="6.test/README.md">ep-link-test</a></td><td>Speed. Timing is simulated; QEMU's wall clock is not hardware speed. Our numbers come from the <a href="6.test/README.md#performance">BFM host profiles and the board</a></td></tr>
  <tr><td>Driver work without a card or an FPGA build</td><td>The PHY: the run starts at the PIPE</td></tr>
  <tr><td>A CI run of the whole chain, from <code>lspci</code> to DMA with MSI</td><td>Our config space as is: the guest sees card_vfu's header and capabilities (IDs, class, BAR sizes are ours). No FLR or hot reset</td></tr>
</table>

The last full run passed 24 of 24 checks. `lspci` finds `1397:cc00`. ep-link-test passes on BAR0 and BAR2. `dma_test` moves 12001 buffers both ways with 0 errors and 758 MSIs. The spec checker reports 0 violations.

<div align="center">
  <img alt="Console of the QEMU guest: lspci -vvv shows our EP as 1397:cc00 with BAR0 and BAR2 of 64 KB, PM, MSI and PCI Express capabilities, Gen1 x1" src="0.doc/5.sim/qemu-chili-lspci.png" width="80%">
  <img alt="Console of the QEMU guest: litepcie_util dma_test ends with 12001 RX buffers and 0 errors, the doorbell and Bus Master Enable tests pass, and /proc/interrupts counts 758 MSIs for litepcie" src="0.doc/5.sim/qemu-chili-dma-msi.png" width="80%">
</div>

To run it (Linux, no root; about 15 min for the full run under TCG (Tiny Code Generators), QEMU's software CPU emulation, used when KVM is not available):

```sh
git clone https://github.com/intergalaktik/qemu-PCIe-AI && cd qemu-PCIe-AI
./deps.sh                                             # QEMU 11, libvfio-user, the Debian 13 guest image
make -C rtl/chili prepare CHILI=<a copy of this repo> # edits top_pkg.sv: use a scratch copy
make -C rtl/chili CHILI=<a copy of this repo>
python3 tools/run_backend.py --backend chili --msi    # seconds: no QEMU, simulated time
./emu.sh --backend chili --demo                       # the guest runs it all; log in as root to try your own driver
./e2e_qemu.sh OUT --backend chili                     # the same, with a PASS/FAIL verdict
```

On Ubuntu, take two steps from our workflow: the guest's kernel headers from Debian, and `ep-link-test` linked with `-lm`.

Our CI runs it in [qemu.yml](.github/workflows/qemu.yml). Every push or pull request that touches the RTL, firmware, bench or build runs `run_backend.py` (about 5 min, 15 with a cold Verilator cache). Every Sunday, or by hand, it runs the full QEMU chain too (about 20-45 min). qemu-PCIe-AI is fetched at a pinned commit at run time; its GPL-3.0+ parts are never kept here.

--------------------

# Project Workflow

<div align="center">
 <img alt="Build flow, step by step: 1 CSR and 2 firmware (only with PLUS_EDUBOS5); 3 checks: lint, CDC, format, LEQ, LintCrux; 4 simulation with openPCIE_BFM, openSERDES_BFM and openPCIE, 4b QEMU with a Linux guest and real drivers; 5 build: Yosys, nextpnr, gmpack; 6 lab: interoperability and performance tests of the ULX5M-M2, ULX5-PCIe-1x and ULX5M-GS cards with an RPi5/CM5, a Linux PC and an Artix-7 Root Complex, direct and through an ASM1184e switch" src="0.doc/4.build/build-flow2.drawio.png" width="100%">
</div>

See [4.build/README.md](4.build/README.md)

### Build options: size and utilization

Six options in [`top_pkg`](2.rtl/top_pkg.sv) pick the build. **The default has none**: it is the smallest, with BAR0 already at hardware speed.

| Option | What it adds | Default |
|---|---|---|
| `PLUS_EDUBOS5` | the CPU and its firmware answer BAR0; without it, `hw_pio` and `msi_doorbell` do, in hardware | 0 |
| `PLUS_BAR2_BURSTPIO` | BAR2, Burst PIO in hardware | 0 |
| `PLUS_DMA` | LitePCIe's DMA | 0 |
| `PLUS_DMA_ADDR64` | 64-bit host addresses for the DMA, for hosts with RAM above 4 GB, such as a Raspberry Pi CM5 ([the cost](2.rtl/8.dma/README.md#64-bit-addresses)) | 0 |
| `PLUS_DMA_TEST` | the [DMA test](6.test/README.md#dma-test-plus_dma_test): a picture generator and checker on the DMA, with `PLUS_DMA` ([the cost](2.rtl/8.dma/test/README.md#size)) | 0 |
| `PLUS_DMA_SPI` | the DMA loopback's data out on the JTAG pins as SPI ([`dma_spi_tap`](2.rtl/8.dma/test/README.md#dma_spi_tap-the-loopbacks-data-on-the-jtag-pins)), for the [demos between two PCs](6.test/2.a7rc-tests/README.md#demos), with `PLUS_DMA`. No JTAG then until the next power-up | 0 |

A `hw_pio` can also hand the rest of its BAR to user logic on soc_if, and BAR1 can have one too (`PLUS_BAR1_PIO`): [the options](2.rtl/5.tlp/README.md#hw_pio-pio-in-hardware).

**Size and speed** on the CCGM1A1 (40,960 `CPE_LT` and `CPE_FF`, 64 `RAM_HALF`). The full build (CPU, BAR2, DMA with 32-bit addresses) takes **20,461 `CPE_LT` (50%)** and **6,103 `CPE_FF`**, and runs PCLK at **36.2 MHz**, the mean of seeds 1-5 (32.7 to 38.0), all above the 31.25 MHz target.

**Room for your logic.** What each option costs on the base camera build (`PLUS_DMA` only, no CPU: 17,128 `CPE_LT`, 18 `RAM_HALF`), so what turning it off frees:

<table>
<tr><th><sub>Option</sub></th><th><sub><code>CPE_LT</code></sub></th><th><sub><code>RAM_HALF</code></sub></th><th><sub>Without it</sub></th></tr>
<tr><td><sub>DMA test (<code>PLUS_DMA_TEST</code>)</sub></td><td align="right"><sub>15,055</sub></td><td align="right"><sub>4</sub></td><td><sub>nothing lost: build it only for ceiling runs</sub></td></tr>
<tr><td><sub>BAR2 Burst PIO (<code>PLUS_BAR2_BURSTPIO</code>)</sub></td><td align="right"><sub>1,337</sub></td><td align="right"><sub>2</sub></td><td><sub>no Burst PIO; a camera uses the DMA</sub></td></tr>
<tr><td><sub>CPU (<code>PLUS_EDUBOS5</code>)</sub></td><td align="right"><sub>1,883</sub></td><td align="right"><sub>8</sub></td><td><sub>no firmware; <code>hw_pio</code> answers the host</sub></td></tr>
<tr><td><sub>BAR0's 4 KB RAM (<code>BAR0_RAM_KB</code> 0)</sub></td><td align="right"><sub>364</sub></td><td align="right"><sub>2</sub></td><td><sub>your logic answers BAR0</sub></td></tr>
<tr><td><sub>DMA read slots 4 instead of 8 (<code>DMA_TAGS</code>)</sub></td><td align="right"><sub>973</sub></td><td align="right"><sub>0</sub></td><td><sub>at MRRS 256, both ways at once, host to EP falls from 218 to 165 MB/s</sub></td></tr>
</table>

Smaller FIFOs, tables or retry buffer free no RAM: a 64-bit queue takes a whole block at any depth. Every block and option: [Core budget](4.build/README.md#core-budget).

- **DMA64:** its descriptors are 80 bits wide (60-bit addresses), so each table still fits one `CC_FIFO_40K`.
- **DMA test:** what it adds: [8.dma/test](2.rtl/8.dma/test/README.md#size).

2026-12-23, [`run-synth.sh`, `run-pnr.sh`](4.build/README.md#utilization), Yosys 0.72+25 (`6655329b`), nextpnr-himbaechel 0.11.1-186 (`276a2f50`), `speed` mode, ULX5M-M2 pins. Speed per way in: [Performance Metrics](6.test/README.md#performance).

--------------------

# Lab Bringup, Debug, Validation

## Setup

### Hosts

We test against four hosts, in this order:

1. **Raspberry Pi:** a CM5, with the ULX5-PCIe-1x card on its common REFCLK. Done: PIO and DMA, and its line errors fixed ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).
2. **Linux PC:** enumeration, PIO and DMA. Next.
3. **Artix-7, Direct:** the ULX5M-M2 card in an M.2 slot of the [openPCIE backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb) ([more info](https://www.chili-chips.xyz/openpcie-backplane-put-your-fpga-in-control)), with the [openPCIE](https://github.com/chili-chips/openPCIE) Artix-7 as RC. Done: link up, enumeration, PIO, Burst PIO and DMA, [in one command](6.test/2.a7rc-tests/README.md).
4. **Artix-7, Behind Switch:** the same, through the backplane's PCIE switch.

> Why both Artix-7 topologies? The EP learns its bus and device number from the Type 0 configuration writes. It must return them in the Completer ID of every Completion. Direct, the bus number is often 1; behind the switch it is higher. A TL that hard-codes it passes Direct and fails Behind Switch.

### Jigs

The cards: [1.pcb](1.pcb/README.md). The lab test from the host, what it measures and how: [6.test](6.test/README.md).

<div align="center">
  <img alt="The lab jig, 2026-11-24: a Raspberry Pi CM5 IO board with the ULX5M-M2 card in its M.2 slot, a Raspberry Pi Pico as the JTAG probe" width="49%" src="0.doc/1.pcb/test-results/serdes-test-jig---2026-11-24.jpg">
  <img alt="The lab jig, 2026-12-01: the ECP5 on the baseboard, the GateMate on the PCIE card" width="49%" src="0.doc/1.pcb/test-results/serdes-test-jig--2026-12-01--ECP5-on-Baseboard--GateMate-on-PCIE.jpg">
  <br><em>The lab jigs: the ULX5M-M2 card on a CM5 IO board, 2026-11-24 (left); the ECP5 on the baseboard and the GateMate on the PCIE card, 2026-12-01 (right)</em>
</div>

<div align="center">
  <a href="https://www.canva.com/design/DAHXSTcjxEc/odZj_VbgU20EEeZ1zuJlJA/watch?utm_content=DAHXSTcjxEc&utm_campaign=designshare&utm_medium=link2&utm_source=uniquelinks&utlId=h8306e0024f" target="_blank" rel="noopener"><img width="70%" alt="openPCIE backplane intro video (click to watch)" src="0.doc/artwork/openPCIE-backplane.png"></a>
</div>

<div align="center">
  <img width="70%" alt="openPCIE's Artix-7 root complex board with the ULX5M-M2 card in its M.2 slot, a Xilinx Platform Cable USB and a Raspberry Pi Pico as JTAG probes" src="0.doc/1.pcb/A7RC-with-ULX5M-M2.png">
  <br><em>The interop jig: openPCIE's Artix-7 root complex (A7RC) with the ULX5M-M2 card in its M.2 slot. PIO and DMA work both ways: <a href="6.test/README.md#interoperability-with-artix7-rc">6.test</a></em>
</div>

How the lab loads and qualifies a bitstream, and the board campaign of 2026-12-10: [6.test](6.test/README.md#how-the-lab-loads-and-qualifies-a-bitstream). Loading alone: [4.build](4.build/README.md#load-the-bitstream).

<div align="center">
  <img width="90%" alt="The demo setup: the first PC drives openPCIE's Artix-7 RC (Acorn CLE-215+) over a Xilinx Platform Cable USB and fCAPZ's EIO; the RC's CPU, eduBOS5, makes the picture in its host memory; our GateMate endpoint on the ULX5M-M2 fetches it by DMA over PCIe Gen1 x1 in the openPCIE backplane, the only path between the two; a Raspberry Pi Pico reads it out of the GateMate's JTAG pins as SPI, and the second PC shows it" src="0.doc/6.test/a7rc-demos.drawio.png">
  <br><em>The interop jig at work: a picture from one PC to another, over PCIe only. More: <a href="6.test/2.a7rc-tests/README.md#interoperability-test">the interoperability test</a> and <a href="6.test/2.a7rc-tests/README.md#demos">the demos</a></em>
</div>

### References

- [openCologne-PCIe-linux-pio-tools](https://github.com/fractaslabs/openCologne-PCIe-linux-pio-tools) (Milan Mitch Jelicanin / [Fractas Labs](https://www.fractas.com)): `blink.py`, a first PIO check from a Linux host, tested on a Linux PC and a Raspberry Pi: finds the card in sysfs, maps BAR0 through `resource0`, writes and reads back one word
- More, for the lab test: [6.test](6.test/README.md#references)

## 🎁 AER and link counters

🎁 **bonus** ([Bonus Features](#bonus-features)). Two views of the EP's errors, both readable from the host:

<table>
<tr><th><sub>What</sub></th><th><sub>Where</sub></th><th><sub>It tells</sub></th><th><sub>The host sees it</sub></th></tr>
<tr><td><sub><a href="6.test/README.md#aer">AER</a></sub></td><td><sub>extended capability at <code>100h</code></sub></td><td><sub><b>which</b> errors: a sticky status bit per error (Receiver Error, Bad TLP, Bad DLLP, replays, Poisoned TLP, UR, Malformed, ...), and the first one</sub></td><td><sub><code>lspci -vvv</code>: <code>UESta</code>, <code>CESta</code>; the AER driver's <code>aer_dev_correctable</code>, <code>aer_dev_nonfatal</code>, <code>aer_dev_fatal</code> in sysfs; the <code>ERR_*</code> Messages, logged in <code>dmesg</code></sub></td></tr>
<tr><td><sub><a href="6.test/README.md#the-a0h-register-block">Link counters</a></sub></td><td><sub>Vendor-Specific Capability at <code>A0h</code></sub></td><td><sub><b>how often</b>: five 16-bit counters, Code, Nak RX, Recovery, Replay timeout, Link down</sub></td><td><sub><code>sudo ep-link-test -c</code>, or <code>setpci -s &lt;BDF&gt; CAP_VNDR+4.L CAP_VNDR+8.L CAP_VNDR+C.L</code></sub></td></tr>
</table>

Both survive a link down; only PERST# clears them. The counters wrap and keep no time window: for a rate over 60 s, the host reads them every 60 s and subtracts, mod 2^16. The layout, the board test procedure and what a clean link reads: [6.test](6.test/README.md#link-counters).

## 🎁 DMA testing: Video over our PCIE. Perf is limited by RPi

https://github.com/user-attachments/assets/0b3a61e7-79f8-4700-b701-1464db311722

<div align="center"><em>Video DMA over our PCIE, 2026-12-17: 1080p camera video, EP to host by DMA, 148 MB/s, 0 errors</em></div>

A camera's 1920×1080 video (YUYV, through an ISP) goes from the card to the host by DMA (EP to host), Gen1 x1. The host's overlay, 13 minutes in:

- **148 MB/s,** 35 frames a second, 117.75 GB moved.
- **0 errors:** CRC 0, sequence gaps 0, buffers lost 0, frames dropped 0, 28,312 frames checked.

> **The camera and the Raspberry Pi set this rate, not our core.** 1080p YUYV at 35 frames a second is 145 MB/s, all the camera sends. Our DMA writer does 215 MB/s toward the host in simulation, and 219.1 MB/s on this board (below).

### Rates

<div align="center">
  <img alt="DMA throughput measured on the board, 2026-12-21: the ulx5-PCIe-1x card (GateMate, openCologne-PCIE, Gen1 x1, MPS 256, MRRS 512) in a Raspberry Pi CM5 IO board. EP to host with the PLUS_DMA_TEST frame generator: 219.1 MB/s, 0 errors, 3 loads of 60 s. Host to EP: 224.3 MB/s for 60 s, 224.0 MB/s for 30 min with 0 link errors. Both ways for 31 min: 216.6 MB/s host to EP, 0 errors on 2,619,216 buffers. Error injection: the checker caught 14 of 14. Camera with a mask plane: 193.1 MB/s, 32,463 of 32,463 frames clean in 30 min. Camera with the analysis on the card: 216.7 MB/s, 3 x 30 min, 0 frames cut or dropped, the card's analysis equal to the host's on 97,389 frames; the CM5's CPU load fell from 28.7 to 23.5 of 400 %" width="85%" src="0.doc/1.pcb/test-results/Intergalaktik---2026-12-21/DMA-throughput-2026-12-21.png">
  <br><em>DMA on the board, 2026-12-21 (Intergalaktik): up to 224 MB/s host to EP and 219 MB/s EP to host, 0 errors; the camera with the analysis moved to the card at 216.7 MB/s</em>
</div>

What the rows mean:

- **Ceiling:** a test pattern made on the card (`PLUS_DMA_TEST`) instead of the camera, so only the link, our core and the host set the rate. Gen1 x1 moves 250 MB/s raw; packet headers and acknowledgements take the rest.
- **Error injection:** the test corrupts data on purpose, to prove the checker would see a real error: "0 errors" means something only if a planted one is caught.
- **Analysis on the card:** the FPGA computes each frame's statistics on the way and sends them with the frame, so the host's CPU does less.

**The board matches our model of this host.** Behind [`RC_HOST=cm5_rpi`](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#cm5_rpi-against-the-board), simulation gives 215.0 MB/s EP to host and 223.1 host to EP; the board 219.1 and 224.3, within 2 %. Host to EP is as fast as our core with no host in the way ([Performance](6.test/README.md#performance)). The CM5 answers each 512-byte read with two full 256-byte Completions, counted on the card (2026-12-24), as the model does: with 64-byte ones (its RCB) host to EP would stop near 178 MB/s. Both ways at once, the board moves 206.0 MB/s EP to host and 216.9 host to EP (the RTL before the 8 read slots; its simulation: 204.0 and 211.0).

**A night on the board (2026-12-24):** the camera at 4056 x 3040, 17.3 frames a second, for 10.2 hours: 7.86 TB at 213.8 MB/s, 0 PCIe data errors (bit error rate below 4.8e-14). The test pattern at its ceiling, 219.2 MB/s for 30 minutes: 394.5 GB, every word checked, 0 errors. The link went through Recovery 13 times on its own and lost nothing; we are looking into why ([#77](https://github.com/chili-chips/openCologne-PCIE/issues/77)).

--------------------
# 🎁 Performance Metrics

Throughput and latency of each way in (Firmware PIO, Burst PIO, DMA), with no host limit, behind host models and on the board: [6.test, Performance](6.test/README.md#performance).

--------------------

# 🎁 LiteX integration

<div align="center">
  <a href="https://github.com/enjoy-digital/litex"><img width="25%" alt="LiteX logo" src="0.doc/artwork/LiteX.logo.png"></a>
</div>

Our core is LitePCIe for GateMate: LiteX gets PCIE on GateMate with no LitePCIe endpoint or DMA of its own. LitePCIe's DMA already lives in the core (`PLUS_DMA`), so its Linux driver and tools work unchanged; they have run on a Raspberry Pi CM5. A thin gasket, [`litepcie_gatemate.py`](7.litex/litepcie_gatemate.py), puts the core in a LiteX SoC: the DMA's streams cross to `sys`, and every `top_pkg` setting is a LiteX option.

Where it stands and what comes next: [7.litex/README.md](7.litex/README.md).

--------------------

# Project Status

✅ done, 🟠 in progress, ⬜ to do, 🔭 Phase 2 (a future project). 🎁 **bonus** ([Bonus Features](#bonus-features)).

- ✅ Procure Test equipment, test fixtures, dev boards and accessories

- ✅ Create docs and diagrams that are easy to follow and comprehend
>- ✅ PIPE
>- ✅ RTL DLL and TL
>- ✅ SW
>- ✅ TB, Sim, VIP

- ✅ Design, debug and manufacture two flavors of EP cards
> High speed needs two iterations:
>- ✅ M.2  **RevA**
>- ✅ "Slot" RevA: ULX5-PCIe-1x

>- ✅ M.2  **RevB**
>- ✅ "Slot" RevB: REFCLK routed to the SerDes ([#36](https://github.com/chili-chips/openCologne-PCIE/issues/36)), `BOARD=pcie`

- ✅ Develop opensource PHY with PIPE interface for GateMate SerDes
>- ✅ x1, **Gen1**
>- 🔭 x1, Gen2: Phase 2; the SerDes struggles at 5 Gbps

- ✅ Develop opensource RTL for PCIE EP **DLL function**, with PIPE interface
- ✅ Develop opensource RTL for PCIE EP **TL function**

- ✅ Create comprehensive co-sim testbench: [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM) and [openSERDES_BFM](https://github.com/chili-chips/openSERDES_BFM), with a protocol checker ([Simulation Architecture](#simulation-architecture))

- 🟠 Develop opensource PCIE EP Demo/Example for PIO access
> - 🟠 Software driver and TestApp: host tests in [6.test](6.test/README.md)
> - 🟠 Debug and bringup:
>   1. ✅ Raspberry Pi CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))
>   2. 🟠 Linux PC
>   3. ✅ openPCIE's RC: Direct, then behind the switch
> - ✅ Line errors on the CM5: our TX went to electrical idle before the EIOS was out (fixed in `0919ae0`). The rest went away with a PLL calibration floor of 64: 35 of 35 loads clean ([1.phy](2.rtl/1.phy/README.md); [#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))

- 🎁 ✅ [Burst PIO](2.rtl/README.md#burst-pio-bar2-in-hardware): BAR2 in hardware, up to 256 bytes a TLP
> - ✅ Simulation: block bench and co-simulation
> - ✅ Board test on a Raspberry Pi CM5: BAR2 64-bit prefetchable, `resource2_wc` from user space ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))
> - ✅ Board test with openPCIE's RC: 13.56 MB/s writing, 5.15 reading ([6.test](6.test/README.md#with-openpcies-rc))

- 🎁 ✅ [DMA](2.rtl/8.dma/README.md), LitePCIe-compatible: its Linux driver and `dma_test` run unchanged
> - 🎁 ✅ MSI; Bus Master Enable; 🎁 MPS and MRRS to the core
> - ✅ Tags and Completion reassembly
> - ✅ Reader, Writer, descriptor tables, LitePCIe registers in BAR0
> - ✅ Co-simulation: a model of LitePCIe's driver and `dma_test`, end to end
> - ✅ Timing closure with the DMA in
> - 🎁 ✅ Max_Payload_Size 256
> - 🎁 ✅ DLL retry buffer for several TLPs ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)): EP → host 3 times faster
> - ✅ Board test with LitePCIe's driver: Raspberry Pi CM5, 32-bit DMA window ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))
> - ✅ Board test of `PLUS_DMA_ADDR64` on the CM5 without the 32-bit overlay: 4 of 4 loads, `dma_test` 0 errors; LitePCIe's driver needs a [one-line fix](2.rtl/8.dma/README.md#64-bit-addresses)

- 🎁 ✅ [SPI access port for PCIE DMA](2.rtl/8.dma/test/README.md#dma_spi_tap-the-loopbacks-data-on-the-jtag-pins) (`PLUS_DMA_SPI`): what the host sends by DMA, read out over SPI on the card's JTAG pins, with no word lost
> - ✅ Simulation: block bench `tb_dma_spi_tap`
> - ✅ Board test with openPCIE's RC: a picture, a game and a drawing page from one PC to another ([demos](6.test/2.a7rc-tests/README.md#demos))

- ✅ Implement it all in GateMate, pushing through PNR and timing closure
> - ✅ Work with nextpnr/ProjectPeppercorn developers to identify and resolve issues

- 🎁 ✅ Artix-7 compatibility: the TRN user interface and `trn_compat` ([details](2.rtl/README.md#compatibility-goal-an-artix-7-endpoint-in-open-source))

- 🎁 ✅ Robust error handling: no data lost at a bit error rate of 3.6e-9 on a board ([board campaign](6.test/README.md#board-campaign-2026-12-10)); [AER and link counters](#-aer-and-link-counters)

- 🎁 ✅ Port to LiteX: LitePCIe for GateMate, our core with a thin gasket; part 1 merged ([PR #73](https://github.com/chili-chips/openCologne-PCIE/pull/73)); [status](7.litex/README.md)

- ⬜ Present project challenges and achievements at (minimum) two trade fairs or conferences ([Community Outreach](#community-outreach))

--------------------

### Acknowledgements

We are thankful to **NLnet Foundation** for unreserved sponsorship of this development activity.

<div align="center">
   <a href="https://nlnet.nl/project/OpenCologne-PCIe"><img width="30%" alt="NLnet logo" src="0.doc/artwork/NLnet-logo.png"></a>
   <a href="https://nlnet.nl/core"><img width="15%" alt="NGI Zero, Next Gen Internet" src="0.doc/artwork/NGI0-logo.png"></a>
</div>

This project was funded through the NGI0 Commons Fund, a fund established by NLnet with financial support from the European Commission's Next Generation Internet programme, under the aegis of DG Communications Networks, Content and Technology under grant agreement No 101135429. Additional funding is made available by the Swiss State Secretariat for Education, Research and Innovation (SERI).


### Partners and Contributors

<div align="center">
  <a href="https://intergalaktik.eu"><img width="50%" alt="Intergalaktik logo" src="0.doc/artwork/Intergalaktik.logo.png"></a>
  <a href="https://radiona.org"><img width="20%" alt="Radiona logo" src="0.doc/artwork/Radiona.logo.png"></a>
  <a href="https://www.fractas.com"><img width="20%" alt="Fractas logo" src="0.doc/artwork/Fractas.logo.png"></a>
</div>

<div align="center">
  <a href="https://colognechip.com"><img width="45%" alt="Cologne Chip logo" src="0.doc/artwork/Cologne-Chip.logo.png"></a>
  <a href="https://colognechip.com/programmable-logic/gatemate"><img width="20%" alt="GateMate FPGA logo" src="0.doc/artwork/GateMate.png"></a>
</div>

**wyvernSemi**'s wisdom and contribution meant a world of difference -- Thank you, we are honored to have had you on the project!

<div align="center">
  <a href="https://github.com/wyvernSemi"><img width="15%" alt="wyvernSemi logo" src="0.doc/artwork/wyvernSemi-logo-rounded.png"></a>
</div>

<div align="center">
  <a href="https://github.com/chili-chips/openPCIE"><img width="15%" alt="openPCIE project logo" src="0.doc/artwork/pcie2rootc.hex.png"></a>
  <a href="https://www.envox.eu"><img width="25%" alt="EEZ / Envox logo: openPCIE backplane" src="0.doc/artwork/EEZ-web-logo.png"></a>
</div>

**KiCad** turns an electrical idea into a board. **PrjPeppercorn**, with **Yosys** at its core, turns RTL into an FPGA bitfile. **PeakRDL** turns our SystemRDL file into CSR RTL, headers and register docs. **WaveCrux** makes waveforms readable. **QEMU** runs real Linux drivers on our RTL. **cocotb** runs a second Root Complex model, in Python, on our TL. **fpgacapZero** will be our on-chip logic analyzer, over UART first, then SPI. And that's not all: thank you all for these wonderful open-source tools.

<div align="center">
   <a href="https://oshwa.org"><img width="20%" alt="Open Source Hardware Association logo" src="0.doc/artwork/oshw-logo-filled-black.png"></a>
   <a href="https://www.kicad.org"><img width="25%" alt="KiCad logo" src="0.doc/artwork/kicad_logo.png"></a>
   <a href="https://www.openems.de"><img width="15%" alt="openEMS logo" src="0.doc/artwork/openEMS.logo.short.noBG.png"></a>
</div>


<div align="center">
  <a href="https://wavecrux.app"><img width="30%" alt="WaveCrux logo" src="0.doc/artwork/WaveCrux.logo.png"></a>
  <a href="https://github.com/steveicarus/iverilog"><img width="20%" alt="Icarus Verilog logo" src="0.doc/artwork/Icarus-Verilog.logo.png"></a>
  <a href="https://www.veripool.org/verilator"><img width="20%" alt="Verilator logo" src="0.doc/artwork/Verilator.logo.png"></a>
  <a href="https://que.no/janushdl/"><img width="20%" alt="JanusHDL logo" src="0.doc/artwork/JanusHDL.logo.png"></a>
  <a href="https://www.cocotb.org"><img width="15%" alt="cocotb logo" src="0.doc/artwork/cocotb.logo.png"></a>
  <a href="https://github.com/lcapossio/fpgacapZero"><img width="12%" alt="fpgacapZero logo" src="0.doc/artwork/fcapz.logo.png"></a>
  <a href="https://github.com/yosyshq"><img width="20%" alt="Yosys logo" src="0.doc/artwork/Yosys.logo.png"></a>
  <a href="https://github.com/YosysHQ/prjpeppercorn"><img width="20%" alt="prjpeppercorn logo: nextpnr for GateMate" src="0.doc/artwork/prjpeppercorn.logo.png"></a>
  <a href="https://wiki.qemu.org/Main_Page"><img width="20%" alt="QEMU logo" src="0.doc/artwork/QEMU.logo.png"></a>
</div>

<div align="center">
  <a href="https://github.com/MikePopoloski/slang"><img width="25%" alt="MikePopoloski slang logo" src="0.doc/artwork/slang.logo.png"></a>
  <a href="https://www.chipsalliance.org/projects"><img width="15%" alt="Chips Alliance SV Tools logo" src="0.doc/artwork/ChipsAlliance-SV-Tools.logo.png"></a>
  <a href="https://github.com/chipsalliance/verible"><img width="25%" alt="Verible logo" src="0.doc/artwork/Verible.logo.png"></a>
  <a href="https://peakrdl.readthedocs.io"><img width="14%" alt="PeakRDL logo" src="0.doc/artwork/PeakRDL.logo.png"></a>
  <a href="https://www.drawio.com"><img width="25%" alt="draw.io logo" src="0.doc/artwork/drawio.logo.png"></a>
  <a href="https://github.com/trabucayre/openFPGALoader"><img width="20%" alt="openFPGALoader logo" src="0.doc/artwork/openFPGAloader.logo.png"></a>
  <a href="https://github.com/chili-chips/eduBOS5"><img width="17%" alt="eduBOS5 logo" src="0.doc/artwork/eduBOS5.logo.png"></a>
  <a href="https://riscv.org"><img width="12%" alt="RISC-V logo" src="0.doc/artwork/RISC-V-logo.svg"></a>
  <a href="https://github.com/enjoy-digital/litex"><img width="10%" alt="LiteX logo" src="0.doc/artwork/LiteX.logo.png"></a>
  <a href="https://www.ngscopeclient.org"><img width="20%" alt="ngscopeclient logo" src="0.doc/artwork/ngscopeclient.logo.png"></a>
</div>

--------------------

### Community Outreach

A project nobody knows about is not finished. So we post, present and go to conferences.

**Spotlight:** WaveCrux's first testimonial is ours. Martin Fink, Founder & CEO of Ferrite Engineering, [on LinkedIn, 2026-10-20](https://www.linkedin.com/posts/martin-robert-fink_fpga-pcie-opensource-share-7518323891514216448-T9rT): *"WaveCrux was great to work with. We asked for PCIe decoders, and within days we could read our simulation at the PIPE, Data Link and Transaction layers."* The decoders are open source, for everyone.

<div align="center">
  <a href="https://www.linkedin.com/posts/martin-robert-fink_fpga-pcie-opensource-share-7518323891514216448-T9rT"><img width="60%" alt="Martin Fink's LinkedIn post: WaveCrux's first testimonial, from the Chili.CHIPS team behind openPCIE and openCologne-PCIE" src="0.doc/artwork/wavecrux-testimonial.linkedin.png"></a>
</div>

A sampler of relevant posts:
- [2026-12-24, LinkedIn (ULX5M-GS)](https://lnkd.in/p/gmUDgDzZ)
- [2026-11-19, LinkedIn (Space Tech Expo)](https://lnkd.in/p/gEWy4Gix)
- [2026-11-04, LinkedIn (JanusHDL)](https://lnkd.in/p/geXDYbsq)
- [2026-10-17, LinkedIn (WaveCrux)](https://www.linkedin.com/posts/chili-chips_having-too-much-fun-cracking-ones-and-zeros-activity-7517129808020074496-Rmev?utm_source=share&utm_medium=member_desktop&rcm=ACoAAAJv-TcBSi_5ff0VNMrInrT-xg44YF3jnyU)
- [2026-09-17, LinkedIn (Tiny Tapeout)](https://www.linkedin.com/feed/update/urn:li:activity:7505843991876370432?commentUrn=urn%3Ali%3Acomment%3A%28activity%3A7505843991876370432%2C7505869378253578240%29&replyUrn=urn%3Ali%3Acomment%3A%28activity%3A7505843991876370432%2C7505896426162274304%29&dashCommentUrn=urn%3Ali%3Afsd_comment%3A%287505869378253578240%2Curn%3Ali%3Aactivity%3A7505843991876370432%29&dashReplyUrn=urn%3Ali%3Afsd_comment%3A%287505896426162274304%2Curn%3Ali%3Aactivity%3A7505843991876370432%29)
- [2026-06-23, LinkedIn (FPGA vendors)](https://www.linkedin.com/posts/andrew-e-wilson_its-fun-bringing-all-the-fpga-vendors-together-share-7475267075234607104-j50-)
- [2026-06-12, LinkedIn (FDF26)](https://www.linkedin.com/feed/update/urn:li:activity:7471157152074694656?commentUrn=urn%3Ali%3Acomment%3A%28activity%3A7471157152074694656%2C7471308573994557441%29&dashCommentUrn=urn%3Ali%3Afsd_comment%3A%287471308573994557441%2Curn%3Ali%3Aactivity%3A7471157152074694656%29)
- [2025-11-20, LinkedIn (Namaste FPGA)](https://www.linkedin.com/feed/update/urn:li:activity:7394569666557366272?commentUrn=urn%3Ali%3Acomment%3A%28activity%3A7394569666557366272%2C7397466385519448064%29&dashCommentUrn=urn%3Ali%3Afsd_comment%3A%287397466385519448064%2Curn%3Ali%3Aactivity%3A7394569666557366272%29)
- [2025-10-02, LinkedIn (announcement)](https://www.linkedin.com/feed/update/urn:li:activity:7379769413421559808)
- [2025-08-25, LinkedIn (pcievhost)](https://www.linkedin.com/feed/update/urn:li:ugcPost:7362742908170473473?commentUrn=urn%3Ali%3Acomment%3A%28ugcPost%3A7362742908170473473%2C7363111076936232962%29&dashCommentUrn=urn%3Ali%3Afsd_comment%3A%287363111076936232962%2Curn%3Ali%3AugcPost%3A7362742908170473473%29)

**Contributions upstream:** issues, ideas, offers and test cases, open and closed. Thanks to the maintainers who took them up. Each open one has a tracker in our [issues](https://github.com/chili-chips/openCologne-PCIE/issues).

<table>
<tr><th><sub>Tool</sub></th><th><sub>Contribution</sub></th><th><sub>What</sub></th><th><sub>State</sub></th></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/1909">nextpnr#1909</a></sub></td><td><sub>report utilization per hierarchy level</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/1910">nextpnr#1910</a></sub></td><td><sub>GateMate: multicycle paths, with pin-level <code>-to</code></sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/1953">nextpnr#1953</a></sub></td><td><sub>timing report: the N worst paths per clock, not only one (<a href="4.build/README.md#routing-not-logic">routing</a>)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/1942">nextpnr#1942</a></sub></td><td><sub>router2 diverges: overuse falls, then rises (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/28">#28</a>)</sub></td><td><sub>closed: fixed by <a href="https://github.com/YosysHQ/nextpnr/pull/1943">nextpnr#1943</a>, OSS CAD Suite 2026-11-26</sub></td></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/1732">nextpnr#1732</a> (comment)</sub></td><td><sub>router2 never clears one overused wire: two nets take it in turns</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>prjpeppercorn-test-cases</sub></td><td><sub><a href="https://github.com/YosysHQ/prjpeppercorn-test-cases/issues/12">#12</a></sub></td><td><sub>offer: this design as a test case for their regression and QA runs</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>prjpeppercorn</sub></td><td><sub><a href="https://github.com/YosysHQ/prjpeppercorn/issues/42">prjpeppercorn#42</a></sub></td><td><sub>expose nextpnr's <code>timing_opt</code> pass on GateMate (<code>-o timing-opt</code>), as openXC7 does for Xilinx (<a href="4.build/README.md#timing-closure-difficulties">timing closure</a>)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/1954">nextpnr#1954</a></sub></td><td><sub>a post-route critical-path pass for himbaechel, GateMate included</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/1968">nextpnr#1968</a></sub></td><td><sub>placement-aware register and logic replication, to replace our hand-made copies (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/38">#38</a>)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/2015">nextpnr#2015</a></sub></td><td><sub>static placer hangs in "Strict legalising" when 20K RAM halves take every block RAM; a 40K block finds no place (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/68">#68</a>)</sub></td><td><sub>closed 2026-12-18</sub></td></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/2030">nextpnr#2030</a></sub></td><td><sub>no per-cell location on GateMate: a flop cannot be pinned at its CC_SERDES port; floorplanning only by scope, so a module just for the constraint; a tight box: see <a href="https://github.com/YosysHQ/nextpnr/issues/2033">nextpnr#2033</a> (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/74">#74</a>)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/2033">nextpnr#2033</a></sub></td><td><sub>a floorplan box too small for its cells: 13-27 min in "Strict legalising", then a utilisation error (49 % used) on master; hangs on OSS CAD Suite 2026-12-17; we use the larger box (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/75">#75</a>)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>nextpnr</sub></td><td><sub><a href="https://github.com/YosysHQ/nextpnr/issues/2034">nextpnr#2034</a></sub></td><td><sub>two CC_USR_RSTN (the chip has one) abort the packer with "entry == nullptr" instead of an error; found in a LiteX SoC beside <code>pcie_litex_top</code>, which uses the one; the SoC's CRG must not add one (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/76">#76</a>)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>Yosys</sub></td><td><sub><a href="https://github.com/YosysHQ/yosys/issues/6587">yosys#6587</a></sub></td><td><sub>register and logic replication by fanout, <code>max_fanout</code> (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/38">#38</a>)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>prjpeppercorn</sub></td><td><sub><a href="https://github.com/YosysHQ/prjpeppercorn/issues/43">prjpeppercorn#43</a></sub></td><td><sub>no CC_SERDES port timing, so a timing PASS does not cover the SerDes ports (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/35">#35</a>, TX_NEG workaround); same gap in <a href="https://github.com/YosysHQ/nextpnr/issues/1882">nextpnr#1882</a></sub></td><td><sub>open: Cologne Chip will add the timings</sub></td></tr>
<tr><td><sub>Yosys</sub></td><td><sub><a href="https://github.com/YosysHQ/yosys/issues/6500">yosys#6500</a></sub></td><td><sub><code>read_slang --best-effort-hierarchy</code>: a modport output the module never assigns (per-block build)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>Yosys</sub></td><td><sub><a href="https://github.com/YosysHQ/yosys/issues/6566">yosys#6566</a></sub></td><td><sub>no warning when <code>memory_libmap</code> adds fabric logic to emulate read-first (72 DFF, 76 LUT for the eduBOS5 register file; <a href="4.build/README.md#block-ram-without-read-first">workaround</a>)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>fpgacapZero</sub></td><td><sub><a href="https://github.com/lcapossio/fpgacapZero/issues/89">fpgacapZero#89</a></sub></td><td><sub>GateMate support for its UART logic analyzer (GateMate has no user JTAG), with this design as test vehicle (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/31">#31</a>)</sub></td><td><sub>open: our PR <a href="https://github.com/lcapossio/fpgacapZero/pull/103">fpgacapZero#103</a> is reviewed and waits for a board run</sub></td></tr>
<tr><td><sub>Verilator</sub></td><td><sub><a href="https://github.com/verilator/verilator/issues/9144">verilator#9144</a> (comment)</sub></td><td><sub><code>=== 'z</code> on a tristate net driven to 0 (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/17">#17</a>)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>Verilator</sub></td><td><sub><a href="https://github.com/verilator/verilator/issues/9347">verilator#9347</a></sub></td><td><sub>no lint for a variable used before its declaration (<code>tb_tl_top.sv</code>; <a href="https://github.com/chili-chips/openCologne-PCIE/issues/25">#25</a>)</sub></td><td><sub>closed (fixed, <code>USEBEFOREDECL</code>, <a href="https://github.com/verilator/verilator/pull/9358">verilator#9358</a>)</sub></td></tr>
<tr><td><sub>Verilator</sub></td><td><sub><a href="https://github.com/verilator/verilator/issues/9448">verilator#9448</a></sub></td><td><sub>UNUSEDSIGNAL's "In instance" note names the wrong one of two instances that differ by parameters (<code>tb_dll_phy</code>; <a href="https://github.com/chili-chips/openCologne-PCIE/issues/40">#40</a>)</sub></td><td><sub>closed (fixed 2026-12-02; in our Verilator since 2026-12-04)</sub></td></tr>
<tr><td><sub>Verilator</sub></td><td><sub><a href="https://github.com/verilator/verilator/issues/9519">verilator#9519</a></sub></td><td><sub>no <code>ENUMVALUE</code> when an integral output port drives an enum (XSIM rejects it; <code>phy_vproc_rc.sv</code> now casts)</sub></td><td><sub>closed (fixed, <a href="https://github.com/verilator/verilator/pull/9536">verilator#9536</a>)</sub></td></tr>
<tr><td><sub>Icarus Verilog</sub></td><td><sub><a href="https://github.com/steveicarus/iverilog/issues/1969">iverilog#1969</a></sub></td><td><sub>a member of a struct parameter is rejected, then ivl aborts (<code>net_scope.cc:516</code>) (<code>tlp_rx</code> now takes <code>INIT_HDR</code>/<code>INIT_DATA</code>)</sub></td><td><sub>closed (fixed 2026-12-20)</sub></td></tr>
<tr><td><sub>Icarus Verilog</sub></td><td><sub><a href="https://github.com/steveicarus/iverilog/issues/1895">iverilog#1895</a></sub></td><td><sub>a variable index into a packed struct member (<code>dma_frame_pkg</code> copies the member to a local first)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>Icarus Verilog</sub></td><td><sub><a href="https://github.com/steveicarus/iverilog/issues/2288">iverilog#2288</a></sub></td><td><sub>an enum parameter set by a cast of an expression loses its enum type (<code>tl_pkg</code>'s <code>PCIE_MPS_SZ</code> names the members)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>Icarus Verilog</sub></td><td><sub><a href="https://github.com/steveicarus/iverilog/issues/1970">iverilog#1970</a></sub></td><td><sub>an interface port passed on to an instance: its members can no longer be read (<code>pcie_core</code>, <code>pcie_top</code>, <code>trn_top</code> read them into signals first)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>Icarus Verilog</sub></td><td><sub><a href="https://github.com/steveicarus/iverilog/issues/1961">iverilog#1961</a></sub></td><td><sub>an integral output port drives an enum without an error (XSIM rejects it; <code>phy_vproc_rc.sv</code> now casts)</sub></td><td><sub>closed (fixed 2026-12-13; in our Icarus since 2026-12-18)</sub></td></tr>
<tr><td><sub>Icarus Verilog</sub></td><td><sub><a href="https://github.com/steveicarus/iverilog/issues/1957">iverilog#1957</a></sub></td><td><sub>an instance in a generate block takes no interface instance of its module (<code>hw_pio</code> in <code>pcie_core</code>; now instantiated always, our EP RTL runs on Icarus)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>Icarus Verilog</sub></td><td><sub><a href="https://github.com/steveicarus/iverilog/issues/1820">iverilog#1820</a></sub></td><td><sub><code>unique if</code> / <code>priority if</code>: syntax error (eduBOS5; the Makefile hands Icarus plain-<code>if</code> copies)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>Icarus Verilog</sub></td><td><sub><a href="https://github.com/steveicarus/iverilog/issues/266">iverilog#266</a> (comment)</sub></td><td><sub>unpacked structs (PeakRDL's <code>csr_pkg.sv</code>, which <code>4.build/MakefileCSR</code> now makes packed)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>Icarus Verilog</sub></td><td><sub>iverilog#1703</sub></td><td><sub><code>?:</code> between values of one enum needs a cast (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/18">#18</a>)</sub></td><td><sub>open, as <a href="https://github.com/steveicarus/iverilog/issues/1048">iverilog#1048</a></sub></td></tr>
<tr><td><sub>Icarus Verilog</sub></td><td><sub>iverilog#1699</sub></td><td><sub>an imported package constant in a <code>?:</code> port connection reads as z</sub></td><td><sub>closed (fixed, <a href="https://github.com/steveicarus/iverilog/pull/1702">iverilog#1702</a>)</sub></td></tr>
<tr><td><sub>WaveCrux</sub></td><td><sub><a href="https://github.com/Ferrite-Engineering/wavecrux/issues/100">wavecrux#100</a>, <a href="https://github.com/Ferrite-Engineering/wavecrux/issues/101">#101</a>, <a href="https://github.com/Ferrite-Engineering/wavecrux/issues/102">#102</a>, <a href="https://github.com/Ferrite-Engineering/wavecrux/issues/103">#103</a>, <a href="https://github.com/Ferrite-Engineering/wavecrux/issues/89">#89</a> (comment), ours <a href="https://github.com/chili-chips/openCologne-PCIE/issues/22">#22</a></sub></td><td><sub>decoder row colors; type to filter the signal pickers; session decoder bindings, WCP item names and tabs; raw 8b/10b symbol lane; WCP load of a session</sub></td><td><sub>upstream: #102 closed (fixed in 1.2.0 and for 2.0; the rest is <a href="https://github.com/Ferrite-Engineering/wavecrux/issues/118">#118</a> and <a href="https://github.com/Ferrite-Engineering/wavecrux/issues/119">#119</a>), the others open; our tracker #22 closed</sub></td></tr>
<tr><td><sub>JanusHDL</sub></td><td><sub><a href="https://github.com/chili-chips/openCologne-PCIE/issues/59">#59</a></sub></td><td><sub>0.33.0: <code>--strict</code> rejects an enum field of a packed struct array element (<code>tlp_rx_dispatch</code>; <code>EP=rtl</code> stops at elaboration)</sub></td><td><sub>closed (fixed in 0.34.0)</sub></td></tr>
<tr><td><sub>JanusHDL</sub></td><td><sub><a href="https://github.com/chili-chips/openCologne-PCIE/issues/57">#57</a></sub></td><td><sub>0.30.0: an integral output port drives an enum without an error (XSIM rejects it)</sub></td><td><sub>closed (fixed in 0.33.0)</sub></td></tr>
<tr><td><sub>JanusHDL</sub></td><td><sub><a href="https://github.com/chili-chips/openCologne-PCIE/issues/1">#1</a></sub></td><td><sub>0.17.0: what simulates and what does not</sub></td><td><sub>closed</sub></td></tr>
<tr><td><sub>JanusHDL</sub></td><td><sub><a href="https://github.com/chili-chips/openCologne-PCIE/issues/2">#2</a></sub></td><td><sub>performance against Verilator and Icarus</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>JanusHDL</sub></td><td><sub><a href="https://github.com/chili-chips/openCologne-PCIE/issues/30">#30</a></sub></td><td><sub>0.24.0: a constant function's local unpacked array has its dimensions swapped (our LCRC masks come out X)</sub></td><td><sub>closed (fixed in 0.25.0)</sub></td></tr>
<tr><td><sub>JanusHDL</sub></td><td><sub><a href="https://github.com/chili-chips/openCologne-PCIE/issues/24">#24</a></sub></td><td><sub>0.22.0: a hierarchical name with a select and a member names nothing</sub></td><td><sub>closed (fixed in 0.24.0)</sub></td></tr>
<tr><td><sub>LitePCIe</sub></td><td><sub><a href="https://github.com/enjoy-digital/litepcie/issues/271">litepcie#271</a></sub></td><td><sub>offer: our core as a board-tested GateMate soft PHY for LitePCIe (#39, <a href="https://github.com/chili-chips/openCologne-PCIE/pull/73">PR #73</a>), and openPCIE_BFM, an open Root Complex model and checker</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>LitePCIe</sub></td><td><sub><a href="https://github.com/enjoy-digital/litepcie/issues/270">litepcie#270</a></sub></td><td><sub>the DMA Reader and Writer issue Memory Requests while Bus Master Enable is clear (our <code>dma_tx</code> holds them)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>LitePCIe</sub></td><td><sub><a href="https://github.com/enjoy-digital/litepcie/pull/273">litepcie#273</a></sub></td><td><sub>pull request: the driver sets the coherent DMA mask too, so <a href="2.rtl/8.dma/README.md#64-bit-addresses">64-bit addresses</a> work</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>qemu-PCIe-AI</sub></td><td><sub><a href="https://github.com/intergalaktik/qemu-PCIe-AI/issues/2">qemu-PCIe-AI#2</a></sub></td><td><sub>ideas for the chili backend: the current core and BFM, MPS/MRRS from the guest, host profiles, a rates table, FLR and Hot Reset, a <code>--phy</code> option; four emulator fixes (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/71">#71</a>)</sub></td><td><sub>open</sub></td></tr>
<tr><td><sub>Linux PIO tools</sub></td><td><sub><a href="https://github.com/fractaslabs/openCologne-PCIe-linux-pio-tools/issues/1">linux-pio-tools#1</a></sub></td><td><sub>ideas for the PC and Raspberry Pi apps: rates, link and config checks, <code>--offset</code> for <code>blink.py</code>, CI on the chili backend (<a href="https://github.com/chili-chips/openCologne-PCIE/issues/72">#72</a>)</sub></td><td><sub>open</sub></td></tr>
</table>

Numbers without a link came from an account that is gone. JanusHDL is closed source with no public tracker, so its issues live in our repos under the [`JanusHDL` label](https://github.com/chili-chips/openCologne-PCIE/issues?q=label%3AJanusHDL). It does not decrypt vendor IP such as AMD's `secureip`, so openPCIE runs it without the hard macro.

Fairs and conferences:

| Venue | Our plan | Cologne Chip presence |
|---|---|---|
| **[Electronica 2026, Munich](https://electronica.de/en)** | we did not go | – |
| **[Embedded World, March 2027, Nuremberg](https://www.embedded-world.de/en)** | 🎯 **our new target** | Booth; conference track |
| **[FPGA Developer Forum 2027, CERN, Geneva](https://indico.cern.ch/category/17799)** | planned | Sponsor; maybe a few presentation slots |
| **[FPGA Conference 2027, Munich](https://www.fpga-conference.eu)** | planned | Sponsor; at least 2 presentation slots |

More venues welcome: please send your ideas!

--------------------

### Community Involvement

Want to help the opensource PCIE community grow? See [Contributions](CONTRIBUTING.md).

Need help? Ask ===> [![issues](https://badgen.net/github/open-issues/chili-chips/openCologne-PCIE?label=issues)](https://github.com/chili-chips/openCologne-PCIE/issues).

--------------------

### Future outlook

👍 In already: Burst PIO (`PLUS_BAR2_BURSTPIO`), MSI, [LitePCIe](https://github.com/enjoy-digital/litepcie)'s DMA (`PLUS_DMA`), and a pure hardware endpoint, the default build ([2.rtl](2.rtl/README.md#without-the-cpu-plus_edubos5--0)).

Next: two example LiteX SoCs ([7.litex](7.litex/README.md), [#39](https://github.com/chili-chips/openCologne-PCIE/issues/39); part 1 merged, [PR #73](https://github.com/chili-chips/openCologne-PCIE/pull/73)), then board tests with a Linux PC and openPCIE's RC. Gen2 waits until the SerDes runs at 5 Gbps ([Future Development](2.rtl/README.md#future-development)).

Beyond that, and ports to other FPGA families and ASICs, we are considering:

- hardware acceleration for AI, video and DSP workloads
- bolting our PCIE EP to [ztachip](https://github.com/ztachip/ztachip), to accelerate Python on a PC host
> Like AMD's PYNQ [DPUs](https://www.amd.com/en/products/adaptive-socs-and-fpgas/intellectual-property/dpu.html): algorithms mapped to hardware without RTL design. It would be the first open-source DPU co-processor, on our two cards.
- maybe the SerDes hard macro too. Two open-source SerDes are in the works, in two processes, and more will likely follow:
  - **130 nm SiGe BiCMOS**, the EU-based [IHP](https://www.ihp-microelectronics.com) [SG13G2](https://github.com/IHP-GmbH/IHP-Open-PDK): [BRICD](https://www.thebricd.org)'s Open-SERDES, with an open channel-to-GDS flow;
  - **180 nm CMOS**, GlobalFoundries [GF180MCU](https://github.com/google/gf180mcu-pdk). [wafer.space](https://wafer.space), who run shuttles on it, track that work and expect it in 6 to 9 months (as of October 2026).

--------------------

### GenAI

Parts of this repo may have been helped by GenAI tools <img alt="Claude" height="16" src="https://cdn.simpleicons.org/claude/D97757">, used under tight supervision of flesh-and-blood developers, only for reviews: a second pair of eyes for QA and suggestions. That is read-only use, in line with [NLnet's GenAI policy v2.0](https://nlnet.nl/foundation/policies/generativeAI/2.0/). Work before October 20, 2026 followed the then-valid [v1.1](https://nlnet.nl/foundation/policies/generativeAI/1.1/). Rules for contributors: [GenAI](CONTRIBUTING.md#genai).

In the end, it is us, the human devs, who are fully responsible for any shortfalls you may uncover while tapping into repo resources.

--------------------

### Star and cite

If this project helps your work, give it a ⭐ and cite it 📚:

> Chili.CHIPS (2026). *openCologne-PCIE: an open-source full-stack PCIe Endpoint for the GateMate FPGA*. https://github.com/chili-chips/openCologne-PCIE

```bibtex
@software{opencologne_pcie,
  author = {{Chili.CHIPS}},
  title  = {openCologne-PCIE: an open-source full-stack PCIe Endpoint for the GateMate FPGA},
  year   = {2026},
  url    = {https://github.com/chili-chips/openCologne-PCIE}
}
```

--------------------
#### End of Document
