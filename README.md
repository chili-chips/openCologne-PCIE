[![NLnet:Funded](https://badgen.net/badge/NLnet/Funded/08C)](https://nlnet.nl/project/OpenCologne-PCIe/)
[![Stars](https://badgen.net/github/stars/chili-chips/openCologne-PCIE?label=Stars)](https://github.com/chili-chips/openCologne-PCIE/stargazers)
[![GitLab:Mirror](https://badgen.net/badge/GitLab/Mirror/08C)](https://gitlab.com/chili-chips/openCologne-PCIE)
[![License:BSD-3/CC-BY-SA](https://badgen.net/badge/License/BSD-3%2FCC-BY-SA/blue)](LICENSES)
[![REUSE:Compliant](https://badgen.net/badge/REUSE/Compliant/green)](REUSE.toml)
[![eduBOS5:YES](https://badgen.net/badge/eduBOS5/YES/green)](https://github.com/chili-chips/eduBOS5)
[![pcievhost:YES](https://badgen.net/badge/pcievhost/YES/green)](https://github.com/chili-chips/openPCIE_BFM)
[![WaveCrux:YES](https://badgen.net/badge/WaveCrux/YES/green)](2.rtl/4.dll/README.md#viewing-the-dll-in-wavecrux)
[![JanusHDL:YES](https://badgen.net/badge/JanusHDL/YES/green)](https://que.no/janushdl/)
[![Lint](https://badgen.net/github/checks/chili-chips/openCologne-PCIE/main/run-lint?label=Lint)](https://github.com/chili-chips/openCologne-PCIE/actions/workflows/lint.yml)
[![Verible](https://badgen.net/github/checks/chili-chips/openCologne-PCIE/main/verible?label=Verible)](https://github.com/chili-chips/openCologne-PCIE/actions/workflows/verible.yml)
[![Firmware](https://badgen.net/github/checks/chili-chips/openCologne-PCIE/main/firmware?label=Firmware)](https://github.com/chili-chips/openCologne-PCIE/actions/workflows/firmware.yml)
[![8b10b-Formal:Pass](https://badgen.net/badge/8b10b%20Formal/Pass/green)](https://github.com/chili-chips/openSERDES_BFM/tree/main/1.gatemate/2.formal)
[![DLL+PHY-Sim:Pass](https://badgen.net/badge/DLL%2BPHY%20Sim/Pass/green)](2.rtl/4.dll/sim)
[![TopSim:Pass](https://badgen.net/badge/TopSim/Pass/green)](5.sim)
[![PCIE:Gen1x1](https://badgen.net/badge/PCIE/Gen1%20x1%20on%20board/orange)](#project-status)
[![BurstPIO:YES](https://badgen.net/badge/BurstPIO/YES/green)](2.rtl/README.md#burst-pio-bar2-in-hardware)
[![DMA:YES](https://badgen.net/badge/DMA/YES/green)](2.rtl/8.dma/README.md)
[![LiteX:WIP](https://badgen.net/badge/LiteX/WIP/orange)](https://github.com/chili-chips/openCologne-PCIE/pull/60)

**openCologne-PCIE** is a **soft PCIE EndPoint core** for the Cologne Chip GateMate FPGA, built with the fully opensource [nextpnr-himbaechel](https://github.com/YosysHQ/nextpnr) and [Project Peppercorn](https://github.com/YosysHQ/prjpeppercorn) tools. It continues [openCologne](https://github.com/chili-chips/openCologne) and complements the [openPCIE](https://github.com/chili-chips/openpcie) RootComplex.

> [!IMPORTANT]
> **To our knowledge, the only open-source soft PCIE EndPoint stack for GateMate that's built from scratch.**

<div align="center">
  <img alt="openCologne-PCIE logo" width="30%" src="0.doc/artwork/openCologne-PCIE.hex.png">
</div>

#### 🧱 Clearly layered and portable
- The SerDes PHY is the only Hard Macro (HM): the rest of the RTL stack can move to other FPGA families and [OpenROAD](https://github.com/The-OpenROAD-Project) ASICs.
- The Transaction Layer's user interface is compatible with the Artix-7 `PCIE_2_1` HM.

#### 🔬 End-to-end simulated
- Comes with unique open-source **Verification IP (VIP)**.
- Four simulators: _Verilator, Icarus, JanusHDL, XSIM_ (XSIM: our EP behind the Artix-7 `PCIE_2_1` HM, in openPCIE).
- Best-in-class waveform viewers and protocol decoders: the _WaveCrux_ suite.

#### 🔌 Hardware PCBs
- Two PCIE cards for GateMate: M.2 and "Slot".
- Each can host (BOM variant) all three GateMate dies (A1, A2, A4).
- Plug-and-Play with 3rd-party carriers, including our open-source [PCIE Backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb/openpci2-backplane).

#### 🧪 Lab-tested for interoperability
- With a Raspberry Pi CM5 host: PIO and DMA, 15 loads, then 44 more, without data corruption, also through line errors ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58), [the board campaign](6.test/README.md#board-campaign-2026-12-10)).
- Bit error rate within the spec (1e-12) on the slot card in a CM5, per load under DMA: < 9.8e-14 on one 4.2 h load, < 9.8e-13 on each 25-minute load; card to host, 327 GB of DMA frames with 0 bad. The M.2 card has not run openCologne-PCIE yet; its SerDes link to a GateMate (the v005 GS board): < 1e-12 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58), [6.test](6.test/README.md#bit-error-rate)).
- Next: a Linux PC; then the AMD/Xilinx Artix-7 Root Complex, Direct and behind a PCIE Gen2.1 Switch (ASM1184e).

#### 🧩 LiteX integration
- Through [LitePCIe](https://github.com/enjoy-digital/litepcie): the PHY wrapper for GateMate is in review ([PR #60](https://github.com/chili-chips/openCologne-PCIE/pull/60)), toward an end-to-end, community-maintained _openCompute_ PCIE ecosystem.

#### 🎁 Beyond the original scope
- Burst PIO, LitePCIe-compatible DMA, MSI, performance and robust error handling: [Bonus Features](#bonus-features).

### Design Blueprint: Minimal, yet functional PCIE EP core

<div align="center">
  <img alt="PCIe EndPoint top-level stack" width="35%" src="0.doc/2.rtl/pcie-ep-top-stack.png">
</div>

PCIE is complex, and most real-life users need little of it. We build a barebones EP that still interoperates with real PCIE HW/SW systems.

| Area | Scope |
|---|---|
| Application | **PIO** reads and writes, plus one MSI. **DMA** (LitePCIe's) is an option, off by default; it has run on a board (a Raspberry Pi CM5 host, [#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)). The difference: [Access Types](#access-types). |
| Speed | **`Gen1`**. Gen2 (5 Gbps) is future work: the GateMate SerDes has trouble running at 5 Gbps ([1.pcb](1.pcb/README.md)), and Gen2 needs the rate change in Recovery.Speed, as every link trains at Gen1 first. |
| Width | **`x1 (single-lane)`** only. Link width training is reduced to waking the link from its down state. |
| Functions | **`One Physical Function (PF0)`**. No _Virtual Functions_ (VF), _Traffic Classes_ (TC) or _Virtual Channels_ (VC). |
| Configuration Space | Bare minimum, mostly hard-coded. **BAR0** (PIO: in hardware by default, or the firmware with `PLUS_EDUBOS5`) and **BAR2** (Burst PIO in hardware), programmable from the Root Port. BAR0 32-bit; BAR2 64-bit prefetchable when it is only RAM (`BAR2_PF`, BAR3 its upper half), else 32-bit. One MSI vector. |
| Power states | Least extent possible, mainly for the SerDes, the largest consumer. See [PHY](2.rtl/1.phy/README.md). |

> The GateMate A1 die has one SerDes. A 2-lane link on the two-die A2 would need the protocol stack split across two dice, a major project of its own. The PCIE stack is expected to fill most of the A1, so the A2 and A4 serve as logic banks for the user app.

### Project Structure

<table align="center">
  <tr><th>Go to</th><th>For</th></tr>
  <tr><td><a href="1.pcb/README.md">1.pcb</a></td><td>EP card and test setup</td></tr>
  <tr><td><a href="2.rtl/README.md">2.rtl</a></td><td>RTL: PHY, PIPE, MAC, DLL, TL, TRN, SOC, DMA</td></tr>
  <tr><td><a href="3.sw/README.md">3.sw</a></td><td>EP firmware</td></tr>
  <tr><td><a href="4.build/README.md">4.build</a></td><td>Build flow</td></tr>
  <tr><td><a href="5.sim/README.md">5.sim</a></td><td>Test bench and VIP</td></tr>
  <tr><td><a href="6.test/README.md">6.test</a></td><td>Lab test from the host</td></tr>
  <tr><td><a href="7.litex/README.md">7.litex</a></td><td>LiteX integration</td></tr>
  <tr><td><a href="CHANGELOG.md">CHANGELOG</a></td><td>What changed, release by release (now: v0.2, release candidate)</td></tr>
</table>

### Quick Start

Linux or WSL. Tools and versions: [4.build, Tool versions](4.build/README.md#tool-versions). For the simulations: Verilator 5.055 devel (and `liblz4-dev`), Icarus Verilog 14.0 devel, a C/C++ compiler, and the OSS CAD Suite 2026-12-09 (its `yosys-config` gives our EP the GateMate cell models). For lint: Verible too. For a bitstream: the OSS CAD Suite (Yosys + slang, nextpnr-himbaechel, gmpack). The CSR files and `firmware.hex` are in the repo: PeakRDL and the xPack RISC-V GCC only to change them.

```sh
git clone --recurse-submodules https://github.com/chili-chips/openCologne-PCIE
cd openCologne-PCIE/5.sim
make run                  # the EP model, Verilator: ends "RC MODEL RESULT: PASS"
make EP=rtl A7RC=1 run    # our EP RTL, the default build
bash run-sanity.sh        # ten runs, about 5 minutes
cd ../4.build/hw_build
bash run-lint.sh && bash run-format.sh --check
bash run-synth.sh && bash run-pnr.sh   # the bitstream, ~/.cache/opencologne-pcie/synth/top.bit
```

On the board: [Load the bitstream](4.build/README.md#load-the-bitstream).

### References:

- **[PCIE Primer](http://www.anita-simulators.org.uk/wyvernsemi/articles/pci_express.pdf) by Simon Southwell**
- **[eduBOS5](https://github.com/chili-chips/eduBOS5)**, our open-source RISC-V CPU (RV32I here; M is optional): the optional SoC CPU (`PLUS_EDUBOS5`)

--------------------

# HW Architecture

### EP card: Intergalaktik ULX5M-M2

<div align="center">
  <a href="https://canva.link/vyykwt6k7odhs3t" target="_blank" rel="noopener"><img width="70%" alt="ULX5M-M2 promo video (click to watch with sound)" src="0.doc/1.pcb/Intergalaktik-ULX5M.png"></a>
</div>

The GateMate EP card is the [ULX5M-M2](1.pcb/README.md) by [Intergalaktik](https://intergalaktik.eu) and [Radiona](https://radiona.org), in M.2 form factor. Sources: [intergalaktik/ulx5m-m2](https://github.com/intergalaktik/ulx5m-m2). How we test it: [Hosts](#hosts).

--------------------

# PIPE is not a dream!

<div align="center">
  <img alt="PCIe physical layer sub-blocks" width="90%" src="2.rtl/1.phy/0.doc/PHY-Layers.drawio.png">
</div>

The GateMate SerDes has not been used for PCIE before, so expect PHY issues (signal integrity, jitter). The PHY and the **P**hysical **I**nterface for **P**CI **E**xpress (PIPE) are **`2.rtl/1.phy`** and **`2.rtl/2.pipe`**.

> PIPE keeps the generic logic apart from FPGA-specific RTL. Not all our RTL is portable to other vendors, but a port only needs to revisit the thin layer behind PIPE.

--------------------

# RTL Architecture

Two major elements:
- **PCIE-capable SerDes:** Cologne Chip (CC) **proprietary** mixed-signal hard IP, wrapped in a thin soft adaptation layer (_phy_top_) with an industry-standard PIPE interface. An opensource SerDes BFM, [openSERDES_BFM](https://github.com/chili-chips/openSERDES_BFM), stands in for it in faster, public-domain simulations.
- **PCIE protocol stack:** soft RTL. PIPE, MAC/LTSSM and DLL started as Cologne Chip's [gatemate-pipe](https://github.com/colognechip/gatemate-pipe); we forked them and maintain them here. Everything above (TL, `trn_bridge`, SOC, firmware, tests) is ours. An eduBOS5-based RISC-V SOC is the application layer, an option (`PLUS_EDUBOS5`); the default build answers BAR0 in hardware (`hw_pio`).

> **TRN-compatible:** the TL's user interface, `trn_tx_if` / `trn_rx_if`, is derived from the TRN interface of the AMD Artix-7 `PCIE_2_1` hard macro in EndPoint mode, cut to the signals this core uses. `trn_compat` maps it back to TRN for user logic written for that HM, and lists what is not supported ([details](2.rtl/README.md#compatibility-goal-an-artix-7-endpoint-in-open-source)).

<div align="center">
  <img alt="RTL blocks of the EndPoint: SOC, trn_bridge, soft TL+DLL+MAC, the DMA and BAR2 Burst PIO on TRN, phy_top with pipe_top and the GateMate SerDes, its BFM below; SerDes analog knobs, power and PCB lines tuned by Intergalaktik" src="0.doc/2.rtl/block-diagram.drawio.png" width="100%">
</div>

Details: [2.rtl/README.md](2.rtl/README.md)

### Feature Matrix

A PCIE 2.1 EndPoint, Gen1 x1. ✅ yes, 🟠 partly, ❌ no. 🎁 **bonus**: beyond the project's original scope ([all of them](#bonus-features)). The full tables, layer by layer: [MAC](2.rtl/README.md#2-mac-physical-layer-to-pipe), [DLL](2.rtl/README.md#3-dll-dll_if), [TL](2.rtl/README.md#4-tl-trn_tx_if-trn_rx_if), [configuration space](2.rtl/README.md#5-type-0-configuration-space).

| Layer | Feature | | Notes |
|---|---|---|---|
| PHY | Gen1, x1 | ✅ | Gen2 is future work |
| PHY | Clock tolerance compensation | ❌ | common REFCLK only ([#26](https://github.com/chili-chips/openCologne-PCIE/issues/26)) |
| MAC | LTSSM | 🟠 | no L0s, L1, L2, Loopback, Compliance (Hot Reset and Disabled from the host: yes) |
| MAC | Scrambling, lane polarity inversion | ✅ | |
| MAC | 🎁 [Extended Synch](2.rtl/3.mac/README.md#a-disturbed-link-back-without-going-down) | ✅ | Link Control bit 7: 1024 TS1 in Recovery, so a protocol analyzer can lock; Linux leaves it off |
| DLL | Ack/Nak, LCRC, sequence numbers, replay | ✅ | |
| DLL | 🎁 Large retry buffer | ✅ | 14 TLPs in flight: EP → host 3 times faster |
| DLL | Flow control: InitFC, UpdateFC | ✅ | |
| DLL | Power management DLLPs | ❌ | no ASPM, no L1 |
| DLL | 🎁 [Error injection](6.test/README.md#error-injection) | 🟠 | corrupts one TLP in N to the host (LCRC or 8b/10b), so the host's error count can be trusted; an option (`PLUS_ERR_INJ`), simulated; [all test and debug features](6.test/README.md#test-and-debug-features) |
| TL | Memory Read and Write | ✅ | 3- and 4-DW headers; BAR0 32-bit; BAR2 64-bit prefetchable when it is only RAM |
| TL | Configuration Type 0 | ✅ | in RTL, no firmware needed |
| TL | I/O, Locked, AtomicOp, Configuration Type 1 | ❌ | Unsupported Request |
| TL | 🎁 Messages | 🟠 | in: PME_Turn_Off, Set_Slot_Power_Limit; out: PME_TO_Ack, ERR_* |
| TL | Ordering, transmit credit gate | ✅ | 2.4.1, 2.6.1.1 |
| TL | 🎁 Max_Payload_Size, Max_Read_Request_Size | ✅ | MPS 128 or 256; MRRS up to 512 |
| TL | ECRC, Traffic Classes, Virtual Channels | ❌ | TC0, VC0 |
| TL | 🎁 Requests only with Bus Master Enable | ✅ | the SOC's and the DMA's |
| TL | 🎁 Completion Timeout | 🟠 | the DMA's reads only |
| TL | 🎁 User interface: TRN, Artix-7 compatible | ✅ | as Artix-7 `PCIE_2_1` (`trn_compat`) |
| Config | 🎁 MSI | ✅ | one vector, 64-bit; no INTx, no MSI-X |
| Config | 🎁 Power Management | 🟠 | D0, D3hot |
| Config | AER | ❌ | errors reported as ERR_* messages |
| Config | 🎁 Vendor-Specific: [link counters](6.test/README.md#link-counters) | ✅ | errors, retrains, replays |
| Data | Singular PIO: BAR0, firmware on eduBOS5 (`PLUS_EDUBOS5`) | ✅ | 4 KB, aliased over the BAR |
| Data | 🎁 Singular PIO: BAR0, in hardware ([`hw_pio`](2.rtl/README.md#without-the-cpu-plus_edubos5--0)) | ✅ | the default build; 4 KB, aliased over the BAR |
| Data | 🎁 [Burst PIO](2.rtl/README.md#burst-pio-bar2-in-hardware): BAR2, hardware | ✅ | 64 KB block RAM, no CPU; off by default (`PLUS_BAR2_BURSTPIO`) |
| Data | 🎁 [DMA](2.rtl/8.dma/README.md): LitePCIe's | ✅ | its driver unchanged; an option (`PLUS_DMA`), run on a board |
| Data | 🎁 [DMA test](6.test/README.md#dma-test-plus_dma_test): picture generator and checker | ⬜ | a moving picture both ways over the DMA, checked pixel by pixel; an option (`PLUS_DMA_TEST`), planned |
| Test | 🎁 [IBERT in ngscopeclient](6.test/README.md#eye-scan-jitter-and-protocol-analysis): the SerDes eye scan | ⬜ | a 2-D eye at the receiver, swept over JTAG on a live link, no logic in the FPGA; planned |
| SoC | 🎁 [LiteX](7.litex/README.md): LitePCIe PHY wrapper for GateMate | 🟠 | in review ([PR #60](https://github.com/chili-chips/openCologne-PCIE/pull/60)) |
| SoC | 🎁 Artix-7 `PCIE_2_1` HM compatibility wrapper ([`trn_compat`](2.rtl/README.md#compatibility-goal-an-artix-7-endpoint-in-open-source)) | ✅ | user logic written for the AMD hard macro's TRN interface runs on our core; what it does not support is listed |

--------------------

# Bonus Features

Beyond the project's original scope: a minimal EndPoint with PIO. Each is marked 🎁 in the [Feature Matrix](#feature-matrix) and in [Project Status](#project-status).

| Bonus | What it gives | Status |
|---|---|---|
| [Burst PIO](2.rtl/README.md#burst-pio-bar2-in-hardware) | BAR2 in hardware, up to 256 bytes a TLP: 220/197 MB/s, no CPU | ✅ simulation and Raspberry Pi CM5; openPCIE RC to come |
| [DMA](2.rtl/8.dma/README.md), LitePCIe-compatible | LitePCIe's Linux driver and `dma_test`, unchanged; 32- and 64-bit host addresses; 173/170 MB/s | ✅ simulation and Raspberry Pi CM5 |
| Singular PIO in hardware ([`hw_pio`](2.rtl/README.md#without-the-cpu-plus_edubos5--0)) | BAR0 answered with no CPU: the default build, 40.6/3.2 MB/s with 4 bytes | ✅ |
| MSI | one vector, 64-bit address: the DMA's interrupts | ✅ |
| Messages | in: PME_Turn_Off, Set_Slot_Power_Limit; out: PME_TO_Ack, ERR_* | 🟠 |
| Requests only with Bus Master Enable | the SOC's and the DMA's requests wait for it | ✅ |
| Completion Timeout | the DMA's reads | 🟠 |
| Power Management | D0, D3hot | 🟠 |
| [LiteX integration](7.litex/README.md) | the LitePCIe PHY wrapper for GateMate | 🟠 in review ([PR #60](https://github.com/chili-chips/openCologne-PCIE/pull/60)) |
| [Artix-7 compatibility](2.rtl/README.md#compatibility-goal-an-artix-7-endpoint-in-open-source) | the TL's user interface is TRN, as the Artix-7 `PCIE_2_1` hard macro; `trn_compat` maps it back for logic written for it | ✅ |
| [Extended Synch](2.rtl/3.mac/README.md#a-disturbed-link-back-without-going-down) | when the host sets Link Control bit 7, Recovery sends at least 1024 TS1, so a protocol analyzer on the line can lock | ✅ simulation |
| Performance | Max_Payload_Size 256, Max_Read_Request_Size up to 512, a retry buffer of 14 TLPs (EP → host 3 times faster) | ✅ |
| Robust error handling | bad symbols become EDB, the DLL Naks the TLP and the host replays it; held a bit error rate of 3.6e-9 on a board with no data lost ([board campaign](6.test/README.md#board-campaign-2026-12-10)); [link counters](6.test/README.md#link-counters) for errors, retrains and replays | ✅ |
| [Error injection](6.test/README.md#error-injection) | the EP corrupts one TLP in N it sends (an LCRC bit or an invalid 8b/10b code), never the replay: shows that the host Naks and counts each, so an error-free host gives a real EP → host error bound; an option (`PLUS_ERR_INJ`); [all test and debug features](6.test/README.md#test-and-debug-features) | 🟠 simulated; board run pending |
| [DMA test](6.test/README.md#dma-test-plus_dma_test) | a picture generator in front of the DMA writer and a checker behind the reader: every pixel of every frame checked, both ways, at full rate, and seen on a screen; an option (`PLUS_DMA_TEST`) | ⬜ planned ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)) |
| [IBERT in ngscopeclient](6.test/README.md#eye-scan-jitter-and-protocol-analysis) | the GateMate SerDes eye, swept over JTAG on a live link (phase × threshold), shown in ngscopeclient as a BERT; a step towards a GateMate PCIe protocol analyzer | ⬜ planned ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)) |

--------------------

# Access Types

There are two ways to move data over PCIE:

- **PIO** (programmed I/O): the host's CPU moves the data. It writes to, and reads from, a window of our EP, a BAR.
- **DMA** (direct memory access): our EP moves the data. It reads and writes the host's memory itself, and tells the host with an interrupt (MSI) when a block is done.

Our core has two kinds of PIO, which differ in what answers inside the EP. That makes three access types:

| Access type | Who moves the data | What answers in our EP | Good for |
|---|---|---|---|
| **PIO** (BAR0) | the host's CPU | hardware (`hw_pio`, the default), or firmware on our small RISC-V CPU (`PLUS_EDUBOS5 = 1`: Firmware PIO) | control, status, a few bytes |
| **Burst PIO** (BAR2) | the host's CPU | hardware, a 64 KB block RAM | small blocks; large ones if the host can send full packets |
| **DMA** | our EP | hardware | large blocks, with any host |

**Full packets are what makes an access fast.** Each PCIE packet (TLP) carries up to 256 bytes of data here, or 128 if the host [says so](2.rtl/8.dma/README.md#max_payload_size-128-or-256-bytes), plus 20 to 24 bytes of overhead whatever it carries. Who builds the packet decides how full it is:

| Who sends the packets | Data per packet | Why |
|---|---|---|
| **Linux CPU**: a PC, a Raspberry Pi | 4 or 8 bytes | each load or store instruction becomes a packet of its own. Up to 64 bytes is possible from user space: BAR2 is prefetchable, so Linux maps it write-combined (`resource2_wc`) |
| **Embedded CPU** whose own software builds them, such as the eduBOS5 in [openPCIE](https://github.com/chili-chips/openPCIE)'s Root Complex | up to 128 bytes | the software fills the packet, one 4-byte word at a time, then sends it |
| **Hardware** in the host | up to 256 bytes | it sends full packets back to back |
| **Our EP**, with DMA | up to 256 bytes | the same, and any host will do |

So Burst PIO is almost a poor man's DMA. Our hardware takes full packets as fast as the line brings them, but the host has to send them.

**Which one to use:**

| Your host | Control, status, up to a packet | Many packets |
|---|---|---|
| Linux | PIO: BAR0, or Burst PIO for speed | **DMA** |
| Embedded CPU, builds its own packets | PIO, with full packets where it can | **DMA** if its CPU should be free, else Burst PIO |
| Hardware that sends full packets | PIO | **Burst PIO**: on par with DMA, and nothing to set up |

> The DMA is off by default (`PLUS_DMA = 0`), to keep the default build small. It meets timing since 2026-12-02 ([with a recent nextpnr](4.build/README.md#tool-versions)), and has run on a board: a Raspberry Pi CM5 host, LitePCIe's driver and `dma_test` unchanged, 0 errors; on 2026-12-09, PIO and DMA traffic over 15 loads, no data corruption ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)). A host with RAM above 4 GB needs `PLUS_DMA_ADDR64`, or a 32-bit DMA window (on the CM5, `dtoverlay=pcie-32bit-dma-pi5`, as in those runs). `PLUS_DMA_ADDR64` without the overlay has run on the CM5 too: 4 of 4 loads, `dma_test` 0 errors ([the driver fix](2.rtl/8.dma/README.md#64-bit-addresses)).

More: [Burst PIO](2.rtl/README.md#burst-pio-bar2-in-hardware), [DMA](2.rtl/8.dma/README.md), [firmware](3.sw/README.md).

--------------------

# SW Architecture

<div align="center">
 <img alt="EP firmware layers: application, PCIE driver, HAL, register map and startup, talking to the CSR block over the CPU memory bus, then through pcie_top, directly or behind the backplane switch, to the host Root Complex" src="0.doc/3.sw/sw-structure.drawio.png" width="100%">
</div>

The EP firmware runs bare-metal on the eduBOS5 RISC-V core of our GateMate SOC, in builds with `PLUS_EDUBOS5 = 1`. It answers the host's Memory requests (PIO); the soft TL answers the configuration requests. The default build has no CPU: it answers BAR0 in hardware (`hw_pio`). Hosts: see [Bringup](#bringup-debug-lab-validation-and-measurements); the openPCIE Artix-7 RC firmware enumerates our EP and runs the PIO write-read-validate test.

## HAL

The control and status register (CSR) HAL is [auto-generated](5.sim/README.md#hal) with [`peakrdl`](https://peakrdl-cheader.readthedocs.io/en/latest/), as is the CSR RTL, from one SystemRDL file, [`4.build/csr_build/csr.rdl`](4.build/csr_build/csr.rdl). The firmware reaches every register through one accessor, `CSR_REG32()`: a load or store on eduBOS5, a *VProc* bus cycle when the same firmware is compiled for the host in co-simulation.

Details: [3.sw/README.md](3.sw/README.md)

--------------------

# Simulation Architecture

<div align="center">
    <img alt="openCologne-PCIE test bench: the host, openPCIE's A7RC driver + checker on RCPIPEx1__pcieVHost, on top, driving our DUT at its PIPE interface below it: MAC, DLL and TL RTL, CSR registers and the SOC CPU socket" width="100%" src="0.doc/5.sim/tb-structure.drawio.png">
</div>

The [test bench](5.sim/README.md) runs on Verilator or Icarus Verilog, with JanusHDL (free, closed source) as an option. The host is openPCIE's A7RC driver + checker ([its PCIe 2.1 rules](5.sim/README.md#the-host-openpcies-artix-7-rc-model)) on [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM), our model on Simon Southwell's [_pcieVHost VIP_](https://github.com/wyvernSemi/pcievhost), in the RC role, `RCPIPEx1__pcieVHost`: it drives our DUT at its PIPE interface, trains the link and enumerates the EP. The same model already ran against the AMD `PCIE_2_1` hard macro on openPCIE, which raises the odds that our EP works first time against a physical Artix-7 RC.

<div align="center">
  <a href="https://github.com/chili-chips/openPCIE_BFM"><img width="13%" alt="openPCIE_BFM logo" src="0.doc/artwork/openPCIE_BFM.hex.png"></a>
  <a href="https://github.com/chili-chips/openSERDES_BFM"><img width="13%" alt="openSERDES_BFM logo" src="0.doc/artwork/openSERDES_BFM.hex.png"></a>
</div>

### Coverage plan: every layer, against a known-good partner

Either half of the design can be swapped for pcieVHost:

1. **`phy_top` → `RCPIPEx1__pcieVHost`** (pcieVHost as the RC): our MAC, DLL, TL and firmware get a full link partner at PIPE. This is the top-level run.
2. **`pcie_top` → `EPPIPEx1__pcieVHost_DUT`** (pcieVHost as the EP, `EP=model`): a known-good EP, to check the host and the bench. `make`'s default.
3. **`phy_top` alone**, in its own [block-level test benches](2.rtl/README.md#simulation-layer-by-layer) ([scope](5.sim/README.md#scope-unit-debug-then-top-level-validation)), on our opensource SerDes BFM.

Waveforms decode as transactions in the [WaveCrux PCIE decoders](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie) and the [RV32 ISA decoder](https://github.com/Ferrite-Engineering/wavecrux/tree/main/assets/decoders/isa/riscv):

| View | Where |
|---|---|
| PIPE and DLL, block level | [DLL in WaveCrux](2.rtl/4.dll/README.md#viewing-the-dll-in-wavecrux) |
| Cologne Chip's MAC + DLL bench with pcieVHost (in gatemate-pipe) | [pictures](2.rtl/4.dll/README.md#simulation-with-pcievhost) |
| Top level, every layer from PIPE to firmware | [EP in WaveCrux](5.sim/README.md#viewing-the-ep-in-wavecrux), [TL in WaveCrux](2.rtl/5.tlp/README.md#viewing-the-tl-in-wavecrux) |

* A [_VProc_](https://github.com/wyvernSemi/vproc) virtual processor based [`soc_cpu.VPROC`](5.sim/models/README.md#soc_cpuvproc) component, in place of the RTL CPU, runs:
  * natively compiled test code;
  * the firmware itself, compiled natively through the same [HAL](5.sim/README.md#hal);
  * RISC-V code on the [rv32 RISC-V ISS model](5.sim/models/rv32/README.md).
* A C [sparse memory model](https://github.com/wyvernSemi/mem_model), shared by logic and _VProc_ code ([notes](5.sim/models/cosim/README.md)).

Both simulation models are submodules: clone with `git clone --recurse-submodules`, or run `git submodule update --init` in a clone.

Details: [5.sim/README.md](5.sim/README.md)

<div align="center">
  <img alt="WaveCrux: the whole EP=rtl run, every layer from the PIPE to the eduBOS5 firmware, from link training to firmware PASS" src="0.doc/5.sim/wavecrux-ep-overview.png" width="100%">
</div>

One run in [WaveCrux](https://wavecrux.app), every layer from the PIPE to the firmware: link training, enumeration, PIO, firmware PASS. The [walkthrough](5.sim/README.md#viewing-the-ep-in-wavecrux) zooms in, layer by layer.

--------------------

# Implementation Workflow

<div align="center">
 <img alt="Build flow: CSR generation, firmware, Yosys + nextpnr-himbaechel + gmpack to the GateMate bitstream, co-simulation, lint and logic equivalence" src="0.doc/4.build/build-flow.drawio.png" width="100%">
</div>

See [4.build/README.md](4.build/README.md)

### Build options: size and utilization

Four options in [`top_pkg`](2.rtl/top_pkg.sv) pick the build. **The default has none of them**: the smallest build, and BAR0 already at hardware speed.

| Option | What it adds | Default |
|---|---|---|
| `PLUS_EDUBOS5` | the CPU and its firmware answer BAR0; without it, `hw_pio` and `msi_doorbell` do, in hardware | 0 |
| `PLUS_BAR2_BURSTPIO` | BAR2, Burst PIO in hardware | 0 |
| `PLUS_DMA` | LitePCIe's DMA | 0 |
| `PLUS_DMA_ADDR64` | 64-bit host addresses for the DMA, for hosts with RAM above 4 GB, such as a Raspberry Pi CM5 ([the cost](2.rtl/8.dma/README.md#64-bit-addresses)) | 0 |

A `hw_pio` can also hand the rest of its BAR to the user's logic on soc_if, and BAR1 can have one too (`PLUS_BAR1_PIO`): [the options](2.rtl/5.tlp/README.md#hw_pio-pio-in-hardware).

**Size** on the CCGM1A1, of 40,960 `CPE_LT` and `CPE_FF` and 64 `RAM_HALF`. Each option adds about the same, whatever else the build has, so one row per option; the range is over the builds measured.

| Build | `CPE_LT` | `CPE_FF` | `RAM_HALF` |
|---|---|---|---|
| **default** | **10,931 (27%)** | **3,231** | **10** |
| +CPU (`PLUS_EDUBOS5`) | +1,743 to 2,035 | +768 | +8 |
| +BAR2 (`PLUS_BAR2_BURSTPIO`) | +2,336 to 2,650 | +387 | +26 |
| +DMA (`PLUS_DMA`) | +3,965 to 4,124 | +974 | +8 |
| +DMA64 (`PLUS_DMA_ADDR64`, with +DMA) | +690 to 955 | +193 | +4 |
| **all options** | **20,016 (49%)** | **5,553** | **56** |

- **PCLK:** every build meets its 31.25 MHz target, at 31.6 to 40.0 MHz with seed 1; other seeds land a few MHz either way.
- **DMA64:** its descriptors are 84 bits wide, so each table takes a second FIFO_40K.

Size measured 2026-12-08: [`run-synth.sh`, `run-pnr.sh`](4.build/README.md#utilization), Yosys 0.71+134 (`f960e972`), nextpnr-himbaechel 0.11.1-144 (`2b23279`), static placer, router2, seed 1, ULX5M-M2 pins. One seed: other seeds land a few MHz either way. Each way in's speed: [Access Performance](#access-performance-for-our-core).

--------------------

# Bringup, Debug, Lab Validation and Measurements

### Hosts

Four hosts, in the order we test them:

1. **Raspberry Pi:** a Raspberry Pi CM5, with the ULX5-PCIe-1x card on the CM5's common REFCLK. Done: PIO and DMA ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58), open for its line errors).
2. **Linux PC:** enumeration, PIO and DMA. Next.
3. **Artix-7, Direct:** the ULX5M-M2 card in an M.2 slot of the [openPCIE backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb) ([more info](https://www.chili-chips.xyz/openpcie-backplane-put-your-fpga-in-control)), the [openPCIE](https://github.com/chili-chips/openPCIE) Artix-7 as the RC, our EP on its link: link up, enumeration, PIO write-read-validate. Planned.
4. **Artix-7, Behind Switch:** the same, through the backplane's PCIE switch. Planned.

> Why test both Artix-7 topologies: the EP takes its bus and device number from the Type 0 configuration writes it receives, and must return it in the Completer ID of every Completion. Direct, the bus number is often 1; behind the switch it is higher. A TL that hard-codes the bus number passes Direct and fails Behind Switch.

Details: [1.pcb/README.md](1.pcb/README.md).

Loading the bitstream: [4.build](4.build/README.md#load-the-bitstream).

The lab test from the host, with what it measures and how: [6.test](6.test/README.md).

<div align="center">
  <img alt="The lab jig, 2026-11-24: a Raspberry Pi CM5 IO board with the ULX5M-M2 card in its M.2 slot, a Raspberry Pi Pico as the JTAG probe" width="49%" src="0.doc/1.pcb/test-results/serdes-test-jig---2026-11-24.jpg">
  <img alt="The lab jig, 2026-12-01: the ECP5 on the baseboard, the GateMate on the PCIE card" width="49%" src="0.doc/1.pcb/test-results/serdes-test-jig--2026-12-01--ECP5-on-Baseboard--GateMate-on-PCIE.jpg">
  <br><em>The lab jigs: the ULX5M-M2 card on a CM5 IO board, 2026-11-24 (left); the ECP5 on the baseboard and the GateMate on the PCIE card, 2026-12-01 (right)</em>
</div>

<div align="center">
  <a href="https://www.canva.com/design/DAHXSTcjxEc/odZj_VbgU20EEeZ1zuJlJA/watch?utm_content=DAHXSTcjxEc&utm_campaign=designshare&utm_medium=link2&utm_source=uniquelinks&utlId=h8306e0024f" target="_blank" rel="noopener"><img width="70%" alt="openPCIE backplane intro video (click to watch)" src="0.doc/artwork/openPCIE-backplane.png"></a>
</div>

How the lab loads and qualifies a bitstream, and the board campaign of 2026-12-10: [6.test](6.test/README.md#how-the-lab-loads-and-qualifies-a-bitstream).

### Access Performance for our core

<div align="center"><img alt="Throughput in MB/s, host to EP and EP to host. Linux CPU: Firmware PIO 0.50 and 0.25 with 4 bytes, 0.68 and 0.47 with 8; Burst PIO 41 and 3.2 with 4, 62 and 5.8 with 8, 178 and 31 with 64. Embedded eduBOS5: PIO 3.8 and 0.8 with 4 bytes, 13.5 and 6.1 with 128. Hardware bursts of 128 bytes: 205 and 182; of 256 bytes: 220 and 197. DMA with 128 bytes: 139 and 138; with 256 bytes: 173 and 170" src="0.doc/2.rtl/dma-throughput.svg" width="85%"></div>

- **On Linux, DMA is almost 3 times faster towards the EP than 8-byte PIO, and 30 times faster towards the host**, and the CPU is free.
- **With full packets back to back, Burst PIO and DMA are in the same class.** Both are hardware on the same link.
- **DMA is for long transfers.** For a packet or less, use PIO ([below](#one-packet-or-many-when-dma-pays-off)).
- **256-byte packets need the host to agree** (Max_Payload_Size; [how to check](2.rtl/8.dma/README.md#max_payload_size-128-or-256-bytes)).

#### Speed of each way in

MB/s of data. Each way in has one speed, whatever else the build has (within 1.5 %).

<table>
<tr><th rowspan="2">Way in</th><th rowspan="2">Build option</th><th rowspan="2">Direction</th><th colspan="3">A Linux CPU's access</th><th colspan="2">Full packets</th></tr>
<tr><th>4 B</th><th>8 B</th><th>64 B</th><th>128 B</th><th>256 B</th></tr>
<tr><td rowspan="2">⚡ <b>BAR0 in hardware</b><br><sub>or BAR2, Burst PIO</sub></td><td rowspan="2"><b>default</b><br><sub><code>PLUS_BAR2_BURSTPIO</code></sub></td><td>host → EP</td><td align="right">40.6</td><td align="right">62</td><td align="right">178</td><td align="right"><b>205</b></td><td align="right"><b>220</b></td></tr>
<tr><td>EP → host</td><td align="right">3.2</td><td align="right">5.8</td><td align="right">31</td><td align="right"><b>182</b></td><td align="right"><b>197</b></td></tr>
<tr><td rowspan="2">🧠 <b>BAR0, eduBOS5 firmware</b></td><td rowspan="2"><code>PLUS_EDUBOS5</code></td><td>host → EP</td><td align="right">0.50</td><td align="right">0.68</td><td align="right">3.0</td><td align="center">–</td><td align="center">–</td></tr>
<tr><td>EP → host</td><td align="right">0.25</td><td align="right">0.47</td><td align="right">2.9</td><td align="right">5.7</td><td align="right">5.7</td></tr>
<tr><td rowspan="2">🚚 <b>DMA</b></td><td rowspan="2"><code>PLUS_DMA</code></td><td>host → EP</td><td colspan="3" rowspan="2" align="center"><sub>a DMA moves full packets only</sub></td><td align="right">139</td><td align="right">173</td></tr>
<tr><td>EP → host</td><td align="right">138</td><td align="right">170</td></tr>
</table>

- **4, 8 and 64 B:** one load or store of a Linux CPU (64: write-combined; on BAR2 from user space, on BAR0 with a kernel driver). **128 and 256 B:** full packets, from hardware in the host (bursts) or from the DMA.
- **– :** no such access. The firmware answers bursts only for reads: about 90 µs for a 512-byte read.
- **Small differences:** BAR2 writes 4 B at 41.2; the DMA's EP → host rate at 256 B is 171 in some builds. `PLUS_DMA_ADDR64` does not change the DMA's rate.
- **eduBOS5 as the *host*** (openPCIE's Root Complex, not measured here): 3.8 / 0.8 MB/s with 4 bytes, 13.5 / 6.1 with 128.

Measured 2026-12-07: co-simulation of our RTL against openPCIE_BFM's Root Complex model, Gen1 x1 ([`5.sim/run-perf.sh`](5.sim/run-perf.sh)), Linux CPU at Max_Payload_Size 256. Each build's size: [Build options](#build-options-size-and-utilization).

#### On a board

A Raspberry Pi CM5 host (Cortex-A76), build +BAR2 +DMA, on BAR2. The PIO write ceiling is the host's, not the core's: the CM5 issues about 4.9 million writes a second at any size, so 4- and 8-byte writes reach 20 and 39 MB/s, not 41 and 62. DMA and 64-byte write-combined writes match the table within 3 %; DMA 176 MB/s (`dma_rate`), looping both ways at once as in the simulation. Reads one at a time are about 40 % slower (the CM5 adds about 1 µs to each); a CPU reading an array keeps about 4 reads in flight: 7.8 and 15 MB/s with 4 and 8 bytes, more than the table's. EP to host, a frame generator in front of the DMA writer held **181.71 MB/s** for 30 minutes: 327 GB, 0 bad frames ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

**Write-combined from user space.** On that board BAR2 was not prefetchable, so its 64-byte write-combined writes (182 MB/s, against 20 and 39 for 4 and 8 bytes) needed a kernel `ioremap_wc()` mapping. A BAR that is only RAM is prefetchable (BAR2, 64-bit): Linux gives user space `resource2_wc`, no driver needed ([details](2.rtl/8.dma/README.md#prefetchable-bar2-write-combined-writes-from-user-space)).

#### What 1 MB takes

Worked out from the rates above. Write-combined PIO on BAR2 works from user space ([how](2.rtl/8.dma/README.md#prefetchable-bar2-write-combined-writes-from-user-space)); on the board it matched the table.

| Host | Method | Bytes a packet | Host → EP | EP → host | Host's CPU |
|---|---|---|---|---|---|
| Linux | Firmware PIO (`PLUS_EDUBOS5`) | 8 | 1.5 s | 2.2 s | busy |
| Linux | Burst PIO | 8 | 16 ms | 180 ms | busy |
| Linux | Burst PIO, write-combined | 64 | 5.5 ms | 32 ms | busy |
| eduBOS5 | PIO | 128 | 74 ms | 160 ms | busy |
| Hardware | Burst PIO | 256 | 4.4 ms | 4.9 ms | free |
| any | **DMA** | 128 / 256 | **7 / 6 ms** | **7 / 6 ms** | **free** |

#### One packet or many: when DMA pays off

<div align="center"><img alt="Time for one transfer against its size, log scales, host to EP and EP to host. Linux PIO with 8 bytes is fastest at 8 bytes (1.5 and 1.4 µs, DMA 4.1 and 3.2); at 64 KB, DMA takes 400 and 470 µs, 8-byte PIO 1,060 and 11,500, 64-byte write-combined PIO 360 and streaming loads 2,100, eduBOS5 4,900 and 11,000" src="0.doc/2.rtl/dma-latency.svg" width="85%"></div>

- **For a packet or less, use PIO.** DMA's set-up and interrupt take longer than the data.
- **For many packets, use DMA.** It breaks even with 8-byte PIO at a few hundred bytes towards the EP, a few tens towards the host; with the host's software, at a few hundred bytes to a few KB.

The numbers behind the chart, how they were measured and what limits them: [8.dma](2.rtl/8.dma/README.md#one-transfer-short-or-long).

--------------------

# LiteX integration

<div align="center">
  <a href="https://github.com/enjoy-digital/litex"><img width="25%" alt="LiteX logo" src="0.doc/artwork/LiteX.logo.png"></a>
</div>

See [7.litex/README.md](7.litex/README.md)

--------------------

# Project Status

✅ done, 🟠 in progress, ⬜ to do, 🔭 Phase 2 (a future project). 🎁 **bonus**: beyond the original scope ([Bonus Features](#bonus-features)).

- ✅ Procure Test equipment, test fixtures, dev boards and accessories

- ✅ Create docs and diagrams that are easy to follow and comprehend
>- ✅ PIPE
>- ✅ RTL DLL and TL
>- ✅ SW
>- ✅ TB, Sim, VIP

- 🟠 Design, debug and manufacture two flavors of EP cards
> Given the high-speed nature of our design, we plan for two iterations:
>- ✅ M.2  **RevA**
>- ✅ "Slot" RevA: ULX5-PCIe-1x

>- ✅ M.2  **RevB**
>- 🟠 "Slot" RevB

- ✅ Develop opensource PHY with PIPE interface for GateMate SerDes
>- ✅ x1, **Gen1**
>- 🔭 x1, Gen2: Phase 2, a future project; the SerDes has trouble running at 5 Gbps

- ✅ Develop opensource RTL for PCIE EP **DLL function**, with PIPE interface
- ✅ Develop opensource RTL for PCIE EP **TL function**

- ✅ Create comprehensive co-sim testbench: [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM) and [openSERDES_BFM](https://github.com/chili-chips/openSERDES_BFM), with a protocol checker ([Simulation Architecture](#simulation-architecture))

- 🟠 Develop opensource PCIE EP Demo/Example for PIO access
> - 🟠 Software driver and TestApp: host tests in [6.test](6.test/README.md)
> - 🟠 Debug and bringup:
>   1. ✅ Raspberry Pi CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))
>   2. 🟠 Linux PC
>   3. 🟠 openPCIE's RC: Direct, then behind the switch
> - ✅ Line errors on the CM5: our TX went to electrical idle before the EIOS was out; fixed in `0919ae0`, no data corruption. The errors left went with the PLL calibration floor of 64: 35 of 35 loads clean ([1.phy](2.rtl/1.phy/README.md); [#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))

- 🎁 🟠 [Burst PIO](2.rtl/README.md#burst-pio-bar2-in-hardware): BAR2 in hardware, up to 256 bytes a TLP
> - ✅ Simulation: block bench and co-simulation
> - ✅ Board test on a Raspberry Pi CM5: BAR2 64-bit prefetchable, `resource2_wc` from user space ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))
> - ⬜ Board test with openPCIE's RC

- 🎁 🟠 [DMA](2.rtl/8.dma/README.md), LitePCIe-compatible: made for its Linux driver and `dma_test`, unchanged
> - ✅ 🎁 MSI; Bus Master Enable; 🎁 MPS and MRRS to the core
> - ✅ Tags and Completion reassembly
> - ✅ Reader, Writer, descriptor tables, LitePCIe registers in BAR0
> - ✅ Co-simulation: a model of LitePCIe's driver and `dma_test`, end to end
> - ✅ Timing closure with the DMA in
> - ✅ 🎁 Max_Payload_Size 256
> - ✅ 🎁 DLL retry buffer for several TLPs ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)): EP → host 3 times faster
> - ✅ Board test with LitePCIe's driver: Raspberry Pi CM5, 32-bit DMA window ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))
> - ✅ Board test of `PLUS_DMA_ADDR64` on a Raspberry Pi CM5 without the 32-bit DMA overlay: 4 of 4 loads, `dma_test` 0 errors, 176.2 MB/s; LitePCIe's driver needs a [one-line fix](2.rtl/8.dma/README.md#64-bit-addresses)

- ✅ Implement it all in GateMate, pushing through PNR and timing closure
> - ✅ Work with nextpnr/ProjectPeppercorn developers to identify and resolve issues

- 🎁 ✅ Artix-7 compatibility: the TRN user interface and `trn_compat` ([details](2.rtl/README.md#compatibility-goal-an-artix-7-endpoint-in-open-source))

- 🎁 ✅ Robust error handling: no data lost at a bit error rate of 3.6e-9 on a board ([board campaign](6.test/README.md#board-campaign-2026-12-10)); link counters

- 🎁 🟠 Port to LiteX: the LitePCIe PHY wrapper for GateMate, in review ([PR #60](https://github.com/chili-chips/openCologne-PCIE/pull/60))

- ⬜ Present project challenges and achievements at (minimum) two trade fairs or conferences (see [Community Outreach](#community-outreach))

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

**KiCad** turns electrical idea into a manufacturable board. **PrjPeppercorn**, with **Yosys** at its core, turns RTL into a loadable FPGA bitfile. **PeakRDL** turns our SystemRDL file into CSR RTL+headers+RegMap docs. **WaveCrux** greatly facilitates waveform decoding and viewing. But, that's not all -- Thank you all for these wonderful opensource tools.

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
  <a href="https://github.com/yosyshq"><img width="20%" alt="Yosys logo" src="0.doc/artwork/Yosys.logo.png"></a>
  <a href="https://github.com/YosysHQ/prjpeppercorn"><img width="20%" alt="prjpeppercorn logo: nextpnr for GateMate" src="0.doc/artwork/prjpeppercorn.logo.png"></a>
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

A project the community does not know about is not finished work. We spread the word through posts, presentations and conferences.

**Spotlight:** WaveCrux's first testimonial is ours. Martin Fink, Founder & CEO of Ferrite Engineering, [on LinkedIn, 2026-10-20](https://www.linkedin.com/posts/martin-robert-fink_fpga-pcie-opensource-share-7518323891514216448-T9rT): *"WaveCrux was great to work with. We asked for PCIe decoders, and within days we could read our simulation at the PIPE, Data Link and Transaction layers."* The decoders are open source, for everyone.

<div align="center">
  <a href="https://www.linkedin.com/posts/martin-robert-fink_fpga-pcie-opensource-share-7518323891514216448-T9rT"><img width="60%" alt="Martin Fink's LinkedIn post: WaveCrux's first testimonial, from the Chili.CHIPS team behind openPCIE and openCologne-PCIE" src="0.doc/artwork/wavecrux-testimonial.linkedin.png"></a>
</div>

A sampler of relevant posts:
- [2026-11-19, LinkedIn (Space Tech Expo)](https://lnkd.in/p/gEWy4Gix)
- [2026-11-04, LinkedIn (JanusHDL)](https://lnkd.in/p/geXDYbsq)
- [2026-10-17, LinkedIn (WaveCrux)](https://www.linkedin.com/posts/chili-chips_having-too-much-fun-cracking-ones-and-zeros-activity-7517129808020074496-Rmev?utm_source=share&utm_medium=member_desktop&rcm=ACoAAAJv-TcBSi_5ff0VNMrInrT-xg44YF3jnyU)
- [2026-09-17, LinkedIn (Tiny Tapeout)](https://www.linkedin.com/feed/update/urn:li:activity:7505843991876370432?commentUrn=urn%3Ali%3Acomment%3A%28activity%3A7505843991876370432%2C7505869378253578240%29&replyUrn=urn%3Ali%3Acomment%3A%28activity%3A7505843991876370432%2C7505896426162274304%29&dashCommentUrn=urn%3Ali%3Afsd_comment%3A%287505869378253578240%2Curn%3Ali%3Aactivity%3A7505843991876370432%29&dashReplyUrn=urn%3Ali%3Afsd_comment%3A%287505896426162274304%2Curn%3Ali%3Aactivity%3A7505843991876370432%29)
- [2026-06-23, LinkedIn (FPGA vendors)](https://www.linkedin.com/posts/andrew-e-wilson_its-fun-bringing-all-the-fpga-vendors-together-share-7475267075234607104-j50-)
- [2026-06-12, LinkedIn (FDF26)](https://www.linkedin.com/feed/update/urn:li:activity:7471157152074694656?commentUrn=urn%3Ali%3Acomment%3A%28activity%3A7471157152074694656%2C7471308573994557441%29&dashCommentUrn=urn%3Ali%3Afsd_comment%3A%287471308573994557441%2Curn%3Ali%3Aactivity%3A7471157152074694656%29)
- [2025-11-20, LinkedIn (Namaste FPGA)](https://www.linkedin.com/feed/update/urn:li:activity:7394569666557366272?commentUrn=urn%3Ali%3Acomment%3A%28activity%3A7394569666557366272%2C7397466385519448064%29&dashCommentUrn=urn%3Ali%3Afsd_comment%3A%287397466385519448064%2Curn%3Ali%3Aactivity%3A7394569666557366272%29)
- [2025-10-02, LinkedIn (announcement)](https://www.linkedin.com/feed/update/urn:li:activity:7379769413421559808)
- [2025-08-25, LinkedIn (pcievhost)](https://www.linkedin.com/feed/update/urn:li:ugcPost:7362742908170473473?commentUrn=urn%3Ali%3Acomment%3A%28ugcPost%3A7362742908170473473%2C7363111076936232962%29&dashCommentUrn=urn%3Ali%3Afsd_comment%3A%287363111076936232962%2Curn%3Ali%3AugcPost%3A7362742908170473473%29)

**Issues filed upstream** from this project, open and closed. Details of the open ones: their trackers in our [issues](https://github.com/chili-chips/openCologne-PCIE/issues).

| Tool / project | Issue | What | State |
|---|---|---|---|
| nextpnr | [nextpnr#1909](https://github.com/YosysHQ/nextpnr/issues/1909) | report utilization per hierarchy level | open |
| nextpnr | [nextpnr#1942](https://github.com/YosysHQ/nextpnr/issues/1942) | router2 diverges: overuse falls, then rises ([#28](https://github.com/chili-chips/openCologne-PCIE/issues/28)) | fixed for us by [nextpnr#1943](https://github.com/YosysHQ/nextpnr/pull/1943), OSS CAD Suite 2026-11-26 |
| nextpnr | [nextpnr#1732](https://github.com/YosysHQ/nextpnr/issues/1732) (comment) | router2 never clears one overused wire: two nets take it in turns | open |
| prjpeppercorn-test-cases | [#12](https://github.com/YosysHQ/prjpeppercorn-test-cases/issues/12) | offer: this design as a test case for their regression and QA runs | open |
| prjpeppercorn | [prjpeppercorn#42](https://github.com/YosysHQ/prjpeppercorn/issues/42) | expose nextpnr's `timing_opt` pass on GateMate (`-o timing-opt`), as openXC7 does for Xilinx ([timing closure](4.build/README.md#timing-closure-difficulties)) | open |
| nextpnr | [nextpnr#1954](https://github.com/YosysHQ/nextpnr/issues/1954) | a post-route critical-path pass for himbaechel, GateMate included | open |
| nextpnr | [nextpnr#1968](https://github.com/YosysHQ/nextpnr/issues/1968) | placement-aware register and logic replication, to replace our hand-made copies ([#38](https://github.com/chili-chips/openCologne-PCIE/issues/38)) | open |
| Yosys | [yosys#6587](https://github.com/YosysHQ/yosys/issues/6587) | register and logic replication by fanout, `max_fanout` ([#38](https://github.com/chili-chips/openCologne-PCIE/issues/38)) | open |
| prjpeppercorn | [prjpeppercorn#43](https://github.com/YosysHQ/prjpeppercorn/issues/43) | no CC_SERDES port timing: nextpnr ignores the SerDes ports, a timing PASS does not cover them ([#35](https://github.com/chili-chips/openCologne-PCIE/issues/35), TX_NEG workaround); same gap in [nextpnr#1882](https://github.com/YosysHQ/nextpnr/issues/1882) | open: Cologne Chip will add the timings |
| Yosys | [yosys#6500](https://github.com/YosysHQ/yosys/issues/6500) | `read_slang --best-effort-hierarchy`: a modport output the module never assigns (per-block build) | open |
| Yosys | [yosys#6566](https://github.com/YosysHQ/yosys/issues/6566) | no warning when `memory_libmap` adds fabric logic to emulate read-first (72 DFF, 76 LUT for the eduBOS5 register file; [workaround](4.build/README.md#block-ram-without-read-first)) | open |
| fpgacapZero | [fpgacapZero#89](https://github.com/lcapossio/fpgacapZero/issues/89) | GateMate support for its UART logic analyzer (GateMate has no user JTAG); we offer this design as the test vehicle ([#31](https://github.com/chili-chips/openCologne-PCIE/issues/31)) | open: a PR with `examples/gatemate_evb/` is welcome |
| Verilator | [verilator#9144](https://github.com/verilator/verilator/issues/9144) (comment) | `=== 'z` on a tristate net driven to 0 ([#17](https://github.com/chili-chips/openCologne-PCIE/issues/17)) | open |
| Verilator | [verilator#9347](https://github.com/verilator/verilator/issues/9347) | no lint for a variable used before its declaration (`tb_tl_top.sv`; [#25](https://github.com/chili-chips/openCologne-PCIE/issues/25)) | closed (fixed, `USEBEFOREDECL`, [verilator#9358](https://github.com/verilator/verilator/pull/9358)) |
| Verilator | [verilator#9448](https://github.com/verilator/verilator/issues/9448) | UNUSEDSIGNAL's "In instance" note names the wrong one of two instances that differ by parameters (`tb_dll_phy`; [#40](https://github.com/chili-chips/openCologne-PCIE/issues/40)) | closed (fixed 2026-12-02; in our Verilator since 2026-12-04) |
| Verilator | [verilator#9519](https://github.com/verilator/verilator/issues/9519) | no `ENUMVALUE` when an integral output port drives an enum (XSIM rejects it; `phy_vproc_rc.sv` now casts) | closed (fixed, [verilator#9536](https://github.com/verilator/verilator/pull/9536)) |
| Icarus Verilog | [iverilog#1969](https://github.com/steveicarus/iverilog/issues/1969) | a member of a struct parameter is rejected, then ivl aborts (`net_scope.cc:516`) (`tlp_rx` now takes `INIT_HDR`/`INIT_DATA`) | open |
| Icarus Verilog | [iverilog#1970](https://github.com/steveicarus/iverilog/issues/1970) | an interface port passed on to an instance: its members can no longer be read (`pcie_core`, `pcie_top`, `trn_top` read them into signals first) | open |
| Icarus Verilog | [iverilog#1961](https://github.com/steveicarus/iverilog/issues/1961) | an integral output port drives an enum without an error (XSIM rejects it; `phy_vproc_rc.sv` now casts) | open |
| Icarus Verilog | [iverilog#1957](https://github.com/steveicarus/iverilog/issues/1957) | an instance in a generate block takes no interface instance of its module (`hw_pio` in `pcie_core`; now instantiated always, our EP RTL runs on Icarus) | open |
| Icarus Verilog | [iverilog#1820](https://github.com/steveicarus/iverilog/issues/1820) | `unique if` / `priority if`: syntax error (eduBOS5; the Makefile hands Icarus plain-`if` copies) | open |
| Icarus Verilog | [iverilog#266](https://github.com/steveicarus/iverilog/issues/266) (comment) | unpacked structs (PeakRDL's `csr_pkg.sv`, which `4.build/MakefileCSR` now makes packed) | open |
| Icarus Verilog | iverilog#1703 | `?:` between values of one enum needs a cast ([#18](https://github.com/chili-chips/openCologne-PCIE/issues/18)) | open, as [iverilog#1048](https://github.com/steveicarus/iverilog/issues/1048) |
| Icarus Verilog | iverilog#1699 | an imported package constant in a `?:` port connection reads as z | closed (fixed, [iverilog#1702](https://github.com/steveicarus/iverilog/pull/1702)) |
| WaveCrux | [wavecrux#100](https://github.com/Ferrite-Engineering/wavecrux/issues/100), [#101](https://github.com/Ferrite-Engineering/wavecrux/issues/101), [#102](https://github.com/Ferrite-Engineering/wavecrux/issues/102), [#103](https://github.com/Ferrite-Engineering/wavecrux/issues/103), [#89](https://github.com/Ferrite-Engineering/wavecrux/issues/89) (comment), ours [#22](https://github.com/chili-chips/openCologne-PCIE/issues/22) | decoder row colors; type to filter the signal pickers; session decoder bindings, WCP item names and tabs; raw 8b/10b symbol lane; WCP load of a session | upstream: #102 closed (fixed in 1.2.0 and for 2.0; the rest is [#118](https://github.com/Ferrite-Engineering/wavecrux/issues/118) and [#119](https://github.com/Ferrite-Engineering/wavecrux/issues/119)), the others open; our tracker #22 closed |
| JanusHDL | [#59](https://github.com/chili-chips/openCologne-PCIE/issues/59) | 0.33.0: `--strict` rejects an enum field of a packed struct array element (`tlp_rx_dispatch`; `EP=rtl` stops at elaboration) | closed (fixed in 0.34.0) |
| JanusHDL | [#57](https://github.com/chili-chips/openCologne-PCIE/issues/57) | 0.30.0: an integral output port drives an enum without an error (XSIM rejects it) | closed (fixed in 0.33.0) |
| JanusHDL | [#1](https://github.com/chili-chips/openCologne-PCIE/issues/1) | 0.17.0: what simulates and what does not | closed |
| JanusHDL | [#2](https://github.com/chili-chips/openCologne-PCIE/issues/2) | performance against Verilator and Icarus | open |
| JanusHDL | [#30](https://github.com/chili-chips/openCologne-PCIE/issues/30) | 0.24.0: a constant function's local unpacked array has its dimensions swapped (our LCRC masks come out X) | closed (fixed in 0.25.0) |
| JanusHDL | [#24](https://github.com/chili-chips/openCologne-PCIE/issues/24) | 0.22.0: a hierarchical name with a select and a member names nothing | closed (fixed in 0.24.0) |

Numbers without a link were filed from an account that is no longer available. JanusHDL has no public tracker (closed source; it does not decrypt vendor IP such as AMD's `secureip`, so openPCIE runs it without the hard macro): its issues are in our repos, under the `JanusHDL` label ([here](https://github.com/chili-chips/openCologne-PCIE/issues?q=label%3AJanusHDL)).

Planned fairs and conferences:

| Venue | Cologne Chip presence |
|---|---|
| **[Electronica 2026, Munich](https://electronica.de/en)** | Booth very likely; conference track |
| **[Embedded World 2027, Nuremberg](https://www.embedded-world.de/en)** | Booth; conference track |
| **[FPGA Developer Forum 2027, CERN, Geneva](https://indico.cern.ch/category/17799)** | Sponsor; maybe a few presentation slots |
| **[FPGA Conference 2027, Munich](https://www.fpga-conference.eu)** | Sponsor; at least 2 presentation slots |

More venues welcome: please send your ideas!

--------------------

### Community Involvement

Want to help the opensource PCIE community grow? See [Contributions](CONTRIBUTING.md).

Need help? Ask ===> [![issues](https://badgen.net/github/open-issues/chili-chips/openCologne-PCIE?label=issues)](https://github.com/chili-chips/openCologne-PCIE/issues).

--------------------

### Future outlook

👍 Burst PIO in hardware (BAR2, `PLUS_BAR2_BURSTPIO`), MSI and [LitePCIe](https://github.com/enjoy-digital/litepcie)'s DMA (`PLUS_DMA`) are in.

Next: our core in LiteX, as a LitePCIe PHY ([#39](https://github.com/chili-chips/openCologne-PCIE/issues/39), in review: [PR #60](https://github.com/chili-chips/openCologne-PCIE/pull/60)), and the board tests with a Linux PC, then openPCIE's RC. Gen2 comes later, once the SerDes runs at 5 Gbps ([Future Development](2.rtl/README.md#future-development)).

Beyond that and ports to other FPGA families + ASICs, we are considering:

- a pure hardware endpoint: `PLUS_EDUBOS5 = 0`, without the CPU, is the default build now ([2.rtl](2.rtl/README.md#without-the-cpu-plus_edubos5--0)); it has run on a Raspberry Pi CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))
- hardware acceleration for AI, video, and general DSP compute workloads
- bolting our PCIE EP to [ztachip](https://github.com/ztachip/ztachip), to accelerate PC host Python
> Like AMD's PYNQ [DPUs](https://www.amd.com/en/products/adaptive-socs-and-fpgas/intellectual-property/dpu.html): algorithms mapped to hardware without RTL design. It would be the first open-source DPU co-processor, on our two cards.
- possibly also the SerDes HM building brick. Two opensource SerDes are in the works, in two process technologies, and more are likely to follow:
  - **130 nm SiGe BiCMOS**, the EU-based [IHP](https://www.ihp-microelectronics.com) [SG13G2](https://github.com/IHP-GmbH/IHP-Open-PDK): [BRICD](https://www.thebricd.org)'s Open-SERDES, with an open channel-to-GDS flow;
  - **180 nm CMOS**, GlobalFoundries [GF180MCU](https://github.com/google/gf180mcu-pdk). [wafer.space](https://wafer.space), who run shuttles on it, track that work and expect it in 6 to 9 months (as of October 2026).

--------------------

### GenAI

Our repo may contain elements of work facilitated by the modern GenAI tools <img alt="Claude" height="16" src="https://cdn.simpleicons.org/claude/D97757">, used under strict guidance and tight supervision of the blood-and-flesh developers, solely for reviews, as a second pair of eyes for QA and suggestions. That is read-only use, in line with [NLnet's GenAI policy v2.0](https://nlnet.nl/foundation/policies/generativeAI/2.0/). Work before October 20, 2026 followed the then-valid [v1.1](https://nlnet.nl/foundation/policies/generativeAI/1.1/). Rules for contributors: [GenAI](CONTRIBUTING.md#genai).

In the end, it is us, the human devs, who are fully responsible for any shortfalls you may uncover while tapping into repo resources.

--------------------
#### End of Document
