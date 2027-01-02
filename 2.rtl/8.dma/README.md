# DMA: LitePCIe's DMA on openCologne-PCIE

## Description
This is a hand port of [LitePCIe](https://github.com/enjoy-digital/litepcie)'s DMA (BSD-2) to SystemVerilog: one channel, with LitePCIe's register map kept as is. So its Linux driver (`litepcie.ko`) and `litepcie_util dma_test` work with our EP unchanged.

With DMA the EP becomes a Requester. Once Bus Master Enable is set, it reads and writes host memory itself, in full-size TLPs. The host's CPU only fills in descriptors and takes an MSI when a block is done. Burst PIO ([BAR2](../README.md#burst-pio-bar2-in-hardware)), by contrast, needs the host's CPU for every byte.

**Status: built, block-tested, off by default by decision** (`PLUS_DMA = 0` in [`top_pkg`](../top_pkg.sv)). The co-simulation passes with a model of LitePCIe's driver and `dma_test` ([Simulation](#simulation)). On a Raspberry Pi CM5 with the real driver and `dma_test`: no data corruption over 59 loads ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58), [board campaign](../../6.test/README.md#board-campaign-2026-12-10)).

## Architecture
[`dma_top`](dma_top.sv) sits on the TL's streams between the TL and the `hw_pio` blocks, in [`pcie_core`](../pcie_core.sv):

```
TL --rx_tl---+--> hw_pio   --> trn_bridge --> SOC     requests to the PIO, as before
              |--> dma_csr     BAR0 0x8000-0xFFFF: registers, CplDs, MSI
              `--> dma_tags    Completions --> Reader --> loopback --> Writer
TL <--tx_tl--- dma_tx <-- hw_pio   <-- trn_bridge <-- SOC            MRd, MemWr, CplD between their TLPs
```

The TL flags each TLP in tuser of its RX stream (`core_rx_user_t`), on all its beats: `cpl` for a Completion, `dma_csr` for a 3-DW MemRd or MemWr to BAR0 `0x8000`-`0xFFFF` (address bit 15; a 4-DW one goes to the firmware). `dma_top` splits on these flags the way a `hw_pio` splits off its BAR, so no beat waits.

| Block | LitePCIe | What it does |
|---|---|---|
| [`dma_top`](dma_top.sv) | `LitePCIeDMA` | wires the blocks below; loopback, or the user's streams ([below](#the-users-streams)); MPS and MRRS from Device Control, clamped to the buffers (256 and 512 bytes) |
| [`dma_csr`](dma_csr.sv) | CSRs, `LitePCIeMSI` | the registers ([below](#registers)): a MemWr writes, a MemRd gets a CplD; a multi-DW request covers the registers that follow. A write takes only the bytes its Byte Enables allow, a one-bit field the enable of byte 0, a strobe any; a zero-length write (BE 0000) changes nothing, and the frame test takes whole DWs only. The single-vector MSI: enable, clear, vector |
| [`dma_table`](dma_table.sv) | `LitePCIeDMADescriptorTable`, `LitePCIeDMADescriptorSplitter` | 511 descriptors in a `dma_fifo` (LitePCIe's ring needs 256; 511 fill the block); Prog and Loop modes; loop status and level as the driver reads them; table reset. Cuts the head into pieces of MPS (Writer) or MRRS (Reader), counted in 64-bit words, adding over all address bits kept (a descriptor may cross 4 GB). Each piece ends at the next multiple of its size (LitePCIe: a fixed size from the descriptor's start), so no piece crosses 4 KB wherever the buffer starts, and a read of N DWs comes back in N/16 CplDs at most. A descriptor must be 8n bytes, n > 0. Simulation checks both (`a_4k`, `a_desc`) |
| [`dma_reader`](dma_reader.sv) | `LitePCIeDMAReader` | descriptors to MRds through `dma_tags`, data out as a stream; retire and IRQ on its last read. No data FIFO or credit check: each read has its own slot, so a stalled stream only holds the slots. A failed read stops it ([below](#when-a-read-fails)) |
| [`dma_tags`](dma_tags.sv) | `LitePCIeTLPController` | a 2 KB buffer (`DMA_RD_BUF_BYTES`) cut into slots of the host's MRRS, one read each: 8 at 128 and 256 bytes, 4 at 512 (`DMA_TAGS` 8 at most). The cut follows MRRS while no read is out; a request cut before the host lowered MRRS waits for that, then gets slots of the largest read. CplDs split at 64 or 128 bytes and interleaved across reads. Data out in request order and host byte order, beat by beat as it comes in, straight from the buffer RAM's read register. Completion Timeout, and a check of every Completion against its request ([below](#when-a-read-fails)) |
| [`dma_writer`](dma_writer.sv) | `LitePCIeDMAWriter` | the stream into a 4 KB FIFO (`DMA_FIFO_DEPTH`, 512 x 64 bits; [`dma_fifo`](dma_fifo.sv)); a MemWr once all its data is there; retire and IRQ after its last beat. Each piece's command is held from its start, because the driver's stop resets the table under it |
| [`dma_tx`](dma_tx.sv) | crossbar (TX) | builds MRd and MemWr: data one DW on, behind the 3-DW header; with [64-bit addresses](#64-bit-addresses), a 4-DW header at 4 GB and above, data in place behind it. Passes `dma_csr`'s CplDs. Shares the Tx side: takes it only between TLPs from below, after a 3-clock hold, for up to 6 TLPs or 1536 bytes of MemWr a turn (`DMA_TX_BURST`, `DMA_TX_BURST_BYTES`, [why 6](#what-limits-it)). An MRd goes before a MemWr: 2 beats, and they keep the reads going while EP → host runs. The turn ends after 3 clocks with nothing to send, and after the TLP under way when a read for the blocks below comes in. A MemWr starts only while the TL's TX queue holds fewer than 3 largest TLPs (`DMA_TX_BACKLOG`), so a Completion waits behind few writes (D2a). An MRd starts only while the TL shows a non-posted header credit for it (`cfg_if.fc_nph`, less the requests the TL took but has not counted yet: `nph_in`, [5.tlp](../5.tlp/README.md#transmit-path)), so no read waits at the TL's head and writes and Completions go on (2.4.1). No MRd or MemWr while Bus Master Enable is clear ([#55](https://github.com/chili-chips/openCologne-PCIE/issues/55); LitePCIe has the same gap: [litepcie#270](https://github.com/enjoy-digital/litepcie/issues/270)) |
| [`dma_frame_test`](test/dma_frame_test.sv) | (Goran Mahovlic's `PLUS_DMA_FRAMESRC`) | the [DMA test](#dma-test): a frame generator before the Writer, a checker after the Reader, their registers (`PLUS_DMA_TEST`) |
| [`dma_spi_tap`](test/dma_spi_tap.sv) | | a copy of the loopback's stream, or what the host writes to BAR0 `0xCE00`, out on the card's JTAG pins as SPI (`PLUS_DMA_SPI`), for a [demo](../../6.test/2.a7rc-tests/README.md#demos) |
| [`dma_fifo`](dma_fifo.sv) | LiteX `SyncFIFO` | a FIFO that shows its oldest word, for the Writer's data and both tables. With `PLUS_CC_FIFO_HM`, it is GateMate's own FIFO controller in one 40K block RAM (`CC_FIFO_40K`), with no fabric logic for pointers and flags. LiteX's FIFO sits in LUT RAM, which GateMate does not have ([no LUT RAM](../../4.build/README.md#gatemate-has-no-lut-ram)) |

**Sharing the Tx side.** `trn_bridge` sends a TLP whole once it starts, so the DMA cannot cut in. Like `hw_pio`, `dma_tx` shows the blocks below no Tx room, then waits 3 clocks for a TLP they may just have started, and for the one in flight to end.

**MSI.** One vector. The DMA's MSI request is ORed with the firmware's on `cfg_if.int_req`, and one MSI serves both. The Writer raises its IRQ once a buffer's last MemWr is in the TL's TX queue. The TL sends the MSI behind the posted TLPs queued before the request (2.4.1), so after that MemWr. Later TLPs never hold it, so the DMA runs on while an MSI waits. While Bus Master Enable is clear, the TL takes the request (`int_rdy`) and keeps the MSI pending. It goes once Bus Master Enable is set again: an MSI whose data reached the host is not lost. If a MemWr it follows was dropped, the MSI is dropped too: it would report a buffer the host never got (2.4.1). So is the Writer's next MSI after a MemWr dropped before its IRQ came, unless the driver stops or starts the Writer first. The TL knows the DMA's TLPs (`dma_tx` marks them), so a DMA drop never costs the firmware its MSI. The Reader's IRQ has no MemWr to follow: its MSI always goes. `bme_drops` then tells the driver why no MSI came. While MSI Enable is clear the request is dropped, and clearing MSI Enable drops a pending one too ([5.tlp](../5.tlp/README.md#configuration-space)). The vector register still shows the IRQ.

**Block RAM.** GateMate block RAM has no read-first mode. The tag buffers, and `dma_fifo` in the fabric (`PLUS_CC_FIFO_HM = 0`), read X when a read meets a write of the same word, as the RAM does. A simulation check (`a_mem_rw`) would say so; it never fires ([4.build](../../4.build/README.md), "Block RAM without read-first").

**`CC_FIFO_40K`.** Its flags come from its pointers (synchronous FIFO, DS1001 2.4.9), and its output register is the head. So `dma_fifo` adds only a head-valid flag and a level count. Its reset is synchronized inside the chip, so the FIFO waits 3 clocks after one. The driver's first `table_we` after a table reset comes later than that (`a_push` checks it). Simulation uses Cologne Chip's model from Yosys (`cells_sim.v`). It runs on the board: tried on the Raspberry Pi CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

### The user's streams
With loopback 0 (`pcie_dma0` `0x40`), the DMA's data leaves the core, as LitePCIe's DMA source and sink do: the Reader's words go out on `dma_src`, and the Writer takes its words from `dma_snk`. Both are `pcie_core` `axis_if` ports: a 64-bit word a beat (`DMA_WORD_W`), no tkeep, tuser or tlast, PCLK, host byte order. A design behind the DMA puts its logic there, such as LiteX's SDRAM (`7.litex`).

| `loopback` | DMA test | Reader's data | Writer's data |
|---|---|---|---|
| 1 | off | the Writer | the Reader |
| 1 | generator on | dropped | the generator |
| 0 | off | `dma_src` | `dma_snk` |
| 0 | generator / checker on | the checker, or `dma_src` | the generator, or `dma_snk` |

- **A stalled `dma_src`** holds the Reader's tags, so no more MRds go out: nothing is lost, and the host's DMA waits.
- **`dma_snk` while the Writer is off:** `dma_snk.tready` stays 0, so the user's words wait, as the DMA test's generator does.
- **`pcie_top`** ties both off (`dma_src.tready` 1, `dma_snk.tvalid` 0): with loopback 0 the Reader's data is dropped and the Writer gets none. Without `PLUS_DMA`, `dma_src.tvalid` and `dma_snk.tready` are 0.

## Registers
The driver maps BAR0 only, with 32-bit registers. So BAR0 splits in two:

| BAR0 | What answers |
|---|---|
| `0x0000`-`0x7FFF` | the firmware's PIO, as without the DMA (doorbell at `0x0F80`) |
| `0x8000`-`0xFFFF` | LitePCIe's registers, in hardware (`dma_csr`): LiteX's layout, plus `0x8000` |

| Bank | BAR0 | Registers |
|---|---|---|
| ctrl | `0x8000` | reset (no effect), scratch (`0x12345678`), bus_errors ([below](#when-a-read-fails)); ours at `0x0C`: bme_drops (below) |
| pcie_phy | `0x9000` | link status, MSI enable, Bus Master Enable, MRRS, MPS |
| pcie_msi | `0x9800` | enable, clear, vector |
| identifier | `0xB800` | the ID string, one byte per word: "openCologne-PCIE: LitePCIe DMA on GateMate" |
| pcie_dma0 | `0xC000` | Writer `0x00`-`0x1C`, Reader `0x20`-`0x3C`, loopback `0x40` |
| frame test | `0xC800` | the [DMA test](#dma-test)'s, with `PLUS_DMA_TEST`; else reads 0 |

IRQs: Reader bit 0, Writer bit 1.

**`bme_drops` (`0x800C`, ours).** Clearing Bus Master Enable stops the DMA's new requests, but some may already wait in the TL's TX queue. The TL drops those ([5.tlp](../5.tlp/README.md#transmit-path)). A dropped read fails at once ([below](#when-a-read-fails)). A dropped MemWr has no error path: its buffer counts as written, and host memory keeps stale data. This register counts them, the SOC's requests too:

| Bits | Count, stops at 255 |
|---|---|
| `[7:0]` | MemWr dropped (`cfg_if.wr_drop`) |
| `[15:8]` | MRd dropped (`cfg_if.rd_drop`) |

Any write clears it, as `bus_errors`; a read leaves it, so a debugger's read loses nothing. LiteX has no register there, so LitePCIe's layout is unchanged.

`table_we` (`0x0C`, Reader `0x2C`): a write pushes the descriptor. With [64-bit addresses](#64-bit-addresses) its value is the descriptor's address [63:32] (LitePCIe's `address_msb`), and it reads back. With 32-bit ones it is ignored and reads 0.

**The driver.** Our [`csr.h`](../../6.test/1.sw/litepcie/csr.h) and [`soc.h`](../../6.test/1.sw/litepcie/soc.h) are in LiteX's format. Copy them into LitePCIe's `software/kernel` and `software/user/liblitepcie` before building; with `PLUS_DMA_ADDR64 = 1`, set `DMA_ADDR_WIDTH` 64 in `soc.h`. `litepcie_util` builds with them. The driver does not know our IDs, so bind it with `echo 1397 cc00 > /sys/bus/pci/drivers/litepcie/new_id`.

## When a read fails
A read of host memory fails if the host answers with Unsupported Request, Completer Abort or poisoned data. It also fails if the host does not answer at all: 17 to 25 ms after its MRd went out, it times out (Completion Timeout, Base 2.1, 2.8).

**The Reader then stops.** The buffers before the failed one are done. That one and those after it are not reported: no retirement, no IRQ. A driver sees no progress, and `bus_errors` (`0x8008`) says why:

| Bits | Count, stops at 255 |
|---|---|
| `[7:0]` | Completion Timeouts (several at once count as one) |
| `[15:8]` | failed Completions: Unsupported Request, Completer Abort, poisoned |
| `[23:16]` | Unexpected Completions: they fit no request, and are dropped. They do not stop the Reader |

Any write clears it; 0 means all is well. LitePCIe's driver does not read it.

**To start again**, stop the DMA and start it, as the driver always does. No reset is needed. If the driver stops while a read is still out, the Reader goes idle (`reader_enable` bit 1) once it is answered or has timed out.

**What is checked.** Requester ID, tag, Byte Count, Lower Address and Length must match the part due next. A host that answers after the timeout does no harm: a tag's upper bits change after each failure, so its late data no longer fits.

**What the host sees.** A Completion Timeout is a Non-Fatal error: Device Status, and ERR_NONFATAL if enabled. The other failures set their Status bits ([5.tlp](../5.tlp/README.md#error-handling)). The host can turn the timeout off (Completion Timeout Disable, Device Control 2).

The timer of a read starts when the TL sends its MRd (`cfg_if.rd_sent`, with its Tag), not when `dma_tags` hands it on. Base 2.8 requires it to start "when the Request is transmitted". It keeps running while Bus Master Enable is off: the timeout is for requests outstanding (2.8, required), and clearing Bus Master Enable leaves Transactions Pending set until each read completes or times out. A read that waits for a credit, in `dma_tx` or in the TL, is not outstanding, so it does not time out; its timer starts once it is sent. One the TL drops there because Bus Master Enable is clear never reached the link: it fails at once, with no Completion Timeout logged, and the Reader stops with an error; the driver's restart goes on at once. Transactions Pending (7.8.5) follows the same rule: set from a read's send to its last Completion or its timeout. A read waiting for a credit does not set it, nor one the TL dropped (`cfg_if.rd_drop`: it never reached the link), nor data waiting for a stopped Reader.

## Settings

| Setting | Where | Default | Meaning |
|---|---|---|---|
| `PLUS_DMA` | [`top_pkg`](../top_pkg.sv) | `1'b0` | the DMA in `pcie_core`; needs `BAR0_SIZE_BITS` 16 or more |
| `PLUS_DMA_ADDR64` | [`top_pkg`](../top_pkg.sv) | `1'b0` | [64-bit addresses](#64-bit-addresses), for hosts with RAM above 4 GB; 0: 32-bit |
| `PLUS_CC_FIFO_HM` | [`top_pkg`](../top_pkg.sv) | `1'b1` | `dma_fifo` on `CC_FIFO_40K`, tried on hardware (#58); 0: in the fabric, not yet tried on hardware |
| `DMA_RD_BUF_BYTES` | [`top_pkg`](../top_pkg.sv) | 2048 | the Reader's buffer: bytes of reads in flight; a power of 2 |
| `DMA_TAGS` | [`top_pkg`](../top_pkg.sv) | 8 | reads outstanding at most, a power of 2, 2 to 16: `DMA_RD_BUF_BYTES` / MRRS of them. The TL's P queue follows (`tl_pkg`): 500 of its 511 words |
| `DMA_TX_BURST` | [`top_pkg`](../top_pkg.sv) | 6 | DMA TLPs a turn on TX ([why 6](#what-limits-it)) |
| `DMA_TX_BURST_BYTES` | [`top_pkg`](../top_pkg.sv) | 1536 | MemWr bytes a turn: 3 TLPs at MPS 512, as long on the line as 6 of 256 |
| `DMA_TX_BACKLOG` | [`top_pkg`](../top_pkg.sv) | 3 | a MemWr starts only while the TL's TX queue holds fewer largest TLPs than this; a Completion then waits behind few writes. 0: no limit |
| `DMA_MAX_DW` | [`top_pkg`](../top_pkg.sv) | 128 | largest MemWr or MRd, DWs; a power of 2 |
| `DMA_RD_MAX_DW` | [`top_pkg`](../top_pkg.sv) | 128; 64 with `PLUS_MPS512B` | largest MRd: MRRS clamped to it ([why](#max_payload_size-128-or-256-bytes)) |
| `PCIE_MPS_BYTES` | [`top_pkg`](../top_pkg.sv) | 256 | largest MemWr, bytes, with the host's Max_Payload_Size; 512 with `PLUS_MPS512B` |
| `PLUS_MPS512B` | [`top_pkg`](../top_pkg.sv) | `1'b0` | Max_Payload_Size Supported 512 bytes, for hosts that allow it ([below](#max_payload_size-128-or-256-bytes)); 0: 256 |
| `PLUS_DMA_TEST` | [`top_pkg`](../top_pkg.sv) | `1'b0` | the [DMA test](#dma-test), with `PLUS_DMA`; 0: no logic |
| `DMA_TEST_LOGOS` | [`top_pkg`](../top_pkg.sv) | `1'b1` | its five logos, 4 `RAM_HALF`; 0: the plain test |
| `PLUS_DMA_SPI` | [`top_pkg`](../top_pkg.sv) | `1'b0` | `dma_spi_tap`, with `PLUS_DMA`. It takes the JTAG pins: no JTAG after the load, until the next power-up. 0: no logic |
| `DMA_TO_W` | [`top_pkg`](../top_pkg.sv) | 18 | Completion Timeout: 2 to 3 times 2^`DMA_TO_W` PCLK, 17 to 25 ms |
| `MSI_EVERY` | [5.sim](../../5.sim/README.md) `make`, [`run-perf.sh`](../../5.sim/run-perf.sh) | 32; 64 under `max_perf` | not RTL: the driver's choice, an MSI every N buffers each way, 1 to 128 (the RC model's `A7RC_MSI_EVERY`) |

Addresses are 8-byte aligned: 32-bit by default (3-DW headers, `DMA_ADDR_WIDTH 32`), 64-bit with `PLUS_DMA_ADDR64` ([below](#64-bit-addresses)).

## 64-bit addresses
**For hosts with RAM above 4 GB.** A Raspberry Pi CM5 has its RAM at bus address `0x10_0000_0000`. With 32-bit addresses, LitePCIe's driver asks Linux for buffers below 4 GB (`dma_set_mask(DMA_BIT_MASK(DMA_ADDR_WIDTH))`). There are none, so the probe fails with "Failed to allocate dma buffers" (-12), unless an overlay provides 32-bit DMA memory.

`PLUS_DMA_ADDR64 = 1` in [`top_pkg`](../top_pkg.sv) does what LitePCIe's `address_width=64` does:

| | LitePCIe (`frontend/dma.py`, `tlp/packetizer.py`, the driver) | Here |
|---|---|---|
| Address [63:32] of a descriptor | the value written to `table_we`, the write that pushes it (`address_msb`) | the same (`dma_csr`, `dma_table`); it reads back |
| Header | 4 DWs when address [63:32] is not 0, else 3 DWs | the same (`dma_tx`). Base 2.1, 2.2.4.1 asks for it: below 4 GB a Requester must use the 3-DW format |
| A descriptor across 4 GB | the Splitter adds over the whole address | the same: the pieces count on over all bits |
| The driver | writes `table_we` with `handle >> 32` in both widths | unchanged; a 32-bit build ignores that value |

**The driver needs one line.** Even with `DMA_ADDR_WIDTH 64` in our `soc.h`, LitePCIe's driver still fails the probe with -12. `dma_set_mask()` sets only the streaming mask, while the driver allocates its buffers with `dmam_alloc_coherent()`, which follows the coherent mask, still 32 bits. The fix, in `software/kernel/main.c`: call `dma_set_mask_and_coherent(&dev->dev, DMA_BIT_MASK(DMA_ADDR_WIDTH))` instead of `dma_set_mask()` (not yet in LitePCIe). With it, on a CM5 without the 32-bit DMA overlay (main `1762a03`, 2026-12-10): 4 of 4 loads, `dma_test` 0 errors at MPS 256.

**MSI.** Our MSI Capability is 64-bit capable (an Endpoint must be, 7.7), and the MSI gets a 4-DW header when Message Upper Address is not 0 ([`cpl_gen`](../5.tlp/cpl_gen.sv)). The MSI address is the host's interrupt doorbell, not RAM. Some hosts put it above 4 GB, and Linux then refuses a function with 32-bit MSI only. Ours works either way, with nothing to change. The 64-bit co-simulation puts the MSI at `0xF_FFFF_FFFC`.

**What it costs.** Logic: address [63:32] in the registers, the table's cut, the Writer and `dma_tx`; the table keeps 60-bit addresses, so a descriptor is 80 bits and each table still fits one `CC_FIFO_40K`. 60 bits are plenty: CPUs and IOMMUs stop at 52, a CM5's RAM ends below 2^37, and LitePCIe's driver passes the `dma_addr_t` as it is. Speed: `dma_test` in Loop mode, 8 KB buffers, without the CPU, `max_perf` ([`run-perf.sh`](../../5.sim/run-perf.sh), 2026-12-24). With 64 bits the buffers lie at `0x10_0100_0000`, so every MRd and MemWr has a 4-DW header.

| MB/s, host → EP / EP → host | 32-bit | 64-bit | |
|---|---|---|---|
| DMA, MPS 128 | 185.0 / 184.7 | 179.8 / 179.5 | -2.8% |
| DMA, MPS 256 | 206.3 / 206.0 | 205.0 / 204.7 | -0.6% |

On the line, a 4-DW header adds 4 bytes per MemWr and per MRd. The line limit drops 1.4% at MPS 256 (256 of 284 bytes instead of 280) and 2.6% at 128. The DMA loses less: 0.6% at 256, 2.8% at 128. The data needs no realigning either: behind a 4-DW header it stays 8-byte aligned, as it comes from the FIFO.

## DMA test
A frame generator in front of the Writer (EP → host) and a checker behind the Reader (host → EP), each at full rate, alone or both at once (`PLUS_DMA_TEST`). The idea and the first seed are Goran Mahovlic's (Intergalaktik). Its RTL, registers, bench and size: [`test/`](test/README.md). How to run it: [6.test](../../6.test/README.md#dma-test-plus_dma_test).

## Performance: the numbers behind the chart
What Firmware PIO, Burst PIO and DMA are, and which one to use: [Access Types](../../README.md#access-types). The chart and its conclusions: [Performance Metrics](../../6.test/README.md#performance). Here are the exact numbers, how we measured them, and what limits them.

| Who sends the packets | Method | Data per packet | Host → EP, MB/s | EP → host, MB/s |
|---|---|---|---|---|
| **Linux CPU** | Firmware PIO | 4 bytes | 0.49 | 0.25 |
| | Firmware PIO | 8 bytes | 0.66 | 0.47 |
| | Burst PIO | 4 bytes | 41 | 3.2 |
| | Burst PIO | 8 bytes | 62 | 5.8 |
| | Firmware PIO, write-combined | 64 bytes, possible | 2.9 | 2.8 |
| | Burst PIO, write-combined | 64 bytes, possible | 178 | 31 |
| **Embedded CPU** (eduBOS5, from openPCIE) | PIO | 4 bytes | 3.8 | 0.8 |
| | PIO | 128 bytes | 13.5 | 6.1 |
| **Hardware**, back to back | Firmware PIO | 128 bytes | – | 5.6 |
| | Firmware PIO | 256 bytes | – | 5.6 |
| | Burst PIO | 128 bytes | 205 | 182 |
| | Burst PIO | 256 bytes | 220 | 197 |
| **Our EP** | **DMA** | 128 bytes | **185** | **185** |
| | **DMA** | 256 bytes | **206** | **206** |

### How it was measured
Co-simulation of our RTL against the RC model with no host limit (`max_perf`: no read latency, MPS-sized Completions, infinite credits): [`run-perf.sh`](../../5.sim/run-perf.sh), 2026-12-18. These are our core's own rates. The Linux CPU rows come from its run at 256 bytes; at 128 they differ by 2% at most. Gen1 x1, Max_Payload_Size 128 or 256 as the table says, Max_Read_Request_Size 512. MB/s count data only, without overhead. Board results: [README](../../README.md#rates).

- **Simulated host and real host.** `max_perf` shows what our core can do. A real host takes some away: its memory answers later, and in smaller Completions. Both are set by the RC model's host profiles (`RC_HOST`, [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#host-profiles-the-host-behind-the-rc)):

  | `RC_HOST`, MPS 256 | EP → host alone | Host → EP alone | Both at once | Loop |
  |---|---|---|---|---|
  | `max_perf` | 215.0 | 226.6 | 204.3 / 225.3 | 206.3 / 206.0 |
  | `max_perf`, `MSI_EVERY=2` | | | | 203.0 / 198.3 |
  | `cm5_rpi` (2026-12-22) | 215.0 | 223.1 | 204.7 / 221.3 | 206.2 / 205.6 |
  | `linux_pc` (estimated) | 215.0 | 178.5 | 203.7 / 180.2 | 181.3 / 181.2 |

  The host's Completion size sets host → EP. `cm5_rpi` answers in MPS-sized Completions, fitted to the board, so it runs as fast as `max_perf`. `linux_pc` assumes 64-byte ones (its RCB): 64 of 84 bytes on the line, so host → EP stops near 178. Latency, 0.5-1 µs, costs nothing: 2 KB of reads in flight (4 of 512 bytes, 8 of 256) hide up to about 5 µs (2 µs with MPS-sized Completions).
- **On a board** (Raspberry Pi CM5, MPS 256, MRRS 512, the DMA test, 2026-12-21): EP → host 219.1 MB/s, host → EP 224.3, 0 errors. `cm5_rpi` is within 2 % of both: 215.0 and 223.1. All board runs: [README](../../README.md#rates).
- **Linux CPU:** the RC model sends what such a CPU would: writes back to back, reads one at a time. The model answers fast; a real host's latency makes reads slower still.
- **Hardware:** writes of Max_Payload_Size back to back; 512-byte reads, 8 outstanding. This is our EP's limit. Firmware PIO answers bursts only for reads (–: no such access).
- **Embedded CPU:** not our measurement, but openPCIE's [own](https://github.com/chili-chips/openPCIE/blob/main/3.sw/README.md#4-pio-throughput-bursts-against-1-dw-requests): eduBOS5 at 62.5 MHz as the Root Complex, Gen2, another endpoint. Its firmware fills each packet, and that is what takes the time.
- **DMA:** 8 KB buffers, as `dma_test` uses: Reader and Writer at once, in loopback, from their start to the MSI of the last buffer. An MSI every 64 buffers each way under `max_perf`, else every 32, as LitePCIe's driver (`MSI_EVERY`, [Settings](#settings)).
### One transfer, short or long

Time from the host's first access until it knows the data has arrived, in µs ([the chart](../../6.test/README.md#one-packet-or-many-when-dma-pays-off)). PIO writes end with a 4-byte read of the same BAR, which comes back behind them; PIO reads go one at a time. For DMA the engine is already on, with an empty table, and the clock runs over the descriptor's three register writes, the data, the MSI and the handler's read of the MSI vector. Towards the host, the data already waits in the EP. The 64 KB PIO figures and the eduBOS5 rows are worked out from the rates.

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

The DMA rows leave out the host's software, which adds microseconds or more. Bold: the fastest, or level with it.

### What limits it
- **EP → host: the line** ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)). Burst PIO reaches 182 MB/s of the 210.5 our TX side can send with 128-byte packets, and 197 of 228.6 with 256: it sends each TLP in whole 8-byte words, 19 and 35 (the line itself: 216 and 232, [below](#max_payload_size-128-or-256-bytes)). The DLL's [retry buffer](../4.dll/README.md#retry-buffer) holds several TLPs: with one, each TLP waited for the Ack of the one before, and the DMA got 42 MB/s. The DMA rows are both directions at once, the Writer fed by the Reader. Each engine alone ([DMA test](test/README.md#simulation)): EP → host 215 MB/s at 256 bytes, 190.2 at 128. At 256 that is 37.2 PCLKs a MemWr (256 × 31.25 / 215), counted on the line, `max_perf`:

  | Where the PCLKs of one 256-byte MemWr go | PCLKs |
  |---|---|
  | the TLP itself: STP, header, data, LCRC, END | 35 |
  | idle: `dma_tx` gives the Tx side back every 6 TLPs, about 10 clocks a turn | 1.12 |
  | CplDs for the host's polls | 0.47 |
  | DLLPs: Acks and UpdateFC-NPs for the polls' MRds, an UpdateFC about every 30 µs | 0.39 |
  | SKP, one word every 149 | 0.25 |

  The TL leaves one PCLK between two TLPs, but it never reaches the line: the DLL needs 35 words for a 34-beat TLP anyway ([4.dll](../4.dll/README.md#retry-buffer)).

  **Why 6 TLPs a turn** (`DMA_TX_BURST`). Longer turns win back the idle when EP → host runs alone. But with both ways at once, host → EP loses far more than EP → host gains. MB/s, MPS 256 unless the column says 128; both at once: EP → host / host → EP:

  | `DMA_TX_BURST` | `max_perf`: EP → host alone | both at once | `max_perf`, MPS 128: alone | both | `cm5_rpi`: alone | both | `linux_pc`: alone | both |
  |---|---|---|---|---|---|---|---|---|
  | **6** | 215.0 | 204.3 / 225.3 | 190.2 | 183.2 / 206.8 | 215.0 | 204.7 / 221.3 | 215.0 | 203.7 / 180.2 |
  | 16 | 219.5 | 209.2 / 208.2 | 200.4 | 190.7 / 188.1 | 219.5 | 203.1 / 194.7 | 219.5 | 200.6 / 169.8 |
  | 64 | 222.2 | 203.5 / 179.5 | 205.9 | 191.8 / 172.1 | 221.4 | 203.3 / 174.2 | 221.4 | 203.1 / 155.7 |

  Host → EP alone barely changes: 226.6 (MPS 128: 208.4), 223.1 behind `cm5_rpi`, 178.5-180.0 behind `linux_pc`. At MPS 512 a turn ends after 1536 bytes (`DMA_TX_BURST_BYTES`): 3 TLPs, as long on the line as 6 of 256. The 16 and 64 rows lift that limit too. A turn also holds back the blocks below. A read that comes in ends the turn, but a TLP of theirs that misses the window, such as the firmware's slower answer, waits up to a whole turn: about 7 µs at 6, 76 µs at 64. The 76 µs are past the shortest Completion Timeout a host may use, 50 µs (Base 2.1, 2.8). Measured with the [DMA test in the co-simulation](test/README.md#simulation), `SEED=1`.
- **Host → EP: the read size the host allows** (Max_Read_Request_Size). The Reader alone, 4 KB buffers, the lab RC (128-byte Completions): 62 MB/s at 128 bytes, 117 at 256, 169 at 512. At 512 and with no host limit, the DMA test's Reader alone reaches 224 of 232 with MPS-sized (256-byte) Completions. A host's Completion size sets it: 64-byte ones (a typical RCB) about 178, 128-byte ones about 208.

### Why Loop is slower, and both ways alike
Loop mode is one data flow: the Reader reads the host's buffers, the loopback FIFO feeds the Writer, the Writer writes them back. The Writer gets only what the Reader read, and the Reader waits while the FIFO is full. So both run at one rate. The table's 206.2 / 205.9 differ only at the end: the Writer's last MSI comes after the Reader's.

PCLKs a 256-byte MemWr takes on the EP's Tx, from the rates (256 × 31.25 / MB/s; 35 on the line): EP → host alone 37.2, Loop 38.8 at an MSI every 64 buffers. The gap is the MSIs: each one, and the driver's reads and writes after it. At an MSI every 2 buffers Loop takes 40.3 (203.0 / 198.3). Behind `cm5_rpi`, at every 32: 206.2 / 205.6. At MPS 128 the Writer sets the pace either way, and the Reader waits for it.

### 8-byte accesses and 32-bit BARs: data width is not address width
PCIe uses "64-bit" for two different things:

| | What is 64 bits wide | In the TLP | Our EP |
|---|---|---|---|
| A 64-bit **access** | the data of one CPU load or store: 8 bytes | `Length` = 2 DW | ✅ |
| A 64-bit **BAR** | the address of the window: it may sit above 4 GB | above 4 GB, a 4-DW header with `Address[63:32]` | ✅ BAR2 when prefetchable (below); BAR0, BAR1 32-bit |

A BAR only answers "is this address mine?". How much data follows is up to `Length`. So the same 32-bit BAR takes 4 bytes, 8 bytes or a full 128-byte TLP. That is why the tables here say 4 and 8 bytes, not 32 and 64 bits.

### Prefetchable BAR2: write-combined writes from user space
A BAR2 that is only RAM is prefetchable and 64-bit (`BAR2_PF`; how: [5.tlp](../5.tlp/README.md#hw_pio-pio-in-hardware)). Linux then offers a write-combined mapping (`resource2_wc`): the CPU gathers neighbouring stores into writes of up to 64 bytes, with no kernel driver. Reads gain little: for them, and to free the CPU, use the DMA.

| | Prefetchable BAR2, CPU stores | Other ways |
|---|---|---|
| Linux CPU, writes | up to 64 bytes a TLP instead of 8: 178 MB/s in simulation, against 62; 182 on a Raspberry Pi CM5 host, against 20 and 39 for 4 and 8 bytes. The CPU still moves the data | **DMA:** 206 MB/s, and the CPU is free |
| Linux CPU, reads | little gain: ordinary loads stay small, one at a time | **DMA:** the EP writes the data into host memory, so the CPU has no slow reads to wait for |
| Embedded CPU that builds its TLPs itself | nothing: the bit is about merging loads and stores | **Burst PIO:** 128 bytes a TLP already |

For Linux software:

- **User space** maps `/sys/bus/pci/devices/<BDF>/resource2_wc`. Linux offers that file for a prefetchable memory BAR, where the architecture can map write-combined (arm64; x86 with PAT).
- **A kernel driver** gets the same with `ioremap_wc()`, which ignores the bit: 182 MB/s on the CM5 that way. Without the bit, user space has only the uncached `resource2` (4 or 8 bytes a TLP).
- **The host bridge** puts a 64-bit prefetchable BAR in its prefetchable window, maybe above 4 GB; without one, Linux may use the non-prefetchable window below 4 GB. `resource2_wc` follows the BAR's bit, not the window.
- **Turn it off** with `BAR2_PREFETCH` 0. It is always off with soc_if (`BAR2_SOC_IF` 1).

## Synthesis cost of the DMA
Size and speed of the full build, DMA included: [README](../../README.md#build-options-size-and-utilization); timing over seeds: [4.build](../../4.build/README.md#utilization).

## Max_Payload_Size: 128 or 256 bytes
**Our EP supports 256 (`PCIE_MPS_BYTES` in [`top_pkg`](../top_pkg.sv)), 512 with `PLUS_MPS512B`; the host picks.** It reads what each side supports, then sets one size for both in Device Control, and many hosts leave it at 128. On Linux, `sudo lspci -vvs <BDF>` shows both: `DevCap: MaxPayload 256`, and the size in use under `DevCtl: MaxPayload`. By default Linux gives the EP the size the root port already uses. The kernel option `pci=pcie_bus_perf` raises each port to the most both ends support (and MRRS to the same). We have not tried that on a board.

LitePCIe splits its writes at the MPS the host sets and its reads at Max_Read_Request_Size, so it works with any MPS. MPS limits the TLPs that carry data to the host (DMA writes). Data from the host comes back in Completions, sized by MRRS and the host's RCB. Each TLP costs 20 bytes on the line (STP, sequence number, the 3-DW header the DMA uses below 4 GB, LCRC, END), 24 with a 4-DW header. Gen1 x1 carries 250 MB/s after 8b/10b; DLLPs are not counted here. These are line limits; what we measure is [above](#performance-the-numbers-behind-the-chart):

| MPS | Line efficiency | Line limit, DMA writes | What our RX side must take |
|---|---|---|---|
| 128 B | 86% (4-DW: 84%) | ~216 MB/s | 128-byte MemWr |
| **256 B** | **93% (91%)** | **~232 MB/s** | 256-byte MemWr |
| 512 B | 96% (95%) | ~241 MB/s | 512-byte MemWr |

Our TX side sends each TLP in whole 8-byte words: 210.5 MB/s at most at 128 bytes, 228.6 at 256, 238.8 at 512.

**512: `PLUS_MPS512B`.** 256 gains 6 to 7 points over 128; 512 adds 3 to 4 more. The Raspberry Pi CM5's root port allows 512. What grows: the largest TLP on TX (66 beats, not 34) and a `hw_pio` CplD (128 DWs). The retry buffer doubles to 8 KB (`RETRY_ADDR_WIDTH` 10, 15 TLPs, +2 `RAM_HALF`): a slow host like the CM5 needs about 14 TLPs in flight. What stays: our 64 posted data credits (2 MemWr of 512, not 4 of 256), the TL's receive queues and the firmware's RX window. The reads stay at 256 bytes (`DMA_RD_MAX_DW` 64), 8 in flight: an MRd waits behind a 512-byte MemWr twice as long, and with 4 reads of 512 host → EP fell to 186 MB/s with both ways at once. Many root ports stop at 128 or 256 bytes, and the host sets the smallest MPS on the path. The RC model takes MPS 512 only with a local change so far (`MPS_MAX` 512 in openPCIE_BFM).

In simulation ([DMA test](test/README.md#simulation), `cm5_rpi`, MRRS 512, MPS-sized Completions), MB/s:

| MPS | EP → host alone | Host → EP alone | Both at once | Loop |
|---|---|---|---|---|
| 256 | 215.0 | 223.1 | 204.7 / 221.3 | 206.2 / 205.6 |
| 512 | 226.6 | 221.2 | 200.7 / 206.1 | 205.5 / 205.3 |

So 512 gains EP → host alone; both ways at once and the loop run as fast at 256.

**Pick your host.** One knob, `PLUS_MPS512B` in [`top_pkg`](../top_pkg.sv); the sizes that follow it are in the table there, checked when the build starts.

| Host | MPS | What to set |
|---|---|---|
| Raspberry Pi CM5 | 512 | `PLUS_MPS512B` 1; Linux boot option `pci=pcie_bus_perf`, or Linux keeps 256 |
| x86 desktop, most root ports | 128 or 256 | nothing: 256 is the default, and the host lowers it |
| not known | 256 | nothing; `lspci -vv` shows `MaxPayload` under DevCap (the most) and DevCtl (in use) |

## To do

| Part | Status |
|---|---|
| Timing with the DMA in: [met](../../4.build/README.md#utilization) on every seed, with a [recent nextpnr](../../4.build/README.md#nextpnr-built-from-master) | ✅ done |
| `PLUS_DMA` default stays 0, to keep the default build small, though it runs on the board | ✅ decided |
| `CC_FIFO_40K` (`PLUS_CC_FIFO_HM` 1, the default) on the CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)); the fabric form not yet | ✅ done |
| A DLL retry buffer for several TLPs ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)): EP → host 3 times faster | ✅ done |
| Max_Payload_Size 256 bytes, both ways | ✅ done |
| Completion Timeout, every Completion checked, a stop at a failed read ([above](#when-a-read-fails), [#45](https://github.com/chili-chips/openCologne-PCIE/issues/45)) | ✅ done |
| Board: the driver and `dma_test` on a Linux host ([6.test](../../6.test/README.md#dma-litepcie)) | ✅ done, Raspberry Pi CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)) |
| [64-bit addresses](#64-bit-addresses) for hosts with RAM above 4 GB (`PLUS_DMA_ADDR64`), in simulation | ✅ done |
| The same on a Raspberry Pi CM5, with `DMA_ADDR_WIDTH 64` and no 32-bit DMA overlay: 4 of 4 loads, `dma_test` 0 errors | ✅ done |

## Simulation
Each block bench runs on Verilator from its script in [`sim/`](sim): `bash sim/run-<name>.sh [--seed N] [--dump]`. Each prints `TEST PASSED` or `TEST FAILED`. [`run-lint.sh`](../../4.build/hw_build/run-lint.sh) lints them all (bench phase), and [`run-regression.sh`](../../5.sim/run-regression.sh) runs them. `--addr64` (tx, table, loop, csr) runs a bench with [64-bit addresses](#64-bit-addresses), on a copy of `top_pkg` with `PLUS_DMA_ADDR64 = 1` ([`addr64.sh`](sim/addr64.sh)). The regression runs both.

| Bench | What |
|---|---|
| [`run-tags.sh`](sim/run-tags.sh) | `dma_tags` against a host model: MRRS 128, 256 or 512 by seed, random reads of 2 DWs to MRRS, MRRS changed under queued reads, CplDs split at 64 or 128 bytes and interleaved across reads; the slots in use must reach 2 KB / MRRS (8 at most); gaps between beats, random back-pressure; every beat checked against host memory, in request order. Some reads fail: UR, CA, poisoned, or lost and answered late; or their CplDs cross the timeout. MRds wait in a model of the TL's TX queue. A read sent, then Bus Master Enable cleared, times out; reads held while it is off do not. Transactions Pending only while a read is sent and not completed: not for one held or dropped, nor for data the Reader has not taken. Some Completions fit no request, or have one field wrong. Which TLPs reach the DMA is `tb_tlp_rx`'s job: it checks the TL's `cpl` and `dma_csr` flags |
| [`run-split.sh`](sim/run-split.sh) | `dma_top`'s RX side: random MRd and MWr down to `rx_dn`, 3- and 4-DW headers, random Requester IDs, gaps and back-pressure. Each TLP arrives whole and unchanged; `dn_req` is set on the first beat of a MRd only, never on a MWr |
| [`run-tx.sh`](sim/run-tx.sh) | `dma_tx` between a TL model (`tready` low only between TLPs, while a largest TLP would not fit) and a `trn_bridge` model (a TLP whole once started, whatever `tready` says). Random MRds and MemWrs, and CplDs as `dma_csr` sends them. Every TLP on the Tx side checked whole, in each source's order, no beat from below lost. It also pauses at random: no MRd or MemWr may start under `pause`. The TL model grants 1 to 8 non-posted header credits, or infinite ones, and counts each request 3 clocks late, as `tlp_tx`, and shows it a clock after its first beat (`nph_in`); one TLP in 8 from below is an MRd. An MRd may start only with a credit for it and for every request ahead of it. `--addr64`: half of them at 4 GB or above, with 4-DW headers |
| [`run-table.sh`](sim/run-table.sh) | `dma_table`, its table and its cut, against a model of LitePCIe's rules, in the driver's phases: table reset, Prog pushes (some into a running engine, some past a full table), Loop mode or not, MPS/MRRS 128 to 512, buffers at any 8-byte address. Each piece cut at the next multiple of its size, the level and the loop status checked every clock. `--addr64`: address [63:32] with `table_we`, some descriptors across 4 GB; without, a random `table_we` value must be ignored |
| [`run-loop.sh`](sim/run-loop.sh) | the engines end to end, as `dma_test` runs them: tables filled as the driver fills them, Reader, loopback, Writer, `dma_tags` and `dma_tx`, against a host model at TLP level (CplDs split at its RCB, interleaved). Prog and Loop mode, MPS 128 or 256, MRRS 128 to 512, the driver's stop sequence. Checks TLP sizes, IRQs, loop status, levels, and every RX buffer against its TX buffer. In every third phase a read is refused or lost: the Reader stops there, and the next phase runs clean. `--addr64`: buffers below 4 GB, above it (`0x10_1000_0000`), or across it (4 to 8 KB, one starting a page below 4 GB, on the Writer's side below 8 GB); each TLP's header size against its address (2.2.4.1) |
| [`run-csr.sh`](sim/run-csr.sh) | `dma_csr` through MemWr and MemRd TLPs, as the driver's `readl`/`writel` send them, and multi-DW ones: every CplD header, the identifier, scratch, pcie_phy, the DMA bank (strobes, values, status), bus_errors, the MSI (vector, enable, clear, one MSI held until taken), bme_drops, a 4-DW header dropped. `table_we`: address [63:32] with `--addr64`, read back; ignored without |

Mutants caught (a bug put in by hand; the bench must fail): data dropped, the IRQ flag ignored, a CplD one beat long, the MSI not released, no byte swap on reads. Each Completion check left out, a tag reused unchanged after a timeout, a timeout too soon, never, or in the middle of a CplD, a Reader that goes on after a failed read or reports its buffer done. With 64-bit addresses: always 3 DWs, always 4 DWs, DW2 and DW3 swapped, no carry into address [63:32] in the table's cut, the Reader's `table_we` value not kept, the Writer's address [63:32] dropped. Credits: an MRd without the `fc_nph` gate, or without the requests still on their way to the TL, or with `nph_in` stuck at 0. DMA test: [its own bench](test/README.md#simulation).

**Co-simulation** ([5.sim](../../5.sim/README.md)). With `PLUS_DMA = 1`, `make EP=rtl run` (tester and `A7RC=1`) passes, with the PIO going through `dma_top`. `make EP=rtl LITEPCIE=1 run` adds the tester's LitePCIe stage ([openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM), `litepcie_host.h`): what the driver and `dma_test` do, on the RC's memory. It covers the probe (identifier, scratch, PHY registers), Prog mode (the n-th MSI must find its buffers in memory), Loop mode with the driver's interrupt handler and stop, and every RX buffer against its TX buffer. It passes with 0 violations: 128 buffers of 512 bytes in Prog mode, then 384 each way in Loop mode, 24 MSIs (an IRQ every 32 buffers); with 8 KB buffers ([`run-perf.sh`](../../5.sim/run-perf.sh), `max_perf`, every 64) 128 a table, 384 each way, 12 MSIs. The RC model keeps a table of at least 64 KB, because in Loop mode the Reader runs on alone: a table of 8 small buffers was read again before the handler refilled it. This stage found the MSI starvation [above](#architecture); `MSI_EVERY=1` (regression `rtl-msi-every1`) found a Completion request lost to an MSI that started in the same clock.

With [64-bit addresses](#64-bit-addresses) the stage takes its buffers where `A7RC_LP_BASE` says. It passes with 8 KB buffers above 4 GB (`0x10_0100_0000`, the MSI at `0xF_FFFF_FFFC`: `run-perf.sh PLUS_DMA_ADDR64=1`, regression `perf-a64`), and across 4 GB (`A7RC_LP_BASE=0xFFFFF000`: the Reader's first buffer crosses it, the Writer's lie above it). The 64-bit build also passes the tester and `A7RC=1`, with its buffers below 4 GB.

## References
- LitePCIe: [github.com/enjoy-digital/litepcie](https://github.com/enjoy-digital/litepcie), `frontend/dma.py`, `core/msi.py`, `software/kernel`
- PCI Express Base Specification 2.1: 2.2.9 (Completions), 2.3.1.1 (RCB), 2.3.2 (Completion handling), 2.4.1 (ordering), 2.8 (Completion Timeout), 6.1.4 (MSI)

--------------------
#### End of Document
