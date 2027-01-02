# RTL Architecture

<div align="center">
  <img alt="PCIe EndPoint top-level stack" width="35%" src="../0.doc/2.rtl/pcie-ep-top-stack.png">
</div>

### Partitioning: Recipe for slicing this monster into manageable pieces

<div align="center">
  <img alt="RTL blocks of the EndPoint: SOC, trn_bridge, soft TL+DLL+MAC, the DMA and BAR2 Burst PIO on the TL's streams, phy_top with pipe_top and the GateMate SerDes, its BFM below; SerDes analog knobs, power and PCB lines tuned by Intergalaktik" src="../0.doc/2.rtl/block-diagram.drawio.png" width="100%">
</div>

### Clock and Reset

Two clocks. `clk_aon` is the board clock (always on, 25 MHz on the ULX5M-M2, no PLL). It runs the reset sequencing and the SerDes register file. PCLK (31.25 MHz at Gen1) is the SerDes PLL clock itself (`PLL_FCNTRL = 6'h3A`), and runs everything from the MAC up to the SOC. Parameters set up the SerDes and start it and its PLL, on the chip and in simulation alike. Both ends share the slot's REFCLK, so no clock correction is needed ([why](2.pipe/README.md#clock-tolerance-compensation)).

Each reset is asserted asynchronously and released on its own clock, in a chain ([`clk_rst_gen.sv`](clk_rst_gen.sv)):
- `rst_pipe_n`: end of configuration (`CC_USR_RSTN`) and PERST#. PIPE Reset# and the SerDes PLL reset, the same in simulation and on the chip
- `mac_rst_n` (MAC, DLL, TL): held by `rst_pipe_n` (PERST#) and until the SerDes TX is out of reset (`phy_rdy`). The TL resets its parts on DL_Down itself, and keeps the InitFC credit limits it takes in DL_Init
- `core_rst_n` (`trn_bridge`, SOC): while the data link is up (`dll_up`); made in [`pcie_core.sv`](pcie_core.sv)

<div align="center">
  <img alt="Clocks and resets: the board clock is clk_aon for the reset chain root, rst_pipe_n; the SerDes PLL clock is PCLK; rst_pipe_n and phy_rdy (CC_SERDES TX_RESET_DONE_O) both hold mac_rst_n for MAC, DLL and TL, dll_up drives core_rst_n in pcie_core for trn_bridge and SOC" src="../0.doc/2.rtl/clk-rst.drawio.png" width="100%">
</div>

The diagram shows Gen1. Gen2 is [future work](#future-development); its clocks would be:

| Clock | Gen1 (default) | Gen2 |
|---|---|---|
| Line rate | 2.5 Gb/s | 5 Gb/s |
| `PLL_OUT_DIVSEL` | 1 | 0 |
| PCLK = `PLL_CLK_O` (64-bit PIPE, 8 symbols per clock) | 31.25 MHz | 62.5 MHz |
| REFCLK | 100 MHz | 100 MHz |
| `clk_aon` (board clock) | 25 MHz on the ULX5M-M2 (10 MHz on the GateMate EVB) | the same |

### Compatibility goal: an Artix-7 EndPoint, in open source

To its user, our EP looks like the AMD Artix-7 EP: the `PCIE_2_1` hard macro in 64-bit EndPoint mode, cut to the features this core supports.

- **The TL's user side is AXI-Stream (`axis_if`), as the AXI wrapper of `PCIE_2_1`**: the handshakes of its TRN, only the signals we use, with the BAR hit in tuser. [`trn_compat`](5.tlp/trn_compat.sv) maps it to TRN for logic written for the hard macro, and lists what is missing ([mapping](5.tlp/README.md#trn-mapping)). The SOC's AXI-Stream interface stays as it is.
- The soft TL answers configuration requests itself, as the hard macro does.
- When in doubt, [UG477](../0.doc/2.rtl/ug477_7Series_IntBlock_PCIe.pdf) decides.

### Porting plan: openPCIE → openCologne-PCIE

[openPCIE](https://github.com/chili-chips/openPCIE) (Root Complex, Artix-7) and openCologne-PCIE (EndPoint, GateMate) are twins. We keep the openPCIE structure and replace only what is vendor-specific:

| openPCIE (Artix-7 RC) | openCologne-PCIE (GateMate EP) |
|---|---|
| `PCIE_2_1` hard macro: TL, DLL, LTSSM, MAC | soft RTL of our own: MAC/LTSSM ([3.mac](3.mac)), DLL ([4.dll](4.dll)) and TL ([5.tlp](5.tlp)) |
| `phy_top`: `mac2phy` + GTP wrapper + `GTPE2` hard macros | `phy_top`: [`pipe_top`](2.pipe) + one `ccfpga_serdes` ([1.phy](1.phy)): `CC_SERDES` behind it on the chip, the open [SerDes BFM](https://github.com/chili-chips/openSERDES_BFM) (submodule `1.phy/2.openSERDES_BFM`) in simulation |
| `trn_bridge`, `trn_if`, `axis_if`, `cfg_if`, `pcie_pkg` | the same ([6.trn_bridge](6.trn_bridge), [5.tlp](5.tlp)). `pcie_pkg` is merged into our `tl_pkg`; `trn_if` is replaced by `axis_if` streams ([`trn_compat`](5.tlp/trn_compat.sv) maps them back to TRN), and `trn_bridge` sits on them instead of `PCIE_2_1` |
| SOC `soc_top` + PeakRDL CSR | the same ([7.soc](7.soc)), with an Rx window that takes any TLP, as an EP must see Memory requests |
| eduBOS5 RISC-V core | copied unchanged from the [eduBOS5 repo](https://github.com/chili-chips/eduBOS5) ([`7.soc/CPU.eduBOS5`](7.soc/CPU.eduBOS5)); the CPU comparison, formal proofs and WaveCrux views are in its [README](https://github.com/chili-chips/eduBOS5/blob/main/2.rtl/2.eduBOS5/README.md) |
| co-sim VIP: VProc, pcieVHost as the EP, rv32 ISS | the same in [5.sim](../5.sim), pcieVHost as the RC; upstream copies in [`5.sim/vip`](../5.sim/vip/README.md) |
| C firmware: the RC enumerates and tests the EP | C firmware: the EP answers the host's Memory requests |

Only the C firmware changes role. Everything is open source.

#### References:
- [PCIE Primer](../0.doc/pcie-primer.Simon-Southwell.pdf) by Simon Southwell ✔
- [PCIE Technology Rev3.0 (MindSharePress2012)](https://github.com/chili-chips/openCologne-PCIE/blob/main/0.doc/PCIE-Technology3-0---MindSharePress2012.pdf)
- [PCIE Base Spec Rev2.1](https://github.com/chili-chips/openCologne-PCIE/blob/main/0.doc/PCIE-base-spec.Rev2-1.pdf)
- [openPCIE Controller WhitePaper](https://www.mdpi.com/2076-3417/16/7/3409)
- [GateMate FPGA Datasheet, DS1001](../0.doc/0.Cologne-Chip/ds1001-GateMate-datasheet.Nov2026.pdf) by Cologne Chip, November 2026
- [GateMate FPGA Primitives Library, UG1001](../0.doc/0.Cologne-Chip/ug1001-GateMate-primitives-library.Mar2025.pdf) by Cologne Chip, March 2025: `CC_DFF`, `CC_BUFG`, `CC_USR_RSTN`, `CC_SERDES`; its [attachment](../0.doc/0.Cologne-Chip/ug1001-GateMate-primitives-library-attachment.Mar2025.zip) has `CC_SERDES` instance templates
- [GateMate High-Speed Transceiver (SerDes)](../0.doc/0.Cologne-Chip/GateMate-SerDes.FPGAconf2025.pdf) by Patrick Urban, Cologne Chip, FPGAconf 2025
- [GateMate Integrated Logic Analyzer, UG1005](../0.doc/0.Cologne-Chip/ug1005-GateMate-ILA.Aug2025.pdf) by Cologne Chip, August 2025: on-chip debug
- All Cologne Chip documents: [0.doc/0.Cologne-Chip](../0.doc/0.Cologne-Chip)
- [fpgacapZero](https://github.com/lcapossio/fpgacapZero) (fcapz, Apache-2.0) by Leonardo Capossio, bard0 design: open-source, vendor-agnostic FPGA debug cores (logic analyzer, I/O, JTAG/UART bridges). Its UART logic analyzer is being ported to GateMate with this design ([#31](https://github.com/chili-chips/openCologne-PCIE/issues/31))
- [Inside GateMate: Analysis and Benchmarking of a New FPGA Architecture](https://ieeexplore.ieee.org/document/11322434) by Tarik Ibrahimović and Nedim Osmić, ICM 2025
- [7 Series FPGAs Integrated Block for PCI Express, UG477](../0.doc/2.rtl/ug477_7Series_IntBlock_PCIe.pdf) by AMD/Xilinx: the user interface (TRN / AXI-Stream, configuration space) our EP reproduces
- [USB 3 implementation on GateMate](https://videos.cern.ch/record/3025766), CERN FPGA Developers' Forum 2026: best-talk award, funded by NLnet
- [pci_eerie, GateMate port](https://github.com/goran-mahovlic/pci_eerie/tree/gatemate-w16/gatemate) by Goran Mahovlić: the other open-source PCIE EP on GateMate, a port of [regymm pci_eerie](https://github.com/regymm/pci_eerie). Gen1 x1 on a 64-bit PIPE at 31.25 MHz (`EERIE_W8`), timing closed on the CCGM1A1 and enumerated on the ULX5M-M2; Gen2 on a 128-bit PIPE, also at 31.25 MHz (`EERIE_W16`). Its README lists each timing fix with its measured effect. It verifies against our [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM) and [openSERDES_BFM](https://github.com/chili-chips/openSERDES_BFM)
- [Rivet](https://github.com/muhammedoney/pcierivet) (Apache-2.0) by muhammedoney: an open-source PCIE soft controller for AMD/Xilinx FPGAs (EP, RC and switch ports, x1 to x4) on the vendor GTY transceivers, through a PIPE wrapper. Gen4 x4 in simulation (Questa UVM); not yet on a board

  
#### Examples:

Proprietary PCIE Core for Xilinx 7Series FPGA devices
  - [Xilinx UG477 7series PCIE HM - User Guide](https://docs.amd.com/v/u/en-US/ug477_7Series_IntBlock_PCIe) ✔
  - [Xilinx PG054 7series PCIE HM - Product Guide](https://www.xilinx.com/support/documents/ip_documentation/pcie_7x/v3_3/pg054-7series-pcie.pdf)
  - [Xilinx DS821 7series PCIE HM - Datasheet](https://docs.xilinx.com/v/u/en-US/ds821_7series_pcie)
> The Xilinx 7-series PCIE Hard Macro (HM) does all we need and more (root complex mode, several lanes). It shows how much an open-source alternative must do.
>
> Below: open-source **applications** built around vendor PCIE HMs, such as this _pcie_7x_ core.
> - [regymm pcie_7x](https://github.com/regymm/pcie_7x)
> - [LiteFury pcie_7x](https://github.com/hdlguy/litefury_pcie)
> - [wavelet-lab pcie_7x wrappers, with DMA](https://github.com/wavelet-lab/usdr-fpga/tree/main/lib/pci)
> - [Wupper DMA for Xilinx PCIE HMs](https://gitlab.nikhef.nl/franss/wupper)
> - [Alex's wrappers for Xilinx and Altera PCIE HMs, with DMA](https://github.com/alexforencich/verilog-pcie)
> - [LitePCIE wrappers for vendor (Xilinx, Gowin, Lattice, ...) PCIE HMs](https://github.com/enjoy-digital/litepcie)
>
> A common mix-up: these are not open-source PCIE cores. They show how to use proprietary ones. Ours is the first open-source PCIE EP core for GateMate, and the only one built from scratch. It has also set off parallel work, such as regymm's pci_eerie, plug-and-play compatible with the Xilinx `PCIE_2_1` HM, and its GateMate port ([above](#references)).

---
# PIO MemWr/Rd signalling flow: a walkthrough

Here is how a PIO write and a PIO read cross today's stack, layer by layer. Details: [MAC](3.mac/README.md), [DLL](4.dll/README.md), [TL](5.tlp/README.md), [TRN bridge](6.trn_bridge/README.md), [SOC](7.soc/README.md).

## (i) Reception of a `MemWr` Request

A `Posted` transaction: no response.

| Layer | RX: the MemWr comes in | TX: what goes back |
|---|---|---|
| SerDes + PHY | 8b/10b decode, RX buffer, comma alignment; `pipe_top` hands the words to the MAC on `pipe_if` | |
| MAC | descrambles, follows the ordered sets, passes the words to the DLL | scrambles the DLL's Ack and UpdateFC DLLPs; inserts SKP ordered sets |
| DLL | finds STP, checks LCRC and sequence number, strips the framing, hands the TLP to the TL on `dll_if` | schedules an Ack for it |
| TL | checks the TLP (Malformed, Receiver Overflow), queues it as posted, decodes the BAR0 hit | an UpdateFC-P once the TLP has left its queue |
| `trn_bridge` | the TL's RX to `m_axis_rx`, with the BAR hit | |
| SOC | the firmware writes its PIO memory | |

## (ii) Reception of a `MemRd` Request and Completion

A `Non-posted` transaction: the requester waits for a `Completion`.

| Layer | RX: the MemRd comes in | TX: the CplD goes back |
|---|---|---|
| SerDes, PHY, MAC, DLL | as for the MemWr | MAC: scrambling, SKP; SerDes: 8b/10b, serializer |
| DLL | as for the MemWr | sequence number, LCRC, STP/END; holds the CplD in its retry buffer until Acked, replays it on a Nak |
| TL | queues it as non-posted; `tlp_rx_dispatch` takes it only after every posted TLP received before it | the TX buffer takes the CplD whole; `tlp_tx` sends it when the link partner has the credits |
| `trn_bridge` | the TL's RX to `m_axis_rx`, with the BAR hit | `s_axis_tx` to the TL's TX, throttled by `tx_free` |
| SOC | the firmware reads its PIO memory | builds the CplD: Completer ID from `cfg`, Requester ID and Tag of the MemRd |

Configuration requests stop in the TL: `config_space` answers them and `cpl_gen` builds the completion. So do Unsupported Requests.

## (iii) Packets that make it all possible

A TLP carries the request or completion; the DLL frames it with a sequence number and LCRC. DLLPs are the DLL's own traffic: flow control (InitFC, UpdateFC) and the Ack or Nak of each TLP. The TLP headers below are the 3-DW ones of the walkthrough. Details: [Packet Structures](4.dll/README.md#packet-structures), [Ack/Nak](4.dll/README.md#acknak).

<table align="center">
  <tr><th colspan="2">TLP, as the DLL frames it</th></tr>
  <tr><td colspan="2" align="center"><img alt="TLP framing: STP, 12-bit sequence number, TLP of 12 to 4112 bytes, 4-byte LCRC, END, PAD" src="4.dll/0.doc/TLP_structure.png" width="75%"></td></tr>
  <tr><th>DLLP: flow control (InitFC1, InitFC2, UpdateFC)</th><th>DLLP: Ack / Nak</th></tr>
  <tr>
    <td><img alt="Flow-control DLLP: type, VC, HdrFC, DataFC, 16-bit CRC; type codes for InitFC1, InitFC2 and UpdateFC" src="4.dll/0.doc/DLLP_structure.png" width="100%"></td>
    <td><img alt="Ack/Nak DLLP: type (00h Ack, 10h Nak), reserved, 12-bit AckNak_Seq_Num, 16-bit CRC" src="4.dll/0.doc/AckNak_structure.png" width="100%"></td>
  </tr>
  <tr><th>TLP header: request (MWr32, MRd32)</th><th>TLP header: completion (CplD)</th></tr>
  <tr>
    <td><img alt="3-DW request header, byte 0 of every DW in [31:24]: H0 Fmt, Type, TC, TD, EP, Attr, Length; H1 Requester ID, Tag, Last and 1st DW byte enables; H2 Address[31:2]" src="5.tlp/0.doc/tlp_header_request.drawio.png" width="100%"></td>
    <td><img alt="3-DW completion header: H0 as for a request; H1 Completer ID, Status, BCM, Byte Count; H2 Requester ID, Tag, Lower Address" src="5.tlp/0.doc/tlp_header_completion.drawio.png" width="100%"></td>
  </tr>
</table>

---
# Walkthrough interfaces: Layer by layer

The layers in the order of the [stack diagram](../0.doc/2.rtl/pcie-ep-top-stack.png), from the PIPE up: each interface, and the layer above it.

## 1) PIPE (pipe_if)
64-bit PIPE between the MAC and our PHY (`pipe_top`, `phy_top`). See [2.pipe](2.pipe/README.md) and [1.phy](1.phy/README.md).

## 2) MAC: Physical Layer to PIPE

#### Ordered sets

| Ordered set | RX | TX | Notes |
|---|---|---|---|
| TS1, TS2 | ✅ | ✅ | Link and Lane numbers as numbers or PAD |
| SKP | ✅ | ✅ | sent every 1180-1538 symbol times; a SKP waits for a packet starting on the same edge ([#6](https://github.com/chili-chips/openCologne-PCIE/issues/6), fixed); outside L0 at an ordered-set boundary, two SKP ordered sets in the word, no empty word ([#7](https://github.com/chili-chips/openCologne-PCIE/issues/7), fixed); RX: the DLL ignores what is between packets ([#8](https://github.com/chili-chips/openCologne-PCIE/issues/8)) |
| Logical idle | ✅ | ✅ | in Configuration.Idle and Recovery.Idle; RX counts 8 D0.0 data symbols in a row, descrambled, as Idle data ([#33](https://github.com/chili-chips/openCologne-PCIE/issues/33), fixed) |
| Electrical Idle (EIOS) | ❌ | ✅ | TX: before electrical idle, in Hot Reset and Disabled. RX: decoded (`mac_rx` `os.eios`), used in Disabled; elsewhere the PHY's electrical idle. No speed change, no low-power states |
| FTS | ❌ | ❌ | no L0s |
| Compliance pattern | ❌ | ❌ | |

#### Other

| Feature | Support | Notes |
|---|---|---|
| LTSSM | partial | Detect, Polling (Active, Configuration), Configuration (all but Lanenum.Wait, unused at x1), L0, Recovery (RcvrLock, RcvrCfg, Idle), Hot Reset and Disabled as the host directs them. No Polling.Compliance, L0s, L1, L2 or Loopback |
| Speed | Gen1 | no Recovery.Speed |
| Scrambling | ✅ | data symbols only, reset by COM; Disable Scrambling (TS Training Control bit 3) from two consecutive TS2 in Configuration.Complete, held until Detect, both ways ([#10](https://github.com/chili-chips/openCologne-PCIE/issues/10), fixed) ([3.mac](3.mac/README.md#scrambling)) |
| Lane polarity inversion | ✅ | detected in Polling, `RxPolarity` to the PHY |
| Lane reversal | — | x1 |
| Clock tolerance compensation | not needed | common REFCLK: the clocks are synchronous ([why](2.pipe/README.md#clock-tolerance-compensation), [#26](https://github.com/chili-chips/openCologne-PCIE/issues/26) closed) |

## 3) DLL (dll_if)

More in the [DLL README](4.dll/README.md): [packet structures](4.dll/README.md#packet-structures), [Ack/Nak](4.dll/README.md#acknak), [DL Init FSM](4.dll/README.md#dll-init-fsm), [flow-control initialization](4.dll/README.md#flow-control-initialization), [retry buffer](4.dll/README.md#retry-buffer).

#### DLLP generation and reception

| DLLP | RX | TX | Notes |
|---|---|---|---|
| InitFC1, InitFC2 | ✅ | ✅ | P, NP, Cpl; credits from the TL's `INIT_*`; repeated back to back ([#5](https://github.com/chili-chips/openCologne-PCIE/issues/5)) |
| UpdateFC | ✅ | ✅ | on the TL's request, and about every 30 µs (29.98) |
| Ack, Nak | ✅ | ✅ | an Ack goes out as soon as it is scheduled: no AckNak latency timer yet; one Nak until a good TLP (`NAK_SCHEDULED`, [#44](https://github.com/chili-chips/openCologne-PCIE/issues/44)) |
| PM_Enter_L1, PM_Enter_L23, PM_Active_State_Request_L1, PM_Request_Ack | ❌ | ❌ | no power management |
| Vendor specific | ❌ | ❌ | |

#### Other

| Feature | Support | Notes |
|---|---|---|
| Framing: STP ... END (TLP), SDP ... END (DLLP) | ✅ | |
| LCRC (32-bit), DLLP CRC (16-bit) | ✅ | |
| Sequence numbers, duplicates | ✅ | a duplicate TLP is Acked and dropped |
| Retry buffer | ✅ | 14 slots in block RAM, sent back to back ahead of their Acks ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)) |
| Back-to-back TLPs | ✅ | an STP right after an END is taken ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)) |
| Nullified TLPs | ✅ | a TLP ended with EDB and its inverted LCRC is dropped, no Nak ([#29](https://github.com/chili-chips/openCologne-PCIE/issues/29)) |
| Replay on Nak | ✅ | |
| Replay timer | ✅ | `REPLAY_TIMER` and `REPLAY_NUM`, which asks the LTSSM to retrain ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3)); an Ack of a TLP never sent is ignored, a Data Link Protocol Error |
| Errors to the TL | ✅ | Receiver Error, Bad TLP, Bad DLLP, replay errors, Data Link Protocol Error ([#13](https://github.com/chili-chips/openCologne-PCIE/issues/13)) |
| DL Init FSM | ✅ | `DL_Inactive` → `DL_Init` (`DL_INITFC1`, `DL_INITFC2`) → `DL_Active` |
| 🎁 Error injection | ✅ | an option (`PLUS_ERR_INJ`): one TLP in N sent with an LCRC bit flipped, or an LCRC symbol sent as an invalid 8b/10b code, first transmission only; set in the Vendor-Specific Capability ([6.test](../6.test/README.md#error-injection)); simulated, and on a Raspberry Pi CM5 (2026-12-21) |

TLPs go between TL and DLL on AXI-Stream (`axis_if`). The TL starts a TLP only while `tready` is high, and marks the last word of an odd-DW TLP with tkeep `0Fh`.

## 4) TL (axis_if)
The user side of the TL: 64-bit TLP beats on two `axis_if` streams, the handshakes of the TRN bus of the Artix-7 `PCIE_2_1` hard macro ([mapping](5.tlp/README.md#trn-mapping)).

#### TLP generation and reception

| TLP | RX | TX | Notes |
|---|---|---|---|
| Memory Read, 32- and 64-bit address | ✅ on a BAR hit: BAR0 to `hw_pio` (default) or the SOC (`PLUS_EDUBOS5`), BAR2 to Burst PIO | partial: from the SOC | a miss gets an Unsupported Request completion. SOC requests need Bus Master Enable (one at the head is dropped while it is clear) and pass through unchecked. The DMA has its own tags, Completion Timeout and checks ([8.dma](8.dma/README.md#when-a-read-fails)). 64-bit addresses: see [Memory request headers](#other-2) |
| Memory Write, 32- and 64-bit address | ✅ on a BAR hit, as Memory Read | ✅ from the SOC | a miss is discarded, Unsupported Request; a poisoned MWr to BAR0 is discarded, Non-Fatal (Poisoned TLP Received) |
| Memory Read Locked | Unsupported Request | ❌ | completed as CplLk |
| I/O Read, I/O Write | Unsupported Request | ❌ | legacy |
| Configuration Type 0 | ✅ answered by the TL | — | function 0; another function gets Unsupported Request |
| Configuration Type 1 | Unsupported Request | — | RCs and switches only |
| AtomicOp | Unsupported Request | ❌ | |
| Messages | PME_Turn_Off, Set_Slot_Power_Limit; others discarded or Unsupported Request | PME_TO_Ack, ERR_COR, ERR_NONFATAL, ERR_FATAL | no legacy interrupts |
| Cpl, CplD | ✅ with `PLUS_DMA` to the DMA, each checked against its request; else to the SOC, unchecked, a poisoned one unflagged. A poisoned one sets Detected Parity Error | ✅ from the TL (configuration, Unsupported Request) and the SOC (its reads) | |

#### Other

| Feature | Support | Notes |
|---|---|---|
| TLP header decode and build | ✅ | 3 DW and 4 DW, through the `tl_pkg` structs |
| Singular PIO (RISC-V) | ✅ | MemWr of up to Max_Payload_Size (128 or 256 bytes) and MemRd to BAR0, served by `hw_pio` (default) or the firmware (`PLUS_EDUBOS5` = 1); a MemRd's CplDs split at the 128-byte Read Completion Boundary. Tested by the host's multi-DW mix (`TL.CPL-FIELDS`, `TL.ORDER`) |
| Burst PIO (hardware) | ✅ | `PLUS_BAR2_BURSTPIO`: BAR2 is 4 KB of block RAM (`BAR2_RAM_KB`) aliased over its 64 KB (`BAR2_SIZE_BITS`), served by a [`hw_pio`](5.tlp/hw_pio.sv) at one 64-bit beat a PCLK, no CPU; MemRd up to Max_Read_Request_Size, CplDs of up to Max_Payload_Size |
| DMA | ✅ | `PLUS_DMA`, LitePCIe's DMA, off by default ([below](#dma-the-ep-moves-the-data), [#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)) |
| Max_Payload_Size | ✅ | 128 and 256 bytes, as the host sets it ([how to check, and why 256](8.dma/README.md#max_payload_size-128-or-256-bytes)) |
| Max_Read_Request_Size | ✅ | the DMA splits its MRd at the MRRS the host sets: 128, 256 or 512 bytes (`dma_tags`: a 2 KB buffer, one slot of MRRS a read; reads of 256 at most with `PLUS_MPS512B`) |
| BARs | ✅ | BAR0 (and BAR1 with `PLUS_BAR1_PIO`): 32-bit, non-prefetchable. BAR2 with `PLUS_BAR2_BURSTPIO`: 64-bit and prefetchable when it is only RAM (`BAR2_PF`; a prefetchable BAR must be 64-bit, 7.5.2.1), else 32-bit, non-prefetchable ([prefetchable BAR2](5.tlp/README.md#hw_pio-pio-in-hardware)) |
| PIO accesses | ✅ | 4 bytes, 8 bytes, and bursts up to a full TLP (Max_Payload_Size). This is data width; a BAR's 32 or 64 bits is address width ([the difference](8.dma/README.md#8-byte-accesses-and-32-bit-bars-data-width-is-not-address-width)) |
| Memory request headers | ✅ | 3 DW and 4 DW. A 4-DW one must have Address[63:32] = 0 to hit a 32-bit BAR, and equal to BAR3 to hit a 64-bit BAR2 |
| Bus and Device Number capture | ✅ | on every Type 0 configuration write to function 0; Completer ID and Requester ID |
| Ordering | ✅ | posted TLPs pass a waiting non-posted one, never the reverse; on the way out, a read without credit steps aside ([5.tlp](5.tlp/README.md#transmit-path)) |
| Flow control | ✅ | transmit gating per 2.6.1.1; an UpdateFC on every credit release |
| ECRC | ❌ | a digest is counted in the length, not checked |
| Traffic Classes, Virtual Channels | ❌ | TC0, VC0 |
| Error handling | ✅ | with AER (Figure 6-2, [`aer_cap`](5.tlp/aer_cap.sv) at 100h: sticky status, First Error Pointer, fixed masks and severities). Fatal: Malformed TLP, Receiver Overflow, Data Link Protocol Error. Non-Fatal: a posted Unsupported Request, a discarded poisoned MWr, the DMA's Completion Timeout. Correctable (ERR_COR): the DLL's Receiver Error, Bad TLP, Bad DLLP and replay errors. Advisory Non-Fatal (masked, no Message): a non-posted UR, other poisoned TLPs, an Unexpected Completion ([5.tlp](5.tlp/README.md#error-handling)) |

## 5) Type 0 Configuration Space

The TL's `config_space` answers the host's CfgRd0/CfgWr0 in hardware, as AMD's `PCIE_2_1` does in EP mode ([UG477](../0.doc/2.rtl/ug477_7Series_IntBlock_PCIe.pdf)). The firmware never sees them, so enumeration works before it starts, and `trn_compat` stays usable. Each register is one 32-bit word with a write mask, and an RW1C mask where needed. What is done where: [8) HW / SW Partitioning](#8-hw--sw-partitioning).

<div align="center"><img alt="Type 0 configuration space, 00h to FFFh, with the PM, PCI Express, MSI and Vendor-Specific capabilities and AER at 100h: implemented registers in green, build options (PLUS_...) with a dashed orange border, not implemented ones (reading 0) in grey" src="5.tlp/0.doc/Config_Space.drawio.png" width="75%"></div>

| Capability | Implemented | Notes |
|---|---|---|
| Type 0 header | ✅ | BAR0, and BAR2 with `PLUS_BAR2_BURSTPIO`: `2^BAR0_SIZE_BITS` and `2^BAR2_SIZE_BITS` bytes; BAR0 32-bit, non-prefetchable; BAR2 64-bit prefetchable (BAR3 its upper half) with `BAR2_PF`, else as BAR0 |
| PCI Power Management | ✅ | D0 and D3hot |
| PCI Express | ✅ | version 2, Endpoint; Max_Payload_Size Supported 256 bytes; 2.5 GT/s, x1; no ASPM (ASPM Support 00b, as in Base 3.0: the MAC has no L0s or L1, [#11](https://github.com/chili-chips/openCologne-PCIE/issues/11)) |
| MSI | ✅ | one vector, 64-bit address; the TL sends the MWr (`cfg_if.int_req`, firmware `msi_send()`, `trn_compat` `cfg_interrupt`), after the TLPs sent before it. Not after data dropped at Bus Master Enable 0: that source's MSI is dropped too ([5.tlp](5.tlp/README.md#configuration-space)). Checked in the co-simulation by openPCIE_BFM's `Msi()` stage (`TL.MSI`, `CFG.MSI-CAP`). No INTx, no MSI-X |
| Vendor-Specific | ✅ | five 16-bit [link counters](../6.test/README.md#the-a0h-register-block) that wrap: 8b/10b errors, Naks received, Recoveries, replay timeouts, link downs. [`link_counters`](link_counters.sv), reset by PERST# only, so after a link drop they tell what led to it |
| 🎁 AER | ✅ | at 100h, the only extended capability ([5.tlp](5.tlp/README.md#aer-capability-100h)) |
| Other extended capabilities | ❌ | |

The rest of the logic gets, through `cfg_if`: Bus and Device Number, Bus Master Enable, MSI Enable, and the Command and Device Control registers whole (Max_Payload_Size, Max_Read_Request_Size). Register list: [5.tlp](5.tlp/README.md#configuration-space).

## 6) axis_if and TRN2PIO Bridge
[`trn_bridge`](6.trn_bridge) (`trn_rx`, `trn_tx`, `trn_tx_throttle`) comes from openPCIE, cut to what this core uses. It hands the TL's streams on to the SOC's two 64-bit AXI-Stream streams (`axis_if`), as the AXI wrapper of `PCIE_2_1` does, and throttles the SOC's TX. Behind it, with `PLUS_EDUBOS5` = 1, `soc_top` runs the PIO TestApp firmware on eduBOS5: it serves the MemWr and MemRd to BAR0 from its memory and builds the completions ([7.soc](7.soc/README.md), [3.sw](../3.sw/README.md)). The default build answers BAR0 in hardware instead (`hw_pio`, [below](#without-the-cpu-plus_edubos5--0)).

TLPs on both sides of `trn_bridge` ([byte order](5.tlp/README.md#byte-order)):

<div align="center"><img alt="TLPs on axis_if: header DW0 in [31:0], tlast and tkeep on the last beat" src="6.trn_bridge/0.doc/axis_if_format.drawio.png" width="70%"></div>

## 7) CSR, HAL and SW Interface
The CSR block (`soc_csr`, at 0x3000_0000 on the CPU bus) is where the firmware meets the PCIE side: `tx.send` (0x0C) and the `tx_payload` window (0x2000) for the TLPs to send, `rx.valid` (0x20) and the `rx_payload` window (0x1000) for the received one, and `status` (0x24). The firmware polls.

- **Rx:** the SOC writes each TLP into its RX ring (`rx_payload`, 1024 DWORDs), header first, at link speed. `tready` drops only while the ring is full. The next TLP then waits in the TL's queues (posted/completion 512 × 64 bit, non-posted 64 × 64 bit, 8 header credits each) with its credits held, so nothing is lost. `rx.valid` reads 1 while the oldest TLP is there. The firmware reads it, answers, and writes 1 to `rx.valid` to free it.
- **Tx:** the firmware waits for the Tx FSM to be idle (`status.phy`), writes one or more TLPs into `tx_payload`, back to back, header first, then their number into `tx.send`. That write starts the FSM, which sends them in order, two DWORDs a beat. A full TL Tx queue (511 × 64 bit: 15 largest TLPs, 28 of 128 bytes) holds the FSM.

<div align="center"><img src="../0.doc/2.rtl/csr-handshake.drawio.png" width="90%" alt="CSR handshake: Rx capture fills the rx window and sets rx.valid, which holds the bridge off until the firmware clears it; the firmware polls status.phy, writes the TLPs into tx_payload, and the tx.send write starts the Tx FSM"></div>

> PIO bursts without the CPU: BAR2, a [`hw_pio`](5.tlp/hw_pio.sv) (`PLUS_BAR2_BURSTPIO`).

The registers are written once, in SystemRDL ([`csr.rdl`](../4.build/csr_build/csr.rdl)). [PeakRDL](https://peakrdl.readthedocs.io) compiles that one file into the CSR RTL (`csr.sv`, `csr_pkg.sv`), the HAL's C header (`csr.h`) and the register map docs ([`opencologne_pcie.md`](../4.build/csr_build/generated-files/opencologne_pcie.md)). So RTL, firmware and docs cannot drift apart.

- **Generate:** [4.build](../4.build/README.md#build-environment), step 1 (`MakefileCSR`)
- **Firmware use:** [3.sw](../3.sw/README.md#endpoint-firmware)
- **Co-simulation:** [5.sim](../5.sim/README.md#hal): the same firmware compiled for the host, each CSR access a _VProc_ bus cycle

## 8) HW / SW Partitioning

Everything up to and including the TLP is hardware. The eduBOS5 firmware sees only Memory requests to BAR0, one TLP at a time, through the CSR block.

| Function | Where | Block |
|---|---|---|
| 8b/10b, serializer, CDR, comma alignment, RX buffer | 🟩 HW | GateMate SerDes and our `pipe_top` ([1.phy](1.phy/README.md)) |
| LTSSM, scrambling, SKP ordered sets | 🟩 HW | MAC ([3.mac](3.mac/README.md)) |
| Framing, sequence numbers, LCRC, Ack/Nak, replay, InitFC and UpdateFC DLLPs | 🟩 HW | DLL ([4.dll](4.dll/README.md)) |
| TLP checks, queues, ordering, flow-control credits, error reporting | 🟩 HW | TL ([5.tlp](5.tlp/README.md)) |
| Configuration space: CfgRd0/CfgWr0, IDs, BAR0 sizing, capabilities, Bus/Device Number | 🟩 HW | TL `config_space`, `cpl_gen` |
| Unsupported Requests: a BAR0 miss, I/O, Type 1 configuration, a function other than 0 | 🟩 HW | TL `tlp_rx_dispatch`, `cpl_gen` |
| the TL's streams to and from the SOC's AXI-Stream | 🟩 HW | `trn_bridge` |
| One TLP in, one TLP out: Rx window, Tx FSM, `status` | 🟩 HW | SOC `soc_csr` ([7)](#7-csr-hal-and-sw-interface)) |
| MemWr and MemRd to BAR0: decode, byte enables, the 4 KB PIO memory | 🟦 SW | `EP/main.c` ([3.sw](../3.sw/README.md#endpoint-firmware)) |
| CplD: Completer ID from `status.cfg_id`, Requester ID and Tag from the request, split at the 128-byte RCB | 🟦 SW | `common/pcie.c` (header), `EP/main.c` (RCB split) |
| Unsupported Request for any other non-posted request: a fallback, as the TL lets only MRd and MWr to BAR0 through | 🟦 SW | `EP/main.c` |
| PASS: `status.result` = 0x0000_FACE, the `fw_pass` LED | 🟦 SW | `EP/main.c` |
| MemWr and MemRd to BAR2: the 4 KB block RAM, its CplDs | 🟩 HW | [`hw_pio`](5.tlp/hw_pio.sv) ([below](#burst-pio-bar2-in-hardware)) |

### Without the CPU: PLUS_EDUBOS5 = 0

This is the default. The endpoint is then pure hardware: no eduBOS5, no SOC RAM, no CSR block, no firmware. `PLUS_EDUBOS5 = 1` in `top_pkg` brings the CPU back. In its place, a [`hw_pio`](5.tlp/hw_pio.sv) on BAR0 and [`msi_doorbell`](5.tlp/msi_doorbell.sv), on TRN below the other `hw_pio`, do for the host what the firmware does:

| The firmware (`3.sw/EP`) | `hw_pio` (BAR0), `msi_doorbell` |
|---|---|
| BAR0: 4 KB PIO memory, aliased over the 64 KB BAR | the same: a `hw_pio` with 4 KB of block RAM (`BAR0_RAM_KB`), MemWr with Byte Enables, MemRd with CplDs |
| CplDs split at the 128-byte RCB | split at Max_Payload_Size blocks (128 or 256 bytes), as BAR2: also legal (2.3.1.1) |
| MSI doorbell: a 1-DW MemWr to BAR0 `0xF80`-`0xFFF`, with MSI and Bus Master Enable on, writes that DW to the host at `0x0020_0000`, then one MSI | the same, the next request held until the MSI is out. If Bus Master Enable is cleared meanwhile, a marker not yet sent is dropped, and its MSI with it; after the marker, the MSI waits in the TL until Bus Master Enable is set again. If MSI Enable is cleared, the MSI is dropped |
| PASS (`fw_pass`) after the first MemRd | the same |
| Completions: none expected | dropped |

`soc_top` and `trn_bridge` stay in the source, idle, and synthesis removes them (not in a generate block: on Icarus 14 an instance there takes no interface instance of its module, iverilog#1957). With `PLUS_EDUBOS5 = 1`, both are wires. Every `hw_pio` and its two sub-options (RAM and the user's soc_if), with a picture per build of where each transaction ends: [5.tlp](5.tlp/README.md#hw_pio-pio-in-hardware).

Without the CPU, the base build takes 1,883 fewer `CPE_LT`. Size and speed for every build: [README](../README.md#build-options-size-and-utilization).

`run-sanity.sh` and `run-regression.sh` test the default as is. The CPU build runs in a copy of the checkout with the options set (`5.sim/top-copy.sh`: `rtl-cpu`, `rtl-vproc`, the regression's `cpu-*` runs). Without the CPU, BAR0 runs at BAR2's speed in the tester's `CPU:` and `Stream:` lines.

---
# Burst PIO: BAR2 in hardware

With the CPU (`PLUS_EDUBOS5 = 1`), every BAR0 request is a trip through the EP's firmware: fine for control, slow for data. BAR2 is the fast lane: 4 KB of block RAM, aliased over the 64 KB BAR, that a [`hw_pio`](5.tlp/hw_pio.sv) answers in hardware, one 64-bit beat a clock. The host's CPU still moves the data, which is what makes it PIO.

**Where it sits.** On the TL's streams, between the TL and `trn_bridge`. The TL marks each request with the BAR it hit. BAR2 requests stop here; everything else passes on to the SOC unchanged:

```
TL --rx_tl---> hw_pio --> trn_bridge --> SOC     BAR2 MemWr/MemRd end in the hw_pio
TL <--tx_tl--- hw_pio <-- trn_bridge <-- SOC     its CplDs, or the SOC's TLPs
```

**MemWr.** Every payload DW is written, with the First and Last DW Byte Enables. The RAM has two banks, even and odd DWs, so each beat writes two neighbouring DWs at any DW address. A poisoned MemWr never gets here: the TL drops it.

**MemRd.** One CplD per block of Max_Payload_Size the read touches (128 or 256 bytes; an Endpoint's Read Completion Boundary is 128), with Byte Count and Lower Address as in Base Specification 2.2.9 and 2.3.1.1. A read past the end of BAR2 wraps to its start. While a read is answered, further BAR2 requests wait; the SOC's TLPs keep flowing.

**Sharing the Tx side.** `trn_bridge` sends a TLP whole once it starts, so the `hw_pio` cannot cut in. Before its CplDs, it tells `trn_bridge` there is no Tx room. The SOC pauses at its next TLP boundary, the TLP in flight ends, then the CplDs go out. `trn_bridge` itself is openPCIE's, unchanged.

**Settings** ([`top_pkg`](top_pkg.sv)):

| Setting | Default | Meaning |
|---|---|---|
| `PLUS_BAR2_BURSTPIO` | `1'b0` | `1`: BAR2 on; `0`: no BAR2 (it reads 0 and takes no address) |
| `BAR2_SIZE_BITS` | `16` | BAR2, 2^N bytes: 64 KB |
| `BAR2_RAM_KB`, `BAR2_SOC_IF` | `4`, `1'b0` | its RAM, aliased over the window (all the tests use); no soc_if ([5.tlp](5.tlp/README.md#hw_pio-pio-in-hardware)) |

BAR2 is a 64-bit, prefetchable memory BAR (`BAR2_PF`, since its RAM is all there is), so Linux user space can map it write-combined (`resource2_wc`). `BAR2_PREFETCH` 0 makes it 32-bit and non-prefetchable, like BAR0. With BAR2 in, the full build meets timing: [Utilization](../4.build/README.md#utilization).

**How it is tested.**

| Where | What |
|---|---|
| Block bench, [`5.tlp/sim/run-pio.sh`](5.tlp/sim/run-pio.sh) | thousands of random BAR2 MemWr and MemRd (3-DW and 4-DW headers, Byte Enables, up to 128 DW) and every CplD's header and data against a reference memory; the SOC's TLPs alongside, under random back-pressure |
| Co-simulation, [5.sim](../5.sim/README.md) | the RC model's random mix in BAR0 and BAR2, data checked (`TL.ORDER`), and every TLP against the spec checker, across the first 4 KB of each BAR ([`a7rc_ep.h`](../5.sim/usercode/a7rc_ep.h)) |
| Board, [6.test](../6.test/README.md#burst-pio-bar2) | openPCIE's RC sending real 32-DW bursts to BAR0 and BAR2; a Linux host's `ep-link-test -b 2` |

**How fast: it depends on the host.** The hardware takes and sends full TLPs of 128 or 256 bytes, like the DMA. But the host has to fill them:

| Who sends the TLPs | Data per TLP | Host → EP | EP → host |
|---|---|---|---|
| Hardware, back to back | 256 bytes | 220 MB/s | 197 MB/s |
| Hardware, back to back | 128 bytes | 205 MB/s | 182 MB/s |
| Linux CPU, write-combined (possible) | 64 bytes | 178 MB/s | 31 MB/s |
| Linux CPU, plain loads and stores | 8 bytes at most | 62 MB/s | 5.8 MB/s |
| Embedded eduBOS5, builds them in software | 128 bytes | 13.5 MB/s | 6.1 MB/s |

Firmware PIO, Burst PIO and DMA side by side, and which one to use: [Access Types](../README.md#access-types).

---
# DMA: the EP moves the data

**Status: built, off by default** (`PLUS_DMA = 0`, [#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)). It passes its block benches and an end-to-end co-simulation. On a Raspberry Pi CM5 with LitePCIe's driver and `dma_test`: no data corruption with a 32-bit DMA window ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)); with `PLUS_DMA_ADDR64` and no 32-bit window, 4 of 4 loads, `dma_test` 0 errors.

Burst PIO still needs the host's CPU for every byte. With DMA the EP becomes a Requester and moves the data itself, in full-size TLPs. The host's CPU only fills in descriptors and takes an MSI when a block is done.

It is a hand port of [LitePCIe](https://github.com/enjoy-digital/litepcie)'s DMA to SystemVerilog, register map included, so LitePCIe's Linux driver and `litepcie_util dma_test` work unchanged. [`dma_top`](8.dma/dma_top.sv) sits on TRN between the TL and the `hw_pio` blocks. BAR0 splits in two: `0x0000`-`0x7FFF` stays the firmware's PIO, `0x8000`-`0xFFFF` holds LitePCIe's registers, in hardware.

**Details: [8.dma](8.dma/README.md)**: the blocks, the register map, the settings, why Max_Payload_Size 256 bytes, the block benches and the co-simulation.

---
# Where it departs from PCIe 2.1

By design: Gen1 and x1 only; no L0s, L1, L2, Loopback or Compliance; common REFCLK only, so no clock tolerance compensation; framing in the DLL. Open bugs and the full lists, with spec sections and issues, per layer: [PHY](1.phy/README.md#where-it-departs-from-pcie-21), [PIPE](2.pipe/README.md#where-it-departs-from-pcie-21), [MAC](3.mac/README.md#where-it-departs-from-pcie-21), [DLL](4.dll/README.md#where-it-departs-from-pcie-21), [TL](5.tlp/README.md#where-it-departs-from-pcie-21).

---
# On-chip debug: fpgacapZero

A logic analyzer inside the FPGA is the board's waveform viewer. Ours will be [fpgacapZero](https://github.com/lcapossio/fpgacapZero) (fcapz): plain Verilog, vendor-agnostic, built with the open tools. openPCIE already reads it over JTAG on the Artix-7 ([On-chip debug](https://github.com/chili-chips/openPCIE/blob/main/2.rtl/README.md#on-chip-debug-fpgacapzero)). GateMate has no user JTAG, so here it is fcapz's UART analyzer, read over the board's debug UART ([#31](https://github.com/chili-chips/openCologne-PCIE/issues/31), upstream [fpgacapZero#89](https://github.com/lcapossio/fpgacapZero/issues/89)).

Cologne Chip's own analyzer ([UG1005](../0.doc/0.Cologne-Chip/ug1005-GateMate-ILA.Aug2025.pdf)) is the vendor alternative. It needs no extra cable: it talks over the configuration SPI, through the USB-to-SPI adapter that loads the bitstream. While loading, the chip's configuration controller is the SPI master. Once the design runs, the roles swap: the analyzer in the fabric is the SPI slave on the same pins (by default `IO_WA_A5` SCLK, `IO_WA_A4` MOSI, `IO_WA_B3` MISO), and `ILAcop.py` on the PC is the master. An SPI transport for fcapz would do the same, with no UART adapter.

---
# Future Development

1. **Done:** Burst PIO ([BAR2 in hardware](#burst-pio-bar2-in-hardware)); MSI (capability at 90h, the TL sends the MWr; LitePCIe's driver needs it); DMA with [LitePCIe](https://github.com/enjoy-digital/litepcie) (`PLUS_DMA`, on a board: [#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)), with Max_Payload_Size Supported raised to 256 bytes ([why](8.dma/README.md#max_payload_size-128-or-256-bytes)).
2. **LiteX integration**, the core as LitePCIe for GateMate ([#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)): part 1 merged (PR [#73](https://github.com/chili-chips/openCologne-PCIE/pull/73)); next: BAR0 to LiteX's bus.
3. **Gen2, future work: dynamic rate change (Gen1 ↔ Gen2).**
   - First, the GateMate SerDes must run reliably at 5 Gbps; it has trouble there today ([1.pcb](../1.pcb/README.md)).
   - Every link trains at 2.5 GT/s first (4.2.4.7). The LTSSM negotiates speed in Recovery.Speed and drives a PIPE `Rate`, which our `pipe_if` and `pipe_top` would need too.
   - A fabric FSM reprograms the SerDes through its regfile: PLL off, `PLL_CFG1` (`PLL_OUT_DIVSEL` 1 → 0), PLL on, wait for lock, then `PhyStatus`.
   - PCLK doubles to 62.5 MHz and stops during the relock. Everything above the PHY must close timing at Gen2, which the A1 can hardly reach ([Gen2 on the A1](../4.build/README.md#gen2-on-the-a1)).

---
---
# Design Process and QA Methodology

### RTL coding guidelines

IEEE 1800-2009 SystemVerilog, with the same rules as [openPCIE](https://github.com/chili-chips/openPCIE/blob/main/2.rtl/README.md#rtl-coding-rules), for our RTL and the models that stand in for it. The checkers, [`run-lint`](../4.build/hw_build/run-lint.sh), [`run-format`](../4.build/hw_build/run-format.sh) and [`run-leq`](../4.build/hw_build/run-leq.sh), are in `4.build/hw_build`.

- **One place for bit positions:** TLP header fields and sideband bits are packed structs in a `_pkg` (openPCIE: [`pcie_pkg.sv`](https://github.com/chili-chips/openPCIE/blob/main/2.rtl/0.common.opensource/src/pcie/pcie_pkg.sv)). Use their members, never raw slices like `tdata[30:29]`. Reserved bits `rsvd0`, `rsvd1`, ... fill each struct to its full width.
- **Declare and size once:** widths, constants and types live in a `_pkg` (e.g. `TRN_DATA_W` in `trn_pkg`); no module redeclares them.
- **Fewer, richer ports:** interfaces and struct-typed ports and signals, not many scalars.
- **Packages:** `import p::*;` in the module or interface header, right after its name (an interface without ports: `interface x_if import p::*; ();`). Wildcard only: no `import p::name;`, no `p::` prefix, no import at file level. A package imports in its body.
- **Bitwise, not logical, outside conditions:** `&&` and `||` only in an `if`/`while`/`for` condition; elsewhere `&`, `|` and `~` on 1-bit operands. An integer flag parameter is `(P != 0)`; a vector under `!` is `~|v`. Mind precedence: `&` binds tighter than `|` but looser than `==`.
- **No macros for code:** a `` `define`` with arguments or a multi-line body is code in disguise: write a loop, function, struct or interface. Flags (`` `ifdef``), include guards and value macros are fine; eduBOS5 keeps its own. `run-format.sh --check` reports this rule and the two above.
- **Parameters, not a macro per feature:** a few main macros select the view (`SIM_ONLY`, `SYNTHESIS`). Every other simulation or test knob is a parameter with the hardware default, passed down from the top and set by the bench (Verilator `-G`).
- **Case:** signals and ports lower case; constants (parameters, localparams, enum values, macros) UPPER CASE. Only hard-macro and primitive pins (`CC_SERDES`, `CC_BUFG`, `CC_USR_RSTN`, ...) keep vendor names.
- **Descriptor names:** a signal of a `tl_pkg` header or sideband type is named `*_dw0` ... `*_dw3`, `*_hdr_*` or `*_tuser` (e.g. `q_dw0` in `dma_csr`, `cpl_dw1` in `cpl_gen`). It reads only the fields it needs, and `run-lint.sh` waives the rest by that name.
- **Procedural blocks:** `always_ff` and `always_comb`, never plain `always`. Never plain `case` either: `unique case` for a parallel mux over every value, `unique0 case` where no item may match, `priority case` for a priority encoder. Every `unique` and `priority case` has a sensible `default`, even when its items cover every value (slang's case-redundant-default is waived; `run-lint.sh` checks it). Only `unique0` has none.

  | Keyword | Several items match | No item matches | Synthesis meaning |
  |---|---|---|---|
  | `unique` | violation | violation, unless there is a `default` | `parallel_case` + `full_case` |
  | `unique0` | violation | allowed, nothing happens | `parallel_case` only |
  | `priority` | first one wins | violation, unless there is a `default` | ordered (priority) logic |

  `unique0` (IEEE 1800-2009) is the simulation-aware `parallel_case`; we don't use the old `unique case` with an empty `default`.
- **`logic`, not `wire`:** every signal and port is `logic`, every `input`/`output` typed (`input logic ...`). Only an `inout` would be a `wire`; there are none. `wire x = expr;` becomes `logic x;` + `assign x = expr;` (`logic x = expr;` is only an initial value).
- **`initial` blocks:** not in RTL, except `$readmemh` of the firmware into the SOC RAM and the register-file clear in `edubos5_rf.sv` (FPGA only). Models and benches may use them freely.
- **No `` `timescale `` anywhere of ours:** the run scripts and the Makefile pass 1ns/10ps on the command line. RTL has no `#` delays. The SerDes model (`1.phy/2.openSERDES_BFM`) keeps its own `` `timescale `` and delays. A directive in only some files is a lint finding (Verilator TIMESCALEMOD).
- **Source lists:** [`top.filelist`](top.filelist) lists the design in compile order, through one sub-list per layer (`2.pipe/pipe.filelist`, `3.mac/mac.filelist`, ...): one path a line, relative to the list, `-F` for a sub-list, no defines or options. Every flow renders them with [`filelist.sh`](../4.build/hw_build/filelist.sh): synthesis, lint, LEQ, format, LintCrux, `5.sim` and the block benches (`*/sim/tb_*.filelist`). A new file goes into its layer's list, once; no script names design files.
- **No initial values on registers:** a register gets its value from the reset branch of its `always_ff`. Even the reset source needs none: `CC_USR_RSTN` asserts reset at configuration, PERST# later, and every other reset derives from them ([`clk_rst_gen.sv`](clk_rst_gen.sv)). `run-lint.sh` checks it, output ports and `initial` blocks too ([`run-lint-init.py`](../qa-kit/lint/run-lint-init.py)). openPCIE's Xilinx design needs INIT-value flops for this (`u_rst_sync0/1` in [its `clk_rst_gen.sv`](https://github.com/chili-chips/openPCIE/blob/main/2.rtl/0.common.opensource/src/pcie/clk_rst_gen.sv)).
- **Resets:**
  - **Asynchronous, active low:** `always_ff @(posedge clk or negedge rst_n)`, the reset branch first: `if (!rst_n) begin ... end else begin ... end`. A synchronous clear from logic is no reset (`run-lint.sh` does not count it).
  - **Asserted at once, released on the clock:** [`clk_rst_gen.sv`](clk_rst_gen.sv) releases each domain's reset through two flops (`rst_pipe_n` on `clk_aon`, `mac_rst_n` on PCLK), so every flop leaves reset on the same edge. A reset is used only in the domain it was released on.
  - **One tree:** CC_USR_RSTN and PERST# make `perst_por_n`, and every other reset derives from it. A block reset may be a flop in the same domain, never combinational: e.g. `core_rst_n`, a flop that follows `dll_up`, resets `trn_bridge` and the SOC on DL_Down.
  - **Control flops get a reset, data flops need none:** a flop that reaches an enable, a reset, a mux select or a memory port enable has a reset, or an X there can lock the design up. Data and address flops may go without, which saves routing on wide buses. `run-lint.sh` checks it ([`run-lint-reset.py`](../qa-kit/lint/run-lint-reset.py)); a data flop that reaches a control input anyway is waived by name in `run-lint-waivers.txt`. The checkrtl phase (`xctrl`) checks it too: a data register without reset that it takes for control carries `(* checkrtl_data *)`, with the reason on the line above.
  - **Exception:** `4.dll` keeps its active-high `reset` for now.
- **Arrays, not flat buses:** arrays of lanes or structs, no index arithmetic on flat buses.
- **No LUT RAM.** GateMate has none: only a memory with a registered read maps to block RAM, an asynchronous read becomes flip-flops and muxes ([what it costs](../4.build/README.md#gatemate-has-no-lut-ram)).
- **Block RAM: write, else read.** GateMate block RAM has no read-first mode, so Yosys builds one in fabric for a memory that may read and write in one clock ([how to avoid it](../4.build/README.md#block-ram-without-read-first)).
- **`/*LINT:OK*/`:** marks an unused *output* pin of a hard macro, primitive or third-party core as reviewed: `.PIN (/*LINT:OK*/)`, with a `// reason` if not obvious. Never on an input (`run-lint.sh` flags it): tie unused inputs off.
- **No-connects:** unused bits of a hard-macro or primitive output go to `NC_` signals (`{NC_x, used}` on a bus pin), which are never read.
- **Lint:** fix findings at the root; waive only as a last resort, as [`run-lint-waivers.txt`](../4.build/hw_build/run-lint-waivers.txt) describes. Don't bend legal, intended code around one tool's quirk (e.g. slang on `unique case` with a `default`, Verilator on unpacked-struct members written by separate processes): waive it, with a reason.
- **Variants in one file:** a parameter selects the variant inside one module, never a module copy. Differences go in `generate` blocks with named branches, `if (PARAM == ...) begin : g_x` / `else begin : g_y`. A variant needing no circuit ties the signal to a constant, not an unused flop. Example: `go2exec` in [`edubos5.sv`](https://github.com/chili-chips/eduBOS5/blob/main/2.rtl/2.eduBOS5/edubos5.sv).
- **Flopped controls:** a high-fanout control (load enable, mux select) comes from a flop next to the logic it serves, its next value derived from existing signals. No FSM is copied or edited for it.
- **Ticks, strobes and clock enables are flops:** set in an `always_ff`, never `assign tick = (cnt == N-1)`. Logic in their place lands in front of every path they gate, and a shared one fans out wide (Elreg's UART tick became its critical path). Logic at the point of use is fine (`if (tick & run)`); a named product (`tick_run = tick & run`) is a strobe again. `run-lint.sh` (strobe) tells them by name: `tick`, `*_stb`, `strobe*`, `*_pulse`, `*_ce`, `clk_en`; counters (`tick_cnt`) and our `*_en` levels and handshakes are not strobes. In AER, `ce` is Correctable Error: waived. The eduBOS5 copy's `mul_ce`, `div_ce` and `dmem_strobe` are decoded in EXECUTE and meet timing: waived, as in eduBOS5.
- **One signal per function:** no `x` plus `x_q` pairs. When a control is registered, the flop is the signal.
- **Minimal logic:** leave out terms that do not change behaviour, and say why in a comment (e.g. `go2exec` ignores the `SYSTEM` halt).
- **Assertions:** only under an `ifdef`; the RTL never changes for them. SVA for simulation, immediate `assert` with `$past` for open-source formal; both forms stay ([eduBOS5](https://github.com/chili-chips/eduBOS5/blob/main/2.rtl/2.eduBOS5/README.md#getting-started-with-formal-proving-a-worked-example)). In an RTL file they follow these rules too. The harnesses in `formal/` are verification code, like `5.sim`.
- **Clean diffs:** no blank-line or alignment changes beyond what `run-format.sh` makes; check `git diff` before a commit.
- **Models follow the RTL:** a model keeps the ports, interfaces, structs, loops and names of the RTL it replaces.
- **Formatting:** [`run-format.sh`](../4.build/hw_build/run-format.sh) does it; run it last, after lint (`--check` only lists unformatted files). It wraps every `if`, `else`, `always`, `for` and `initial` body in `begin` ... `end`, then runs Verible (`verible-verilog-format`) with every alignment option on, `end` and `else` on their own lines, LF endings (flags in the script). Beyond that:
  - `.NAME (signal)`: at least one space before the `(` of a named connection;
  - adjacent `logic` and `assign` lines share a name column and an `=` column;
  - a module port list is one alignment: direction, type, dimension, name and comment columns. An interface port's type starts in the direction column;
  - a long function or task header takes one argument per line, 4 spaces in, aligned, `);` on its own line;
  - a long conditional `assign` takes three lines: the condition, then `? a` and `: b` under the `=`;
  - at most 100 columns; wrap longer lines by hand.

---
---
### Quality checks: lint, format, synthesis, simulation

Lint finds what tests miss: undriven signals, truncated widths, unintended latches. The scripts in [`4.build/hw_build`](../4.build/hw_build) check all of `top`:

| Script | Does | Why |
|---|---|---|
| `run-lint.sh` | Verilator, Yosys, slang, Verible; the reset, initial-value, RAM, IOB-flop and flopped-strobe rules; clock and reset domain crossings (checkrtl); `/*LINT:OK*/` only on outputs; the block benches' unused signals (`bench`) | each tool has blind spots; together they see more; the benches build with `-Wno-lint` |
| [`run-lintcrux.sh`](../4.build/lintcrux_build/run-lintcrux.sh) | [LintCrux](https://lintcrux.app): Verilator, Verible, slang and svlint in one run, gated by a baseline (`lintcrux.yml`, SARIF to code scanning) | one table for all engines; svlint adds functional rules (blocking in `always_ff`, ...) |
| `run-format.sh` | `begin`/`end`, Verible format | diffs show only real changes |
| [`run-fw-qa.sh`](../4.build/sw_build/run-fw-qa.sh) | firmware QA: clang-format, cppcheck, clang-tidy, the EP firmware at -Os, -O1 and -O2, size (`fw-lite.yml`) | report only until its findings are cleared (`FW_GATE_STEPS: none`) |
| `run-leq.sh` | Yosys formal equivalence, old vs new RTL, about a minute if nothing changed | proves a cleanup changes nothing (`run-leq.sh --ref HEAD`), or that an option is truly off (`run-leq.sh --ref HEAD PLUS_DMA=0`). `run-leq.sh --self-test` checks the check: deliberate changes in the TL, DLL, MAC and reset must fail (a black box left as a cell once hid the whole receive path) |
| `run-synth.sh` | Yosys `synth_gatemate` | the RTL maps to GateMate; cell count |

An example: the first lint run flagged a latch in the MAC scrambler (128 `CC_DLT` cells, since fixed). A combinational `always` that skips an assignment on some path must hold the old value. The simulation passed; only lint caught it.

The lint, format and firmware engines are [qa-kit](../qa-kit) ([chili-qa-kit](https://github.com/chili-chips/chili-qa-kit)), vendored: the scripts here are this repo's config of it. `hygiene.yml` runs the kit's self-test, the CI pins and repo hygiene on every push.

Next: wider `run-lint.sh` coverage.

#### C linting: VProc, pcieVHost, the checker, host-built firmware

| Check | How | Catches |
|---|---|---|
| `-O0` against `-O2` | `OPTFLAG`: both builds must give the same result | undefined behaviour, which the optimiser exploits differently |
| UBSan, ASan | sanitizer builds, with `-DVPROC_THREADS` (the sanitizers do not follow VProc's coroutine stack switches) | overflows, bad shifts, out-of-bounds accesses |
| valgrind memcheck | on the XSIM run (`xsim -R`) | uninitialised reads |

Found this way: an array one word short, a signed shift and an uninitialised counter in link training (openPCIE [issues 28 to 30](https://github.com/chili-chips/openPCIE/tree/main/5.sim#simulation-issues)).

#### Simulation: cross-checked

We believe a passing run only when independent checkers agree. Details: [5.sim](../5.sim/README.md), and openPCIE's [5.sim](https://github.com/chili-chips/openPCIE/tree/main/5.sim) for the RC model.

| Checker | How | Catches |
|---|---|---|
| A7RC driver + checker | openPCIE's Artix-7 RC model drives the EP and checks every TLP, DLLP and ordered set against [its PCIe 2.1 rules](../5.sim/README.md#the-host-openpcies-artix-7-rc-model), each with its section. `make mutants` breaks the EP model 92 ways ([5.sim](../5.sim/README.md#make-options)), and each that applies here must fail its rule | protocol errors of the EP |
| Random regression | `make regress SEEDS=100 REGRESS_JOBS=8`: 100 random seeds or more, side by side (100 in about 19 s). Each seed varies the requests, their order and timing, the faults and Recoveries, and the TS counts; `make run SEED=N` reproduces one. It ends with the rules no seed checked | corner cases one fixed test never reaches |
| WaveCrux Pro decoders | the run's FST through Ferrite's PCIe TLP, Data Link and PIPE decoders; `make wavecrux SEED=N` opens it at the checker's first violation | a second opinion, from code we did not write |
| Artix-7 hard macro | openPCIE's `PCIE_2_1` simulation model under the same faults and Recoveries (`HM_PROBE=1`); the RC model is calibrated to it | the answer where the spec leaves room |

Where they disagree: the spec text first, then the hard macro, then WaveCrux.

#### Simulation: four simulators

| Simulator | Where | Check |
|---|---|---|
| Verilator | here | 2-state, fast: the regression runs on it |
| Icarus | here | 4-state: must print the same checker lines as Verilator, line for line, on the PIPE and on the serial line (EP model), and our EP RTL at the PIPE ([5.sim](../5.sim/README.md#verilator-icarus-and-janushdl-side-by-side)) |
| JanusHDL | here | the same checker lines as Verilator (EP model) |
| XSIM (Vivado) | openPCIE | our EP RTL behind the real PCIE_2_1 hard macro (`make run EP=ocp`): firmware PASS, no link errors. The same run with the default scheduling and with `--disable_multi_driver_resolution_scheduling` must give the same trace: no race decides a result |

Comparing them found three model bugs that one simulator alone hid: electrical idle unseen on 4-state simulators, a start-up race and a sampling race (openPCIE [issues 53, 55, 56](https://github.com/chili-chips/openPCIE/tree/main/5.sim#simulation-issues)).

#### Simulation: layer by layer

One bench per layer, each against a link partner that shares none of its code. Each is described next to its sources.

| Layer | Simulation | DUT | Checked against | Simulator | pcieVHost | Status |
|---|---|---|---|---|---|---|
| PIPE | [`2.pipe/sim`](2.pipe/sim) `run-pipe.sh` | `pipe_top` | a SerDes that answers late, wrong or not at all | Verilator | no | passes |
| DLL over PIPE + PHY | [`4.dll/sim`](4.dll/sim) `run-dll-phy.sh` | DLL, MAC/LTSSM, PIPE and SerDes BFM, on the serial line | a second copy of the stack: training to L0, InitFC, TLPs both ways, Nak and replay of a corrupted sequence number, TLP byte or LCRC, a bad-CRC DLLP dropped, UpdateFC | Icarus | no | passes, also with `--inject=stp` or `end` ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3) fixed) |
| DLL, receive side | [`4.dll/sim`](4.dll/sim) `run-dll-rx.sh` | `dll_rx` and `rx_framer`, fed as the MAC does | random TLPs and DLLPs at any byte, with every line fault; a model of 3.5.3.1 says what must come out | Verilator | no | passes |
| DLL, several TLPs in flight | [`4.dll/sim`](4.dll/sim) `run-retry.sh` | `dll_top`, between a TL that sends whenever it may and the link | a link partner that loses and corrupts TLPs, Acks and Naks at random, merges Acks, retrains and drops the link; each TLP must arrive once, whole and in order; REPLAY_TIMER against Table 3-4 | Verilator | no | passes ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)) |
| LTSSM | [`3.mac/sim`](3.mac/sim) `run-ltssm.sh` | `ltssm` | every state's way in and out, timeouts, Disable Scrambling, polarity (set in Polling, cleared in Detect), LinkUp | Verilator | no | passes |
| MAC | [`3.mac/sim`](3.mac/sim) `run-mac.sh` | the MAC's receive and transmit paths | SKP, TS1 and TS2 of either polarity, whole or broken, other symbols: what the LTSSM and the DLL get | Verilator | no | passes |
| TL, receive side | [`5.tlp/sim`](5.tlp/sim) `run-tlp-rx.sh` | `tlp_rx`, the queues and `tlp_rx_dispatch`, fed as the DLL does | random TLPs, good and bad; a model of the spec says what must come of each, in which order | Verilator | no | passes |
| TL, transmit side | [`5.tlp/sim`](5.tlp/sim) `run-tlp-tx.sh` | `tlp_tx`, between `cpl_gen`'s TLPs, the SOC's and the DLL | random TLPs from both sources, a host that gives credits back late, DLLPs to ignore; a model of the spec checks the credit gate, the order and that no TLP waits for ever | Verilator | no | passes |
| TL | [`5.tlp/sim`](5.tlp/sim) `run-tl.sh` | `tl_top` with `trn_bridge`, at `dll_if` and the AXI-Stream ports of `trn_bridge` | a bench playing DLL, host and PIO application: configuration space, AER, the link counters' registers, Unsupported Requests, messages, ordering, flow control, random PIO traffic | Verilator | no | passes |
| PIO in hardware | [`5.tlp/sim`](5.tlp/sim) `run-pio.sh` | `hw_pio` with `trn_bridge`, on the TL's and the SOC's AXI-Stream; RAM, RAM + soc_if, soc_if | a TL model, a reference memory and a soc_if memory model: random MemWr/MemRd (3DW, 4DW, Byte Enables), every CplD's header and data; other TLPs pass both ways unchanged | Verilator | no | passes |
| MSI doorbell | [`5.tlp/sim`](5.tlp/sim) `run-db.sh` | `msi_doorbell` | which 1-DW MemWrs ring it (address, First DW BE, MSI Enable, Bus Master Enable; 3DW and 4DW): one MWr to BAR0_MSI_MARKER and one MSI each, every write on to hw_pio | Verilator | no | passes |
| MSI order | [`5.tlp/sim`](5.tlp/sim) `run-cg.sh` | `cpl_gen` | two sources share the vector, the second joining the first's waiting request at each clock: no MSI before a posted TLP queued ahead of its requests, none held by a later one | Verilator | no | passes |
| Link counters | [`5.tlp/sim`](5.tlp/sim) `run-cnt.sh` | `link_counters` | a model, every clock: all five counters, random events and clears, the wrap from FFFFh to 0, 8b/10b errors only in L0 | Verilator | no | passes |
| DMA | [`8.dma/sim`](8.dma/sim) `run-table.sh`, `run-loop.sh`, `run-tags.sh`, `run-split.sh`, `run-tx.sh`, `run-csr.sh` (all but `run-tags.sh` and `run-split.sh` also `--addr64`) | the DMA's tables, engines end to end, tags, requests down, TX and registers ([8.dma](8.dma/README.md)) | models of the driver and the host: every buffer word, every TLP, the CplDs of register reads (MPS, RCB, Byte Count, Lower Address); `run-loop.sh` and `run-table.sh` also with `PLUS_CC_FIFO_HM` 0 (run-regression.sh) | Verilator | no | passes |
| MAC + DLL + TL + firmware | [`5.sim`](../5.sim) | the EP at its PIPE (or on the serial line): the EP RTL + firmware (`EP=rtl`), or the EP model (`EP=model`) | `RCPIPEx1__pcieVHost`, the host from [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM): openPCIE's A7RC driver + checker (enumeration, BARs, PIO, MSI, faults; [its PCIe 2.1 rules](../5.sim/README.md#the-host-openpcies-artix-7-rc-model)) | Verilator or Icarus (`EP=rtl`: Verilator and Icarus) | 1.9.3: RC (host), EP (model) | the EP model and our EP pass, tester and `A7RC=1`; 100 seeds on the EP model |

- A failure is pinned to the layer that shows it: every layer below has its own bench.
- The PHY's own bench is in openSERDES_BFM. `run-dll-phy.sh` drives TLPs into the DLL; [`5.sim`](../5.sim) with `EP=rtl` takes over, against an independent link partner ([why the split](../5.sim/README.md#scope-unit-debug-then-top-level-validation)).
- Not counted above: [`4.dll/sim/tb_dll_wavecrux.sv`](4.dll/sim) makes the [WaveCrux pictures](4.dll/README.md#viewing-the-dll-in-wavecrux) of the DLL; [`7.soc/sim`](7.soc/sim) runs the SOC alone, without a checker, for the [WaveCrux CPU view](7.soc/README.md#watching-the-cpu-in-wavecrux); Cologne Chip's own test benches are in [gatemate-pipe](https://github.com/colognechip/gatemate-pipe).

--------------------
#### End of Document
