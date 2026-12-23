# Viewing the EP in WaveCrux

A guided tour of one top-level run in WaveCrux, layer by layer. Back to [5.sim](README.md#viewing-the-ep-in-wavecrux).

With `EP=rtl`, `DUMP=1` gives our EP a decoder page at every layer boundary:

- [`models/ep_wavecrux_view.sv`](models/ep_wavecrux_view.sv), bound into `pcie_core` as `wavecrux` (`tb.g_ep_rtl.dut.u_core.wavecrux`; with `IFACE=serial`, `tb.g_ep_rtl_serial.dut.u_pcie_top.u_core.wavecrux`);
- the CPU's retired instructions, `soc_top.cpu_view` (`DUMP=1` builds eduBOS5 with `RISCV_FORMAL`).

[`wavecrux.f`](wavecrux.f) lists the view files. Verilator does not limit the trace to the `$dumpvars` scopes, so the FST also holds all of `pcie_top`, six levels deep. The RTL behind every decoded packet is in the same file.

| Boundary | Names | Decoder | Sessions |
|---|---|---|---|
| PIPE, PHY ↔ MAC | `pipe_dn_*`, `pipe_up_*` | wcx-pcie: PCIe PIPE and PCIe Data Link Layer, 64-bit, `scrambling` auto | layers, free |
| MAC ↔ DLL | `mac_dn_*`, `mac_up_*` | wcx-pcie: PCIe Data Link Layer, `scrambling` off | layers, free |
| DLL ↔ TL, `dll_if` | `dll_*` | WaveCrux Pro: PCIe TLP, generic, Data Width 64 | layers, serial |
| TL ↔ `trn_bridge`, the TL's `axis_if` streams | `trn_*` | the same | layers, serial |
| `trn_bridge` ↔ SOC, AXI-Stream | `m_axis_rx_*`, `s_axis_tx_*` | WaveCrux Pro: PCIe TLP, Xilinx 7 Series AXIS preset | layers, serial |
| | `tlp_view.tx_*`, `tlp_view.rx_*` | our [TLP decoder](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie-tlp) (free), one DW per clock | free |
| SOC CPU | `tb.g_ep_rtl.dut.u_soc.cpu_view.rvfi_*` | WaveCrux: RISC-V instruction trace | all |
| serial line, `IFACE=serial` | `tb.ser_dn_line`, `tb.ser_up_line` | wcx-pcie: PCIe serial line, symbols and Data Link Layer | serial |
| host taps, `IFACE=pipe` | `tb.g_rc.u_rc` `tx_*`, `rx_*` | our TLP decoder | layers, free |

The Pro TLP decoder takes both directions in one instance, `tlp_*` RC -> EP and `peer_*` EP -> RC, and pairs every completion with its request. Set its Data Width to 64. At its default, 32, it reads only the lower DW of each beat, and the completions come out wrong.

The sessions open the FST from this directory: [`tb_rtl.EP-layers.wavecrux`](tb_rtl.EP-layers.wavecrux) (all boundaries, Pro), [`tb_rtl.EP-free.wavecrux`](tb_rtl.EP-free.wavecrux) (free decoders only) and, for `IFACE=serial`, [`tb_rtl_serial.EP-serial.wavecrux`](tb_rtl_serial.EP-serial.wavecrux) and [`tb_rtl_serial.SERDES.wavecrux`](tb_rtl_serial.SERDES.wavecrux). The last shows the SerDes BFM's serializer per direction (core clock, parallel words, K flags, serial pin) with a PIPE decoder on the words ([picture](https://github.com/chili-chips/openSERDES_BFM#waveforms)). They need WaveCrux 1.1.0 or later, and:

- the [wcx-pcie](https://github.com/Ferrite-Engineering/wavecrux-decoders/releases/tag/pcie-v0.3.0) 0.3.0 and [pcie-tlp](https://github.com/Ferrite-Engineering/wavecrux-decoders/releases/tag/pcie-tlp-v0.1.1) 0.1.1 plugins (0.2.0 and 0.1.0 work too), under **Settings -> Extensions -> Decoder Plugins**;
- the plugin notice accepted, or the decoder rows stay empty without a message;
- a Pro licence, for the Pro rows;
- [`tools/wavecrux-rebind.py`](tools/wavecrux-rebind.py) after an RTL change: sessions bind decoders by signal number (the FST handle), which the RTL can renumber.

**Pictures from 2026-11**, WaveCrux Pro 1.1.0 with wcx-pcie 0.2.0, the build with the CPU. They predate the Artix-7 RC host: the host is upstream's, with its abbreviated LTSSM, and #5 shows as a hang.

- The layer column on the far left is ours, added to the screenshots. WaveCrux names a decoder row only by its decoder (`PCIe TLP #1`).
- Link training, flow-control init and the MAC findings show the repo before #4 and #5 were fixed. The rest is a run with three DLL issues of that time worked around locally, or no TLP got through: InitFC repeated every 0.1 µs ([#5](https://github.com/chili-chips/openCologne-PCIE/issues/5)), the TL given the DLL's fixed InitFC credits, and a gap after every host write ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)).
- A zoomed picture follows a stretch too long for the labels. WaveCrux rounds its time-ruler labels, so several ticks can share one; the text gives exact times.

**The whole run.** Host on top, then the request path down to the CPU, then the answer path back up:

<img alt="WaveCrux, the whole EP=rtl run: link training, enumeration, PIO" src="../0.doc/5.sim/wavecrux-ep-overview.png" width=900 />

- 0 to 72 µs, link training. Most of it is Polling.Active: the EP sends the 1024 TS1 the spec asks for (65.5 µs), while the host, with its abbreviated LTSSM, already sends TS2 from Polling.Configuration (`TS2 ×1047`). L0 at 72.2 µs (a), DL_Active at 73.4 µs.
- 74 to 103 µs, enumeration (b): 22 configuration requests. `dll_if` is busy; the TL's streams and the SOC's AXI-Stream stay quiet, as the TL answers them itself.
- 103 µs, the first MWr32 and MRd32 to BAR0 (c) go on to the SOC, which takes the MRd32 only at 345 µs (d). Until then eduBOS5 clears its PIO memory (`pio_mem` in [`main.c`](../3.sw/EP/main.c), 256 words, 11 instructions each, as the firmware was built without `-O` then). The CPU leaves reset with the link; from then on its row is full.
- 345 to 499 µs, PIO, one request at a time, 24 µs each, almost all of it in the firmware; `fw_pass` at 370.7 µs (e).

Zoomed in on the CPU row, the loop that clears `pio_mem`. Top: a later turn (80 to 82 µs), the PC cycling through `0x58c` to `0x5b4`. Bottom: the RISC-V decoder's table with the first turn, from 74.29 µs: 11 instructions per word, the loop counter read from the stack and written back every turn (`lw a4, -20(s0)`, `sw a5, -20(s0)`), typical of a build without `-O`. One word takes 1 µs, all 256 about 250 µs. WaveCrux 1.1.0 draws this table's headings out of line; we moved them over their columns:

<img alt="WaveCrux, the CPU clearing pio_mem: PC, instruction and store address, and the RISC-V decoder's disassembly of one turn of the loop" src="../0.doc/5.sim/wavecrux-ep-cpu-loop.png" width=900 />

**Link training and flow-control init** (the repo before #5 was fixed). The PIPE decoder names every training sequence with its fields: the host's `TS2 link=PAD lane=PAD n_fts=4`, the EP's `TS1 link=PAD lane=PAD n_fts=0`, then `TS1 link=0 lane=PAD` (Config.Linkwidth), `TS1 link=0 lane=0` (Config.Lanenum), `TS2 link=0 lane=0` (Config.Complete) and L0, where the DLLPs start:

<img alt="WaveCrux, LTSSM from Polling to L0 and the first DLLPs" src="../0.doc/5.sim/wavecrux-ep-link.png" width=900 />

Zoomed in on 68.85 to 70.45 µs, through Configuration: the host's `TS1 link=0 lane=PAD` and `TS1 link=0 lane=0`, the EP's `TS1 link=PAD lane=PAD n_fts=0`, then `link=0 lane=PAD` and `link=0 lane=0`, under the EP's LTSSM states. The red box on the EP's side is the cut TS2 of *Found with the decoders*, below:

<img alt="WaveCrux, the TS1 of Config.Linkwidth and Config.Lanenum, both sides" src="../0.doc/5.sim/wavecrux-ep-link-zoom.png" width=900 />

The flow-control init is [#5](https://github.com/chili-chips/openCologne-PCIE/issues/5) before its fix. The EP sends one InitFC1 set in DL_Init FC1 and one InitFC2 set in FC2, and goes to DL_Active at 73.55 µs on the host's InitFC2 (0.2 µs later than above, where #5 is worked around). The host repeats its InitFC2 set every 0.18 µs, waiting for an EP set that never comes. From then on the EP sends only an UpdateFC every 30 µs, and no TLP crosses `dll_if`:

<img alt="WaveCrux, flow-control init: one InitFC1 set and one InitFC2 set from the EP, the host repeating its InitFC2" src="../0.doc/5.sim/wavecrux-ep-fc-init.png" width=900 />

Zoomed in on the EP's two sets, with the earlier fixed credits (H=32 for P and NP, Cpl infinite): `InitFC1-P`, `-NP`, `-Cpl` in DL_Init FC1 (top) and `InitFC2-*` in FC2 (bottom), on DLL -> MAC and on the PIPE. The host is still sending InitFC1 then. On the PIPE TX row of the top half, the decoder's `Scrambling: on (detected)` notice is drawn over the first DLLP ([wavecrux#52](https://github.com/Ferrite-Engineering/wavecrux/issues/52)):

<img alt="WaveCrux, the InitFC1 and InitFC2 sets of the EP" src="../0.doc/5.sim/wavecrux-ep-fc-init-zoom.png" width=900 />

**Found with the decoders.** Red rows are the decoders' error flags. Two point at our MAC, on its transmit and receive side; the first also shows a gap in the decoder.

Every SKP the EP sent in Polling cut a TS1 short ([#7](https://github.com/chili-chips/openCologne-PCIE/issues/7), fixed 2026-11-30: the MAC now sends ordered sets only, word by word, and `a_tx_os` checks it). The picture, from before the fix, shows the TS1's first 8 symbols, 16 data symbols (`f527f4ec622438c8`, `e2d32ce6a740be8d`), the SKP ordered set with 4 data symbols behind it (`14c017ff1c1c1cbc`, K `0f`), 8 zero symbols, then the next TS1. The same every 4.77 µs, 14 times before L0:

<img alt="WaveCrux, a TS1 cut short at an SKP in Polling.Active: data symbols outside a packet" src="../0.doc/5.sim/wavecrux-ep-skp.png" width=900 />

Once more with a TS2 ([#7](https://github.com/chili-chips/openCologne-PCIE/issues/7)), on the step from Polling.Configuration to Config.Linkwidth.Start (68.88 µs): its first half (`4545000200f7f7bc`), then data (`fa28fbe36d2b37c7`) and 8 zero symbols instead of its second half, then TS1. Only ordered sets may be sent in Polling and Configuration. pcieVHost does not mind, but a link partner that counts consecutive TS1 or TS2 may:

<img alt="WaveCrux, a TS2 cut short on the step to Configuration" src="../0.doc/5.sim/wavecrux-ep-ts2.png" width=900 />

The MAC's receive side passed the host's SKP ordered sets on to the DLL as data ([#8](https://github.com/chili-chips/openCologne-PCIE/issues/8)). That is harmless now: the DLL takes the words as they come and ignores what is between packets. At 80.3 µs, MAC -> DLL carries `f00308c05c1c1c1c` with K `08`: `1c 1c 1c` as data before the SDP of the next DLLP (the COM is in the word before, which does not reach the DLL), and the decoder flags `Data outside a packet`. It happens every 80 µs, the host's SKP interval, at 160.3 µs with the COM too (`001c1c1cbcfdeda2`, K `04`):

<img alt="WaveCrux, the SKP symbols of a received SKP ordered set reaching the DLL as data" src="../0.doc/5.sim/wavecrux-ep-macrx-skp.png" width=900 />

The gap in the decoder: it shows the cut TS1 above as whole, with the 16 data symbols as its tail and no error, as it does not check the TS1 identifiers in symbols 8 to 15 (the same for the TS2). Only the data after the SKP is flagged.

**A configuration read, layer by layer.** The host's first request is a CfgRd0 of the Vendor and Device ID. The TL answers it from its configuration space, so it goes no further than `dll_if`:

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

1.31 µs, 41 PCLK, from STP in to STP out. The times in this table and the next are the PCLK edge that samples the STP, or the first beat at `dll_if`, the TL's streams and the SOC's AXI-Stream. The PCIe TLP decoders' rows start one PCLK (32 ns) earlier, at the start of that clock (74.672 µs for the CfgRd0 at `dll_if`).

**A memory read, down to the firmware and back.** The last request, an MRd32 of BAR0 + 0x010 (a: the host sends it, b: the SOC takes it, c: the SOC sends the CplD, d: the host has it):

<img alt="WaveCrux, MRd32 to BAR0 and its CplD: 26 us, almost all of it firmware" src="../0.doc/5.sim/wavecrux-ep-mrd.png" width=900 />

Its two ends, zoomed in. On top, a to b: the MRd32 from the link down to the SOC. Below, c to d: the CplD from the SOC back to the link:

<img alt="WaveCrux, the two ends of the MRd32: down to the SOC, and the CplD back up" src="../0.doc/5.sim/wavecrux-ep-mrd-ends.png" width=900 />

Zoomed in on the PIPE and the MAC, `TLP seq=29 MRd32 len=1` coming in (472.98 to 473.32 µs) and `TLP seq=25 CplD len=1` going out (498.62 to 498.96 µs):

<img alt="WaveCrux, the MRd32 coming in and its CplD going out, zoomed in" src="../0.doc/5.sim/wavecrux-ep-mrd-zoom.png" width=900 />

The Pro decoders' table, filtered on address 0x2A784010: the first MWr32 and MRd32 to it (tags 0x16, 0x17) and this MRd32 (tag 0x1D), at `dll_if` (`PCIe TLP #1`), the TL's streams (`#2`) and the SOC's AXI-Stream (`Xilinx 7 Series AXIS`). Each CplD names the request it answers, and latency is request to CplD at that boundary. We moved the `bar_hit`, `latency` and `tag` columns next to the label:

<img alt="WaveCrux Pro PCIe TLP decoders, the requests to BAR0 + 0x010 and their completions at dll_if, the TL's streams and the SOC's AXI-Stream" src="../0.doc/5.sim/wavecrux-ep-mrd-table.png" width=900 />

| Time | Where | Decoded | Step |
|---|---|---|---|
| 473.008 µs | PIPE RX | `TLP seq=29 MRd32 len=1` | STP on the link |
| 473.232 µs | MAC -> DLL | `TLP seq=29 MRd32 len=1` | MAC receive, 7 PCLK |
| 473.616 µs | `dll_if` | `MRd32 0x2A784010 · 00:00.2 tag 0x1D` | DLL receive, 12 PCLK |
| 473.808 µs | TL stream | `MRd32 0x2A784010` | the TL: queue, ordering, BAR0 hit, 6 PCLK |
| 474.384 µs | AXI-Stream | `MRd32 0x2A784010`, `bar_hit` BAR0 | the SOC takes it once the firmware has released the previous request |
| 498.192 µs | AXI-Stream | `CplD [SC] 0x2A784010 = 0x0DF0FECA` | the firmware, 23.8 µs |
| 498.224 µs | TL stream | `CplD [SC]` | `trn_bridge`, 1 PCLK |
| 498.448 µs | `dll_if` | `CplD [SC] 0x2A784010` | the TL's TX buffer, which takes a TLP whole before it sends it, 7 PCLK |
| 498.672 µs | DLL -> MAC | `TLP seq=25 CplD len=1` | DLL transmit, 7 PCLK |
| 498.800 µs | PIPE TX | `TLP seq=25 CplD len=1` | MAC transmit, 4 PCLK |

25.8 µs from STP in to STP out, 23.8 µs of it in the firmware. The latency of this MRd32 is 24.8 µs at `dll_if`, 24.4 µs at the TL's streams and 23.8 µs at the SOC's AXI-Stream. The payload reads `0x0DF0FECA`, byte 0 first: the host wrote 0xcafef00d little-endian. Every layer shows the same tag, 0x1D, and the Pro decoders pair the CplD with this MRd32 at each of them. The first MRd32 to this address (tag 0x17) waited 264 µs; the [TL section](../2.rtl/5.tlp/README.md#viewing-the-tl-in-wavecrux) shows where.

**On the serial line** (`IFACE=serial`). Here is the first CfgRd0 again, with the PIPE logic and the SerDes BFM below the MAC; the serial-line decoders recover it from the 1-bit line. It is on the line at 80.47 µs and at the PIPE about 0.4 µs later (STP at 80.864 µs, after bit lock, 8b/10b, word alignment and the elastic buffer). Its CplD leaves the PIPE at 82.176 µs and is on the line about 0.13 µs after:

<img alt="WaveCrux, IFACE=serial: CfgRd0 on the serial line, at the PIPE, at dll_if, and its CplD back on the line" src="../0.doc/5.sim/wavecrux-ep-serial.png" width=900 />

Zoomed in on the line: the CfgRd0 coming in, `TLP frame seq=0 (18 symbols)` and `TLP seq=0 CfgRd0 len=1` (80.43 to 80.62 µs), and its CplD going out, `TLP seq=0 CplD len=1` at the PIPE and then on the line, `TLP frame seq=0 (22 symbols)` (82.14 to 82.40 µs):

<img alt="WaveCrux, IFACE=serial: the CfgRd0 and its CplD on the serial line, zoomed in" src="../0.doc/5.sim/wavecrux-ep-serial-zoom.png" width=900 />


--------------------
#### End of Document
