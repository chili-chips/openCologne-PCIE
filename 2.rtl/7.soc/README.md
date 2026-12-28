# SOC: eduBOS5 + PCIE CSR window

`soc_top` is the user side of our EP: a small RISC-V SOC. It talks to the PCIE core over the same AXI-Stream interface an AMD Artix-7 EP gives its user logic. It is a twin of the openPCIE SOC. Only the CSR window and the firmware change, because the roles swap: the RC sends requests and waits for Completions, the EP waits for requests and sends Completions.

| File | What it is |
|---|---|
| [`soc_top.sv`](soc_top.sv) | CPU, 8 KB RAM, address decode, Tx fetch + FIFO and Rx ring around the CSR block |
| [`soc_csr.sv`](soc_csr.sv) | bridges the SOC bus to the PeakRDL-generated register block |
| [`soc_if.sv`](soc_if.sv) | the SOC bus, eduBOS5's: `vld` / `addr` (a word address) / `we` (byte write enables, none = read) / `wdat`, `rdy` / `rdat`; modports `MST` and `SLV`. A copy of eduBOS5's [`2.rtl/3.eduSOC/soc_if.sv`](https://github.com/chili-chips/eduBOS5/blob/main/2.rtl/3.eduSOC/soc_if.sv) (`40ed6f5`): keep it identical, only header and footer differ |
| [`soc_pkg.sv`](soc_pkg.sv) | the bus types `soc_if` needs: only the "bus" section of eduBOS5's `soc_pkg`, unchanged. The rest of that package belongs to eduSOC (its clock, memories, address map) |
| [`4.build/csr_build/csr.rdl`](../../4.build/csr_build/csr.rdl) | the register map, single source of the CSR RTL, C headers and docs |
| [`../5.tlp/`](../5.tlp), [`../6.trn_bridge/`](../6.trn_bridge) | `tl_pkg`, `cfg_if`; `axis_if`: the interfaces to the PCIE core |

### CPU

- **eduBOS5** (only with `PLUS_EDUBOS5` = 1; the default build has no CPU): Chili.CHIPS' RV32I core, copied into [`CPU.eduBOS5`](CPU.eduBOS5). The master is the [eduBOS5 repo](https://github.com/chili-chips/eduBOS5); before major work here, update the copy ([how](CPU.eduBOS5/README.md)). We build the 3-stage core with its register file in block RAM; `SOC_CPU_2STAGE` in [`top_pkg`](../top_pkg.sv) picks the 2-stage one. The data port is the bus master: the byte address goes out as a word address, the byte lanes in `we`. Instructions come from a second RAM port.
- **VProc** (`` `define SOC_CPU_VPROC ``, co-simulation only): native C/C++ or the rv32 ISS drives the same bus, see [5.sim](../../5.sim).

### Address map

| Address | What |
|---|---|
| 0x0000_0000 | 8 KB RAM: code, data and the PIO buffer, loaded from `firmware.hex` |
| 0x3000_0000 | PCIE CSR window, see below |

### CSR window

| Offset | Register | Use |
|---|---|---|
| 0x0C | `tx.send` | writing N sends the N TLPs in `tx_payload`, in order |
| 0x10 – 0x1C | – | free |
| 0x20 | `rx.valid` | reads 1 while a TLP waits at the RX ring's head; writing 1 frees it |
| 0x28 | `status.phy` | `tx_busy`: the Tx side is reading or sending |
| 0x2C | `status.result` | firmware result marker, write-only; 0x0000_FACE lights `fw_pass` |
| 0x30 | `status.cfg_id` | our own Bus/Device/Function |
| 0x34 | `status.irq` | MSI. Bit 0 `req`: write 1 to send one MSI. It reaches the TL once the Tx side has been idle 8 clocks (`MSI_SETTLE` in `soc_top.sv`), so the TLPs sent before it go first. It reads 1 until the TL starts the MSI. Bit 1 `msi_en`: MSI Enable, read-only. Bit 2 `bme`: Bus Master Enable, read-only; without it the TL sends no request and no MSI |
| 0x1000 – 0x1FFC | `rx_payload` | the RX ring's head TLP as it came, header first: entry i is DW i; 1024 DWORDs |
| 0x2000 – 0x2FFC | `tx_payload` | a batch of TLPs to send, back to back from entry 0, header first: entry i is DW i; 1024 DWORDs |

Things worth knowing:

- **The Rx window takes any TLP as-is.** The RC version decoded only Completions, but an EP must see Memory requests. Every incoming TLP lands in `rx_payload`, header first, up to a MemWr of Max_Payload_Size (`PCIE_MPS_BYTES`, 256 bytes, 512 with `PLUS_MPS512B`) behind a 4-DW header. The firmware decodes it. So the window is generic: the same RTL could serve the RC too.
- **The payload windows are RAMs.** `rx_payload` and `tx_payload` are PeakRDL external memories, each a true-dual-port block RAM of 1024 DWORDs. A 64-bit beat writes (Rx) or reads (Tx) both its DWORDs in one clock, one on each port.
- **Rx is a ring.** TLPs queue up in it at link speed, each from an even entry. `m_axis_rx.tready` drops only while it is full (511 of its 512 beats; one stays free), and the PCIE core waits, so nothing is lost. A TLP longer than 511 beats would never fit, and a simulation check flags it. `rx.valid` reads 1 while the oldest TLP, the head, is there; writing 1 frees it for the next. The hardware reads the head's DW0 for its length.
- **Rx drives the RAM from flops.** `rx_full` is a flop, so `tready` is too. A firmware read of `rx_payload` is registered and served a clock later. The head's DW0 is registered before its length is worked out. All three come from openPCIE, where these paths missed x4 Gen2's 250 MHz.
- **Configuration requests never get here.** The TL answers them itself, as the AMD hard macro does. `status.cfg_id` is the Bus/Device/Function the host gave us, captured from its Type 0 Configuration Writes (UG477 `cfg_bus_number`, `cfg_device_number`, `cfg_function_number`). Every Completion carries it as Completer ID.
- **`tx.send` is a trigger.** Writing it starts the Tx side; nothing is stored. So the firmware writes the whole batch into `tx_payload` first, then `tx.send` with the number of TLPs. Each TLP's DW0 gives its length, so the next one starts right after it, at any entry. A MemRd sends all its Completions in one batch. The Tx side sends as many DWORDs as the header's Fmt and Length say.
- **Payloads stay within 128 bytes.** That is the smallest Max_Payload_Size a host may set, and the firmware does not read the size in use. The hardware does not check it; the simulation assertion `a_tx_max_payload` does. A longer TLP would reach the host as a Malformed TLP.
- **Tx reads ahead.** A fetch side reads `tx_payload` beat by beat into a 4-beat FIFO, and `s_axis_tx` takes from the FIFO, so `tready` reaches no RAM address. Also from openPCIE, for the same 250 MHz reason.
- **Every RAM port is a plain `always`**, not `always_ff`. An `always_ff` variable may have no other writer (IEEE 1800 9.2.2.4), and the RAMs have two (both Rx ports; `$readmemh` for the CPU RAM).

### What the firmware needs to know

**The handshake:** Rx takes one TLP at a time from the ring's head; Tx sends a batch per `tx.send`. The firmware polls `rx.valid` and `status.phy`.

<div align="center"><img src="../../0.doc/2.rtl/csr-handshake.drawio.png" width="90%" alt="CSR handshake between the firmware and the SOC's Tx and Rx sides"></div>

**The headers** sit in entries 0 to 2 (3 for a 4-DW header) of `rx_payload` and `tx_payload`, one DW each. H0 comes first, with byte 0 of every DW in bits [31:24], payload included. The firmware decodes requests and builds completions:

<table align="center">
  <tr><th>Request: MWr32, MRd32 (decoded)</th><th>Completion: CplD (built)</th></tr>
  <tr>
    <td><img alt="3-DW request header, byte 0 of every DW in [31:24]: H0 Fmt, Type, TC, TD, EP, Attr, Length; H1 Requester ID, Tag, Last and 1st DW byte enables; H2 Address[31:2]" src="../5.tlp/0.doc/tlp_header_request.drawio.png" width="100%"></td>
    <td><img alt="3-DW completion header: H0 as for a request; H1 Completer ID, Status, BCM, Byte Count; H2 Requester ID, Tag, Lower Address" src="../5.tlp/0.doc/tlp_header_completion.drawio.png" width="100%"></td>
  </tr>
</table>

Payload DWORD i is `rx_payload` entry 3+i. A 4-DW request (64-bit address) has the upper address half in H2 and the lower in H3 (entry 3), so its payload starts at entry 4. The firmware handles both ([3.sw](../../3.sw/README.md#endpoint-firmware)).

Lint: [`4.build/hw_build/run-lint.sh`](../../4.build/hw_build/run-lint.sh) checks the SOC as part of `top`.

### Where it departs from PCIe 2.1

None here: the SOC is the user side, which the spec does not cover. What it sees comes from below: [TL](../5.tlp/README.md#where-it-departs-from-pcie-21), [DLL](../4.dll/README.md#where-it-departs-from-pcie-21), [MAC](../3.mac/README.md#where-it-departs-from-pcie-21), [PIPE](../2.pipe/README.md#where-it-departs-from-pcie-21), [PHY](../1.phy/README.md#where-it-departs-from-pcie-21).

### Watching the CPU in WaveCrux

[`sim/run-soc.sh`](sim/run-soc.sh) runs the SOC alone (`tb_soc`, Verilator, 20 µs): eduBOS5 starts the firmware, which then waits for the host. Open [`sim/tb_soc.RISCV-ISA.wavecrux`](sim/tb_soc.RISCV-ISA.wavecrux) in WaveCrux. The disassembly and the RVFI Commit Inspector come bound to `tb_soc.cpu_view` ([`soc_cpu_view.sv`](CPU.eduBOS5/wavecrux/soc_cpu_view.sv), from openPCIE).

The script has three more tests:

- `bash sim/run-soc.sh tx` tests the Tx path. The [`soc_tx`](../../3.sw/tests/soc_tx/main.c) firmware sends 3-DW and 4-DW MWr and MRd, and `tb_soc` checks every `s_axis_tx` beat (data, `tkeep`, `tlast`).
- `bash sim/run-soc.sh rx` is a loopback. `tb_soc` sends 96 TLPs back to back (576 beats, more than the ring holds), the [`soc_rx`](../../3.sw/tests/soc_rx/main.c) firmware sends each back in TX batches, and `tb_soc` checks they come out as they went in.
- `bash sim/run-soc.sh cpl` runs the EP firmware itself. `tb_soc` writes 64 DWORDs, then sends MemRds that cross the 128-byte Read Completion Boundary, with partial byte enables and a 4-DW header, and an IORd. It works out each CplD (Byte Count, Lower Address, data) from the Base Specification, not from the firmware, and expects UR for the IORd.

In these three, `tb_soc` stalls `tready` (one clock in three, plus 4 in a row every 16), so beats wait in the Tx FIFO; a run without a stall fails.

`soc_top` carries the CPU's retired instructions on [`rvfi_if`](rvfi_if.sv) (`// KEEPME`): the standard [RVFI](https://github.com/YosysHQ/riscv-formal) signals, one `rvfi_valid` per instruction. No RTL reads them; they are for WaveCrux and formal checks. eduBOS5 drives them when built with `RISCV_FORMAL` (simulation only). Under VProc they read 0, as a native program has no instructions.

**The disassembly**, from the EP co-simulation ([5.sim](../../5.sim/README.md)): one turn of the firmware loop that clears `pio_mem`. RVFI on top, the RISC-V decoder's table below:

<div align="center">
  <img alt="WaveCrux: eduBOS5 RVFI signals and the RISC-V decoder's disassembly of the pio_mem loop" src="../../0.doc/5.sim/wavecrux-ep-cpu-loop.png" width="900">
</div>

**The RVFI Commit Inspector** (View -> Toggle Stage Panel), same core and view, in the eduBOS5 repo: each retired instruction with its effect, a register written or a store:

<div align="center">
  <img alt="WaveCrux RVFI Commit Inspector: eduBOS5 commits" src="https://github.com/chili-chips/eduBOS5/raw/main/5.sim/5.wavecrux/wavecrux-rvfi-commits.png" width="900">
</div>

--------------------
#### End of Document
