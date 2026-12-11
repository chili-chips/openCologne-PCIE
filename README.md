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

<div align="center">
  <img alt="openCologne-PCIE logo" width="30%" src="0.doc/artwork/openCologne-PCIE.hex.png">
</div>

- **Clearly layered and portable:**
  - SerDes PHY is the only Hard Macro (HM)
    - project RTL stack can move to other FPGA families and [OpenROAD](https://github.com/The-OpenROAD-Project) ASICs
  - Transaction layer interface compatible with Artix7 PCIE_2_1 HM
  - **`To our knowledge, the only open-source soft PCIE EP stack for GateMate built from scratch, from SerDes to SOC`**
    
- **End-to-End simulated:**
  - comes with unique opensource **Verification IP (VIP)**
  - four simulators: _Verilator, Icarus, JanusHDL, XSIM_ (our EP behind the Artix-7 PCIE_2_1 hard macro, in openPCIE)
  - best-in-class waveform viewers and protocol decoders: _WaveCrux_ suite
    
- **Hardware PCBs:**
  - two PCIE cards for GateMate: M.2 and "Slot"
  - capable of hosting (BOM variant) all three GateMate die packaging options (A1, A2, A4)
  - Plug-and-Play with 3rd-party carriers, including our opensource [PCIE Backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb/openpci2-backplane).

- **LiteX integration:**
  - planned through [LitePCIE](https://github.com/enjoy-digital/litepcie), contributing to an end-to-end, community-maintained _openCompute_ PCIE ecosystem.

- **Lab-tested for interoperability:**
  - with a Raspberry Pi CM5 host: PIO and DMA, 15 loads, then 44 more, without data corruption, also through line errors ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58), [the board campaign](#board-campaign-2026-12-10))
  - planned: the AMD/Xilinx Artix7 Root Complex, with and without a PCIE Gen2.1 Switch in the path (ASM1184e); a Linux PC
    
| Go to | For |
|---|---|
| [1.pcb](1.pcb/README.md) | EP card and test setup |
| [2.rtl](2.rtl/README.md) | RTL: PHY, PIPE, MAC, DLL, TL, TRN, SOC, DMA |
| [3.sw](3.sw/README.md) | EP firmware |
| [4.build](4.build/README.md) | Build flow |
| [5.sim](5.sim/README.md) | Test bench and VIP |
| [6.test](6.test/README.md) | Lab test from the host |
| [7.litex](7.litex/README.md) | LiteX integration |
| [CHANGELOG](CHANGELOG.md) | What changed, release by release (now: v0.2, release candidate) |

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

<div align="center">
  <img alt="PCIe EndPoint top-level stack" width="35%" src="0.doc/2.rtl/pcie-ep-top-stack.png">
</div>

### Design Blueprint: Minimal, yet functional PCIE EP core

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

### References:

- **[PCIE Primer](http://www.anita-simulators.org.uk/wyvernsemi/articles/pci_express.pdf) by Simon Southwell**

--------------------

# HW Architecture

### EP card: Intergalaktik ULX5M-M2

<div align="center">
  <a href="https://canva.link/vyykwt6k7odhs3t" target="_blank" rel="noopener"><img width="70%" alt="ULX5M-M2 promo video (click to watch with sound)" src="0.doc/1.pcb/Intergalaktik-ULX5M.png"></a>
</div>

The GateMate EP card is the [ULX5M-M2](1.pcb/README.md) by [Intergalaktik](https://intergalaktik.eu) and [Radiona](https://radiona.org), in M.2 form factor. Sources: [intergalaktik/ulx5m-m2](https://github.com/intergalaktik/ulx5m-m2).

### Test setup

<div align="center">
  <a href="https://www.canva.com/design/DAHXSTcjxEc/odZj_VbgU20EEeZ1zuJlJA/watch?utm_content=DAHXSTcjxEc&utm_campaign=designshare&utm_medium=link2&utm_source=uniquelinks&utlId=h8306e0024f" target="_blank" rel="noopener"><img width="70%" alt="openPCIE backplane intro video (click to watch)" src="0.doc/artwork/openPCIE-backplane.png"></a>
</div>

The card plugs into the [openPCIE backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb) ([more info](https://www.chili-chips.xyz/openpcie-backplane-put-your-fpga-in-control)), where the [openPCIE](https://github.com/chili-chips/openPCIE) Artix-7 is the RC. Two topologies:

1. **Direct:** our EP on the RC link.
2. **Behind Switch:** through the backplane's PCIE switch.

> Why test both: the EP takes its bus and device number from the Type 0 configuration writes it receives, and must return it in the Completer ID of every Completion. Direct, the bus number is often 1; behind the switch it is higher. A TL that hard-codes the bus number passes Direct and fails Behind Switch.

We also test with a PC and a Raspberry Pi as the host. So far the Raspberry Pi CM5 has run ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)), on its common REFCLK; the openPCIE RC and the PC are next. Details: [1.pcb/README.md](1.pcb/README.md).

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

A PCIE 2.1 EndPoint, Gen1 x1. ✅ yes, 🟠 partly, ❌ no. The full tables, layer by layer: [MAC](2.rtl/README.md#2-mac-physical-layer-to-pipe), [DLL](2.rtl/README.md#3-dll-dll_if), [TL](2.rtl/README.md#4-tl-trn_tx_if-trn_rx_if), [configuration space](2.rtl/README.md#5-type-0-configuration-space).

| Layer | Feature | | Notes |
|---|---|---|---|
| PHY | Gen1, x1 | ✅ | Gen2 is future work |
| PHY | Clock tolerance compensation | ❌ | common REFCLK only ([#26](https://github.com/chili-chips/openCologne-PCIE/issues/26)) |
| MAC | LTSSM | 🟠 | no L0s, L1, L2, Loopback, Compliance (Hot Reset and Disabled from the host: yes) |
| MAC | Scrambling, lane polarity inversion | ✅ | |
| DLL | Ack/Nak, LCRC, sequence numbers, replay | ✅ | retry buffer: 14 TLPs |
| DLL | Flow control: InitFC, UpdateFC | ✅ | |
| DLL | Power management DLLPs | ❌ | no ASPM, no L1 |
| TL | Memory Read and Write | ✅ | 3- and 4-DW headers; BAR0 32-bit; BAR2 64-bit prefetchable when it is only RAM |
| TL | Configuration Type 0 | ✅ | in RTL, no firmware needed |
| TL | I/O, Locked, AtomicOp, Configuration Type 1 | ❌ | Unsupported Request |
| TL | Messages | 🟠 | in: PME_Turn_Off, Set_Slot_Power_Limit; out: PME_TO_Ack, ERR_* |
| TL | Ordering, transmit credit gate | ✅ | 2.4.1, 2.6.1.1 |
| TL | Max_Payload_Size, Max_Read_Request_Size | ✅ | MPS 128 or 256; MRRS up to 512 |
| TL | ECRC, Traffic Classes, Virtual Channels | ❌ | TC0, VC0 |
| TL | Requests only with Bus Master Enable | ✅ | the SOC's and the DMA's |
| TL | Completion Timeout | 🟠 | the DMA's reads only |
| TL | User interface: TRN | ✅ | as Artix-7 `PCIE_2_1` (`trn_compat`) |
| Config | MSI | ✅ | one vector, 64-bit; no INTx, no MSI-X |
| Config | Power Management | 🟠 | D0, D3hot |
| Config | AER | ❌ | errors reported as ERR_* messages |
| Config | Vendor-Specific: [link counters](6.test/README.md#link-counters) | ✅ | errors, retrains, replays |
| Data | Singular PIO: BAR0, in hardware ([`hw_pio`](2.rtl/README.md#without-the-cpu-plus_edubos5--0), the default), or firmware (`PLUS_EDUBOS5`) | ✅ | 4 KB, aliased over the BAR |
| Data | [Burst PIO](2.rtl/README.md#burst-pio-bar2-in-hardware): BAR2, hardware | ✅ | 64 KB block RAM, no CPU; off by default (`PLUS_BAR2_BURSTPIO`) |
| Data | [DMA](2.rtl/8.dma/README.md): LitePCIe's | ✅ | its driver unchanged; an option (`PLUS_DMA`), run on a board |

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
| **Linux CPU**: a PC, a Raspberry Pi | 4 or 8 bytes | each load or store instruction becomes a packet of its own. Up to 64 bytes is possible, with a kernel driver that maps BAR2 write-combined |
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

> The DMA is off by default (`PLUS_DMA = 0`), to keep the default build small. It meets timing since 2026-12-02 ([with a recent nextpnr](4.build/README.md#tool-versions)), and has run on a board: a Raspberry Pi CM5 host, LitePCIe's driver and `dma_test` unchanged, 0 errors; on 2026-12-09, PIO and DMA traffic over 15 loads, no data corruption ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)). A host with RAM above 4 GB needs `PLUS_DMA_ADDR64`, or a 32-bit DMA window (on the CM5, `dtoverlay=pcie-32bit-dma-pi5`, as in those runs). `PLUS_DMA_ADDR64` without the overlay is not yet tested on the board.

More: [Burst PIO](2.rtl/README.md#burst-pio-bar2-in-hardware), [DMA](2.rtl/8.dma/README.md), [firmware](3.sw/README.md).

--------------------

# Access Performance for our core

<div align="center"><img alt="Throughput in MB/s, host to EP and EP to host. Linux CPU: Firmware PIO 0.50 and 0.25 with 4 bytes, 0.68 and 0.47 with 8; Burst PIO 41 and 3.2 with 4, 62 and 5.8 with 8, 178 and 31 with 64. Embedded eduBOS5: PIO 3.8 and 0.8 with 4 bytes, 13.5 and 6.1 with 128. Hardware bursts of 128 bytes: 205 and 182; of 256 bytes: 220 and 197. DMA with 128 bytes: 139 and 138; with 256 bytes: 173 and 170" src="0.doc/2.rtl/dma-throughput.svg" width="85%"></div>

- **On Linux, DMA is almost 3 times faster towards the EP than 8-byte PIO, and 30 times faster towards the host**, and the CPU is free.
- **With full packets back to back, Burst PIO and DMA are in the same class.** Both are hardware on the same link.
- **DMA is for long transfers.** For a packet or less, use PIO ([below](#one-packet-or-many-when-dma-pays-off)).
- **256-byte packets need the host to agree** (Max_Payload_Size; [how to check](2.rtl/8.dma/README.md#max_payload_size-128-or-256-bytes)).

### Every build: speed and size

Four options in [`top_pkg`](2.rtl/top_pkg.sv) pick the build. **The default has none of them**: the smallest build, and BAR0 already at hardware speed.

| Option | What it adds | Default |
|---|---|---|
| `PLUS_EDUBOS5` | the CPU and its firmware answer BAR0; without it, `hw_pio` and `msi_doorbell` do, in hardware | 0 |
| `PLUS_BAR2_BURSTPIO` | BAR2, Burst PIO in hardware | 0 |
| `PLUS_DMA` | LitePCIe's DMA | 0 |
| `PLUS_DMA_ADDR64` | 64-bit host addresses for the DMA, for hosts with RAM above 4 GB, such as a Raspberry Pi CM5 ([the cost](2.rtl/8.dma/README.md#64-bit-addresses)) | 0 |

A `hw_pio` can also hand the rest of its BAR to the user's logic on soc_if, and BAR1 can have one too (`PLUS_BAR1_PIO`): [the options](2.rtl/5.tlp/README.md#hw_pio-pio-in-hardware).

**Speed.** MB/s of data, host → EP / EP → host. Linux CPU: 4-, 8- and 64-byte accesses (64: write-combined; on BAR2 from user space, on BAR0 with a kernel driver). Bursts: hardware in the host, full packets of 128 or 256 bytes. Rounded to 3 digits. – : the build has no such access.

| CPU · BAR2 · DMA · DMA64 | BAR0, Linux CPU 4 · 8 · 64 B | BAR0, bursts 128 · 256 B | BAR2, Linux CPU 4 · 8 · 64 B | BAR2, bursts 128 · 256 B | DMA 128 · 256 B |
|---|---|---|---|---|---|
| **0 · 0 · 0 · 0 (default)** | **40.6/3.2 · 62/5.8 · 178/31** | **205/182 · 220/197** | – | – | – |
| 0 · 0 · 1 · 0 | 40.6/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | – | – | 139/138 · 173/170 |
| 0 · 0 · 1 · 1 | 40.6/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | – | – | 139/138 · 173/170 |
| 0 · 1 · 0 · 0 | 40.6/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | 41.2/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | – |
| 0 · 1 · 1 · 0 | 40.6/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | 41.2/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | 139/138 · 173/170 |
| 0 · 1 · 1 · 1 | 40.6/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | 41.2/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | 139/138 · 173/171 |
| 1 · 0 · 0 · 0 | 0.50/0.25 · 0.68/0.47 · 3.0/2.9 | –/5.7 · –/5.7 | – | – | – |
| 1 · 0 · 1 · 0 | 0.50/0.25 · 0.68/0.47 · 3.0/2.9 | –/5.7 · –/5.7 | – | – | 139/138 · 173/170 |
| 1 · 0 · 1 · 1 | 0.50/0.25 · 0.68/0.47 · 3.0/2.9 | –/5.7 · –/5.7 | – | – | 139/138 · 173/171 |
| 1 · 1 · 0 · 0 | 0.50/0.25 · 0.68/0.47 · 3.0/2.9 | –/5.7 · –/5.7 | 40.6/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | – |
| 1 · 1 · 1 · 0 | 0.50/0.25 · 0.68/0.47 · 3.0/2.9 | –/5.7 · –/5.7 | 40.6/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | 139/138 · 173/170 |
| 1 · 1 · 1 · 1 | 0.50/0.25 · 0.68/0.47 · 3.0/2.9 | –/5.7 · –/5.7 | 40.6/3.2 · 62/5.8 · 178/31 | 205/182 · 220/197 | 139/138 · 173/171 |

DMA64 rows: the DMA's buffers above 4 GB, so every DMA request has a 4-DW header; the rate is the same (the DMA does not fill the line).

With the CPU, BAR0 is the firmware on eduBOS5: about 90 µs for a 512-byte read, so its bursts are reads only. eduBOS5 as the *host* (openPCIE's Root Complex, not measured here): 3.8/0.8 MB/s with 4 bytes, 13.5/6.1 with 128.

**Size** on the CCGM1A1 (of 40,960 `CPE_LT` and `CPE_FF`, 64 `RAM_HALF`), and PCLK, target 31.25 MHz:

| CPU · BAR2 · DMA · DMA64 | `CPE_LT` | `CPE_FF` | `RAM_HALF` | PCLK, MHz | Yosys: cells, DFF, block RAM |
|---|---|---|---|---|---|
| **0 · 0 · 0 · 0 (default)** | **10,931 (27%)** | **3,231** | **10** | **37.22, pass** | **10,607, 3,231, 4 BRAM_40K + 2 BRAM_20K** |
| 0 · 0 · 1 · 0 | 14,933 (36%) | 4,205 | 18 | 39.99, pass | 14,277, 4,205, 4 + 4, 3 FIFO_40K |
| 0 · 0 · 1 · 1 | 15,623 (38%) | 4,398 | 22 | 34.97, pass | 14,771, 4,398, 4 + 4, 5 FIFO_40K |
| 0 · 1 · 0 · 0 | 13,267 (32%) | 3,618 | 36 | 38.18, pass | 12,034, 3,618, 4 + 28 |
| 0 · 1 · 1 · 0 | 17,391 (42%) | 4,592 | 44 | 31.58, pass | 15,825, 4,592, 4 + 30, 3 FIFO_40K |
| 0 · 1 · 1 · 1 | 18,273 (45%) | 4,785 | 48 | 37.96, pass | 16,461, 4,785, 4 + 30, 5 FIFO_40K |
| 1 · 0 · 0 · 0 | 12,738 (31%) | 3,998 | 18 | 35.47, pass | 12,253, 3,998, 8 + 2 |
| 1 · 0 · 1 · 0 | 16,703 (41%) | 4,973 | 26 | 33.20, pass | 15,970, 4,973, 8 + 4, 3 FIFO_40K |
| 1 · 0 · 1 · 1 | 17,658 (43%) | 5,166 | 30 | 37.20, pass | 16,633, 5,166, 8 + 4, 5 FIFO_40K |
| 1 · 1 · 0 · 0 | 15,141 (37%) | 4,385 | 44 | 37.50, pass | 13,804, 4,385, 8 + 28 |
| 1 · 1 · 1 · 0 | 19,207 (47%) | 5,360 | 52 | 36.40, pass | 17,513, 5,360, 8 + 30, 3 FIFO_40K |
| 1 · 1 · 1 · 1 | 20,016 (49%) | 5,553 | 56 | 32.96, pass | 18,113, 5,553, 8 + 30, 5 FIFO_40K |

DMA64 costs 690 to 955 `CPE_LT`, 193 FF and 4 `RAM_HALF` (descriptors 84 bits wide: a second FIFO_40K per table).

Speed measured 2026-12-07 (DMA64 rows 2026-12-08), size 2026-12-08. Speed: co-simulation of our RTL against openPCIE_BFM's Root Complex model, Gen1 x1 ([`5.sim/run-perf.sh`](5.sim/run-perf.sh)), Linux CPU at Max_Payload_Size 256. Size: [`run-synth.sh`, `run-pnr.sh`](4.build/README.md#utilization), Yosys 0.71+134 (`f960e972`), nextpnr-himbaechel 0.11.1-144 (`2b23279`), static placer, router2, seed 1, ULX5M-M2 pins. One seed: other seeds land a few MHz either way.

**On a board** (Raspberry Pi CM5 host, Cortex-A76; build 0 · 1 · 1 · 0, BAR2), the PIO write ceiling is the host's, not the core's: the CM5 issues about 4.9 million writes a second at any size, so 4- and 8-byte writes reach 20 and 39 MB/s, not 41 and 62. DMA and 64-byte write-combined writes match the table within 3 %. Reads one at a time are about 40 % slower (the CM5 adds about 1 µs to each); a CPU reading an array keeps about 4 reads in flight: 7.8 and 15 MB/s with 4 and 8 bytes, more than the table's.

**Write-combined from user space.** On that board BAR2 was not prefetchable, so its 64-byte write-combined writes (182 MB/s, against 20 and 39 for 4 and 8 bytes) needed a kernel `ioremap_wc()` mapping. A BAR that is only RAM is now prefetchable (BAR2, 64-bit): Linux gives user space `resource2_wc`, no driver needed ([details](2.rtl/8.dma/README.md#prefetchable-bar2-write-combined-writes-from-user-space)).

### What 1 MB takes

Worked out from the rates above. Write-combined PIO on BAR2 works from user space ([how](2.rtl/8.dma/README.md#prefetchable-bar2-write-combined-writes-from-user-space)); on the board it matched the table.

| Host | Method | Bytes a packet | Host → EP | EP → host | Host's CPU |
|---|---|---|---|---|---|
| Linux | Firmware PIO (`PLUS_EDUBOS5`) | 8 | 1.5 s | 2.2 s | busy |
| Linux | Burst PIO | 8 | 16 ms | 180 ms | busy |
| Linux | Burst PIO, write-combined | 64 | 5.5 ms | 32 ms | busy |
| eduBOS5 | PIO | 128 | 74 ms | 160 ms | busy |
| Hardware | Burst PIO | 256 | 4.4 ms | 4.9 ms | free |
| any | **DMA** | 128 / 256 | **6 ms** | **7 / 6 ms** | **free** |

### One packet or many: when DMA pays off

One transfer, from the host's first access until it knows the data has arrived, in µs:

| Direction | Method | 8 B | 128 B | 1 KB | 4 KB | 64 KB |
|---|---|---|---|---|---|---|
| Host → EP | Linux, Burst PIO, 8 B | **1.5** | 3.4 | 18 | 67 | 1,060 |
| | Linux, write-combined, 64 B | | **2.2** | **7.2** | **24** | **360** |
| | eduBOS5, 128 B | | 9.5 | 76 | 300 | 4,900 |
| | DMA | 4.1 | 5.8 | 11 | 30 | 400 |
| EP → host | Linux, Burst PIO, 8 B | **1.4** | 23 | 180 | 720 | 11,500 |
| | Linux, streaming loads, 64 B | | **4.1** | 33 | 130 | 2,100 |
| | eduBOS5, 128 B | | 21 | 170 | 670 | 11,000 |
| | DMA | 3.2 | 4.6 | **11** | **32** | **470** |

DMA rows: three register writes for the descriptor, the data, the MSI and the handler's register read; not the host's software, which adds microseconds or more. Bold: the fastest, or level with it.

- **For a packet or less, use PIO.** DMA's set-up and interrupt take longer than the data.
- **For many packets, use DMA.** It breaks even with 8-byte PIO at a few hundred bytes towards the EP, a few tens towards the host; with the host's software, at a few hundred bytes to a few KB.

> Simulated: our RTL at Gen1 x1 against openPCIE_BFM's Root Complex model. Board results: [above](#access-performance-for-our-core).

The exact numbers, how they were measured and what limits them: [8.dma](2.rtl/8.dma/README.md#performance-the-numbers-behind-the-chart).

--------------------

# SW Architecture

<div align="center">
 <img alt="EP firmware layers: application, PCIE driver, HAL, register map and startup, talking to the CSR block over the CPU memory bus, then through pcie_top, directly or behind the backplane switch, to the host Root Complex" src="0.doc/3.sw/sw-structure.drawio.png" width="100%">
</div>

The EP firmware runs bare-metal on the eduBOS5 RISC-V core of our GateMate SOC, in builds with `PLUS_EDUBOS5 = 1`. It answers the host's Memory requests (PIO); the soft TL answers the configuration requests. The default build has no CPU: it answers BAR0 in hardware (`hw_pio`). Hosts: see [Bringup](#bringup-debug-and-lab-validation); the openPCIE Artix-7 RC firmware enumerates our EP and runs the PIO write-read-validate test.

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

--------------------

# Bringup, Debug and Lab Validation

1) **openPCIE backplane:** the ULX5M-M2 card in an M.2 slot, the openPCIE Artix-7 as the RC: link up, enumeration, PIO write-read-validate, (a) Direct and (b) Behind Switch. Planned.
2) **PC:** enumeration and PIO from a Linux PC as the host. Planned.
3) **Raspberry Pi:** a Raspberry Pi CM5 as the host, with the ULX5-PCIe-1x card on the CM5's common REFCLK: done, PIO and DMA ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58), open for its line errors).

Loading the bitstream: [4.build](4.build/README.md#load-the-bitstream).

The lab test from the host, with what it measures and how: [6.test](6.test/README.md).

<div align="center">
  <img alt="The lab jig, 2026-11-24: a Raspberry Pi CM5 IO board with the ULX5M-M2 card in its M.2 slot, a Raspberry Pi Pico as the JTAG probe" width="49%" src="0.doc/1.pcb/test-results/serdes-test-jig---2026-11-24.jpg">
  <img alt="The lab jig, 2026-12-01: the ECP5 on the baseboard, the GateMate on the PCIE card" width="49%" src="0.doc/1.pcb/test-results/serdes-test-jig--2026-12-01--ECP5-on-Baseboard--GateMate-on-PCIE.jpg">
  <br><em>The lab jigs: the ULX5M-M2 card on a CM5 IO board, 2026-11-24 (left); the ECP5 on the baseboard and the GateMate on the PCIE card, 2026-12-01 (right)</em>
</div>

### How the lab loads and qualifies a bitstream
By @goran-mahovlic's lab ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)); the commands in [4.build](4.build/README.md#load-the-bitstream).

1. **Load:** openFPGALoader over a Raspberry Pi Pico running DirtyJTAG, built onto the card; into configuration RAM only, at 250 kHz, a bitstream packed with `gmpack --reset`. No power cycle between loads.
2. **Enumerate:** on the CM5, unbind and bind the PCIe controller (`brcm-pcie`), up to 3 times, until `lspci` shows `1397:cc00`.
3. **Same start every time:** before each load, a reference bitstream, a rebind and 300 s of rest.
4. **Measure:** 16 steps per load, 10 PIO (4-, 8- and 64-byte reads and writes, uncached and write-combined) and 6 DMA (`dma_test`, `dma_rate` both ways, MPS 256 and 128), with our link counters and the host's AER read every 0.2 s, and `lspci -vvv` of both ends after link-up, PIO and DMA.
5. **Qualify a release bitstream:** at least 2 seeds × 4 loads each, and its `CC_SERDES` configuration block compared byte for byte with a known-good bitstream (0 of 186 bytes differ).

### Board campaign, 2026-12-10
44 loads on a Raspberry Pi CM5 host, main `1762a03`, 2.5 GT/s x1, PIO and DMA in each: two builds (32-bit DMA, and `PLUS_DMA_ADDR64`), three placement seeds each, 132 `lspci -vvv` snapshots of both ends. By @goran-mahovlic ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

- 💪 **The error handling holds under real line errors.** On one placement our receiver saw up to 902 code errors in a load, a bit error rate up to 3.6e-9: over 3,000 times what the spec allows. The data came through whole all the same: `dma_test` 0 errors, 176.2 MB/s, the link at 2.5 GT/s x1 in every snapshot, and the host's AER clean. Each bad symbol becomes EDB (8.15.1), the DLL drops the TLP and Naks it, and the host replays it: the line errors cost a few replays, nothing more.
- **64-bit DMA addresses cost no throughput** on the board either: 176.2 MB/s with `PLUS_DMA_ADDR64` and without, as in simulation ([the cost](2.rtl/8.dma/README.md#64-bit-addresses)).
- **The errors come during traffic,** not only at link training: in one load at once after link-up, otherwise only once traffic ran.
- **The host's receiver is near clean:** its AER error status clear in all 132 snapshots; sampled every 0.2 s during traffic, one sample in 44 loads showed a bit.
- **The bit error rate is not yet shown to meet the spec.** A clean load proves below 1.5e-11 (95%, about 2.46e11 bits); the spec asks for 1e-12 (Base 4.3), which takes about 3e12 bits: one load with about 25 minutes of traffic. To do.

The errors come from one placement only (1 of 8 loads clean, against 18 of 20 for the other build and seeds), and only on our receiver, though nextpnr reported a timing PASS for every build.

> **`CC_SERDES` has no timing model at all today.** nextpnr times none of its ports, inputs or outputs, so a timing PASS says nothing about the paths between the SerDes and the fabric ([nextpnr#1882](https://github.com/YosysHQ/nextpnr/issues/1882), where Cologne Chip is adding the timings). Until it has one, every `CC_SERDES` port of the PCLK domain meets a falling-edge flop: half a clock from the SerDes's rising edge, wherever the placer puts it ([`pipe_top`](2.rtl/2.pipe/pipe_top.sv), [`phy_top`](2.rtl/1.phy/phy_top.sv); on the TX side since [#35](https://github.com/chili-chips/openCologne-PCIE/issues/35)).


#### References:
- [PCIE Utils](https://mj.ucw.cz/sw/pciutils)
- [Debug PCIE issues using 'lspci' and 'setpci'](https://adaptivesupport.amd.com/s/article/1148199?language=en_US)
- [fpgas.online: PCIE enumeration test](https://github.com/fpgas-online/fpgas.online-test-designs/blob/main/docs/tests/pcie-enumeration.md)

#### PCIE Protocol Analyzers:
- [PCIE Sniffing](https://ctf.re/pcie/experiment/linux/keysight/protocol-analyzer/2024/03/26/pcie-experiment-1)
- [Stark 75T Card](https://www.ebay.com/itm/396313189094?var=664969332633)
- [ngscopeclient](http://www.ngscopeclient.org/protocol-analysis)
- [PCI Leech](https://github.com/ufrisk/pcileech)
- [PCI Leech/ZDMA](https://github.com/ufrisk/pcileech-fpga/tree/master/ZDMA)
- [LiteX PCIE Screamer](https://github.com/enjoy-digital/pcie_screamer)
- [LiteX PCIE Analyzer](https://github.com/enjoy-digital/pcie_analyzer)
- [Wireshark PCIe Dissector](https://github.com/antmicro/wireshark-pcie-dissector)
- [PCIe Tool Hunt](https://scolton.blogspot.com/2023/05/pcie-deep-dive-part-1-tool-hunt.html)
- [An interesting PCIE tidbit: Peer-to-Peer communication](https://github.com/Xilinx/XRT/blob/master/src/runtime_src/doc/toc/p2p.rst). Also see [this](https://xillybus.com/tutorials/pci-express-tlp-pcie-primer-tutorial-guide-1)
- [NetTLP - An invasive method for intercepting PCIE TLPs](https://haeena.dev/nettlp)

--------------------

# LiteX integration

<div align="center">
  <a href="https://github.com/enjoy-digital/litex"><img width="25%" alt="LiteX logo" src="0.doc/artwork/LiteX.logo.png"></a>
</div>

See [7.litex/README.md](7.litex/README.md)

--------------------

# Project Status

- ✅ Procure Test equipment, test fixtures, dev boards and accessories

- ✅ Create docs and diagrams that are easy to follow and comprehend
>- ✅ PIPE
>- ✅ RTL DLL and TL
>- ✅ SW
>- ✅ TB, Sim, VIP

- 🟠 Design, debug and manufacture two flavors of EP cards
> Given the high-speed nature of our design, we plan for two iterations:
>- ✅ M.2  **RevA**
>- ✅ "Slot" RevA: ULX5-PCIe-2x

>- 🟠 M.2  **RevB**
>- ⬜ "Slot" RevB

- 🟠 Develop opensource PHY with PIPE interface for GateMate SerDes
>- ✅ x1, **Gen1**
>- ⬜ x1, Gen2: future work, the SerDes has trouble running at 5 Gbps

- 🟠 Develop opensource RTL for PCIE EP **DLL function**, with PIPE interface
- 🟠 Develop opensource RTL for PCIE EP **TL function**

- 🟠 Create comprehensive co-sim testbench

- 🟠 Develop opensource PCIE EP Demo/Example for PIO access
> - 🟠 Software driver and TestApp: host tests in [6.test](6.test/README.md)
> - 🟠 Debug and bringup: on a Raspberry Pi CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)); openPCIE's RC and a PC to come
> - ✅ Line errors on the CM5: our TX went to electrical idle before the EIOS was out; fixed in `0919ae0`, 4 of 5 loads clean on `main`, no data corruption ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))

- 🟠 [Burst PIO](2.rtl/README.md#burst-pio-bar2-in-hardware): BAR2 in hardware, up to 256 bytes a TLP
> - ✅ Simulation: block bench and co-simulation
> - ✅ Board test on a Raspberry Pi CM5: BAR2 64-bit prefetchable, `resource2_wc` from user space ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))
> - ⬜ Board test with openPCIE's RC

- 🟠 [DMA](2.rtl/8.dma/README.md), LitePCIe-compatible: made for its Linux driver and `dma_test`, unchanged
> - ✅ MSI, Bus Master Enable, MPS and MRRS to the core
> - ✅ Tags and Completion reassembly
> - ✅ Reader, Writer, descriptor tables, LitePCIe registers in BAR0
> - ✅ Co-simulation: a model of LitePCIe's driver and `dma_test`, end to end
> - ✅ Timing closure with the DMA in
> - ✅ Max_Payload_Size 256
> - ✅ DLL retry buffer for several TLPs ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)): EP → host 3 times faster
> - ✅ Board test with LitePCIe's driver: Raspberry Pi CM5, 32-bit DMA window ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))
> - ✅ Board test of `PLUS_DMA_ADDR64` on a Raspberry Pi CM5 without the 32-bit DMA overlay: 4 of 4 loads, `dma_test` 0 errors, 176.2 MB/s; LitePCIe's driver needs a [one-line fix](2.rtl/8.dma/README.md#64-bit-addresses)

- 🟠 Implement it all in GateMate, pushing through PNR and timing closure
> - 🟠 Work with nextpnr/ProjectPeppercorn developers to identify and resolve issues

- 🟠 Port to LiteX: the LitePCIe PHY wrapper for GateMate, in review ([PR #60](https://github.com/chili-chips/openCologne-PCIE/pull/60))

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

A sampler of relevant posts:
- [2026-11-19, LinkedIn (Space Tech Expo)](https://lnkd.in/p/gEWy4Gix)
- [2026-11-04, LinkedIn (JanusHDL)](https://lnkd.in/p/geXDYbsq)
- [2026-10-20, LinkedIn (Ferrite)](https://lnkd.in/p/g-yGBEU8)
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

Burst PIO in hardware (BAR2, `PLUS_BAR2_BURSTPIO`), MSI and [LitePCIe](https://github.com/enjoy-digital/litepcie)'s DMA (`PLUS_DMA`) are in. Next: our core in LiteX, as a LitePCIe PHY ([#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)), and the board tests with openPCIE's RC and a PC. Gen2 comes later, once the SerDes runs at 5 Gbps ([Future Development](2.rtl/README.md#future-development)).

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
