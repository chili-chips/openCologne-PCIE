# SW Architecture

The EP firmware: what runs on eduBOS5, and how it answers the host.

<div align="center"><img src="../0.doc/3.sw/sw-structure.drawio.png" width="100%" alt="Firmware layers: application, PCIE driver, HAL, register map and startup, talking to the CSR block over the CPU memory bus, then through pcie_top to the PCIE link"></div>

### EndPoint firmware

The firmware runs bare-metal on eduBOS5, and **only in a build with the CPU** (`PLUS_EDUBOS5 = 1` in [`top_pkg`](../2.rtl/top_pkg.sv)). The default build has no CPU. There, `hw_pio` and `msi_doorbell` do the same job for BAR0 in hardware.

It is the twin of openPCIE's RC firmware, with the roles swapped. There, the CPU sends requests and waits for Completions. Here, it waits for the host's requests and sends the Completions.

| File | What it does |
|---|---|
| [`EP/main.c`](EP/main.c) | the PIO target: 4 KB, aliased over BAR0 (64 KB; with `PLUS_DMA` over its first 32 KB, the DMA registers take the rest). A MemWr (3- or 4-DW header) is stored. A MemRd gets CplDs, split at the 128-byte Read Completion Boundary. Any other non-posted request gets Unsupported Request. A Completion is dropped: the EP sends no reads, so none is expected. It also holds the MSI doorbell for the host's tester (openPCIE_BFM `ep_msi.h`): with MSI on, a 1-DW MemWr to BAR0 0F80h-0FFCh, all 4 bytes enabled, writes that DWORD to host memory (`send_mwr32()`), then sends an MSI (`msi_send()`) |
| [`common/pcie.c`](common/pcie.c), [`pcie.h`](common/pcie.h) | the request layer: take the TLP at the Rx ring's head, decode it, send its Completions (at most 32 DW each), free the head. Tx goes in batches: `tx_add()` / `tx_cpld()` per TLP, then `tx_go()`; a full batch goes out by itself. `send_tlp()` sends one TLP alone, as in openPCIE |
| [`common/start.S`](common/start.S), [`sections.lds`](common/sections.lds) | set the stack, jump to `main()`; code and data in the 8 KB RAM at 0x0000_0000 |
| [`tests/soc_tx/main.c`](tests/soc_tx/main.c) | a test, not the EP: sends 3-DW and 4-DW MWr and MRd for `tb_soc`'s Tx check ([`run-soc.sh tx`](../2.rtl/7.soc/sim/run-soc.sh)) |
| [`tests/soc_rx/main.c`](tests/soc_rx/main.c) | a test, not the EP: echoes `tb_soc`'s RX burst in TX batches ([`run-soc.sh rx`](../2.rtl/7.soc/sim/run-soc.sh)). `run-soc.sh cpl` tests `EP/main.c` itself: split CplDs and UR |

What to take from it:

- **The TL does the configuration, not the firmware.** The soft TL answers CfgRd0/CfgWr0 (IDs, Command register, BAR sizing), as AMD's `PCIE_2_1` does in silicon. Only Memory requests reach the firmware. So enumeration works before the firmware even starts.
- **One TLP at a time, nothing lost.** The SOC's RX ring queues every incoming TLP, header first. The oldest shows in `rx_payload`, and `rx.valid` reads 1 while it is there. The firmware writes 1 to free it once it has answered. The link is held off only while the ring is full.
- **A Completion routes back by the request's IDs.** Requester ID, Tag, TC and Attr come from the request. The Completer ID is our own Bus/Device/Function, from `status.cfg_id`. The host's configuration writes set it, and it differs between a direct link and one behind a switch. So it is never hard-coded.
- **Byte enables matter.** A MemWr updates only the enabled bytes of its first and last DWORD. A MemRd's Byte Count and Lower Address follow from its First and Last DW Byte Enables (Base 2.1, Tables 2-31 and 2-32). Each Completion carries the bytes left from its own first byte on. On TRN, payload byte 0 travels in bits [31:24].
- **The CPU sets the speed.** eduBOS5 here is the 3-stage core, register file in block RAM, at PCLK (31.25 MHz). Every DWORD costs CPU clocks. So only a MemWr's first and last DWORD go through their Byte Enables; the rest are copied whole, 4 at a time. A read's data goes straight from PIO memory into `tx_payload`. Time per request in `run-soc.sh cpl`, from RX head to freed:

  | Request | Time |
  |---|---|
  | MemWr, 32 DW | 29 µs (~4.4 MB/s) |
  | MemRd, 40 DW (2 CplDs) | 38 µs |
  | MemRd, 1 DW | 15 µs |

  A 1-DW request is mostly fixed cost: header, CplD, CSR round trips. For data, use BAR2 ([Burst PIO](../2.rtl/README.md#burst-pio-bar2-in-hardware)).
- **PASS means the host reached us.** `status.result` reads 0x0000_0001 while the firmware waits. It turns 0x0000_FACE (the `fw_pass` LED) once the host's first read is answered.

Build (WSL, xPack RISC-V GCC on `PATH`):

```sh
cd 4.build/sw_build && make      # firmware.elf, .bin and .hex for the SOC RAM
```

---
# DMA: no firmware, LitePCIe's host software

The DMA ([8.dma](../2.rtl/8.dma/README.md), `PLUS_DMA`) needs no firmware. Hardware answers its registers at BAR0 `0x8000`-`0xFFFF`. The firmware keeps `0x0000`-`0x7FFF` and its doorbell, unchanged. Both share the one MSI vector.

On the host, LitePCIe's Linux driver (`litepcie.ko`) and `litepcie_util dma_test` run unchanged, built with our [`csr.h`](../6.test/1.sw/litepcie/csr.h) and [`soc.h`](../6.test/1.sw/litepcie/soc.h). Build and bind them as in [8.dma, Registers](../2.rtl/8.dma/README.md#registers).

---
# Three Test Applications

One "Getting Started" example per kind of host:
1) **Soft embedded, bare-metal**: an Artix-7 Root Complex with a soft RISC-V CPU, on our openPCIE backplane
2) **Desktop or server**: a Linux PC
3) **Hard embedded, hosted**: a Raspberry Pi

## 1) Artix-7 FPGA as the RootPort for our EndPoint
Done, Direct: PIO, Burst PIO and DMA, with openPCIE's RC firmware. Results: [6.test](../6.test/README.md#interoperability-with-artix7-rc). Setup and steps: [2.a7rc-tests](../6.test/2.a7rc-tests/README.md).

## 2) Linux PC as the RootPort for our EndPoint
Planned. Same host tools as on the Raspberry Pi: [6.test](../6.test/README.md).

## 3) RaspberryPi as the RootPort for our EndPoint
Done on a Raspberry Pi CM5: PIO and DMA, with LitePCIe's driver and `dma_test`. Results in the main README: [DMA](../README.md#rates), [PIO](../6.test/README.md#with-a-real-host), tools and steps in [6.test](../6.test/README.md).

--------------------
#### End of Document
