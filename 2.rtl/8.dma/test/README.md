# DMA test: frames both ways over the DMA

A frame generator in front of the Writer (EP → host) and a checker behind the Reader (host → EP), each at full rate, alone or both at once (`PLUS_DMA_TEST`). The idea and the first seed are Goran Mahovlic's (Intergalaktik): `PLUS_DMA_FRAMESRC` and his host checker. How to run it, the frame and the faults: [6.test](../../../6.test/README.md#dma-test-plus_dma_test).

## Blocks

| Block | What it does |
|---|---|
| [`dma_frame_pkg`](dma_frame_pkg.sv) | the frame: header, text, pixels, trailer; the scenes, the slide, the overlay's font. Bit for bit as the host's model, [`dma_frame.h`](../../../6.test/1.sw/host/dma_frame.h) |
| [`dma_frame_src`](dma_frame_src.sv) | walks a frame word by word and works out its 4 pixels. The slide moves across a word a step, so one source counter serves all 4; what depends on the row only is worked out once a row |
| [`dma_frame_gen`](dma_frame_gen.sv) | the generator: one word a clock while the Writer takes it; the trailer's sums; one fault in N frames |
| [`dma_frame_chk`](dma_frame_chk.sv) | the checker: the Reader's word registered, then 3 stages: follow the frame and resync after a lost one; the logos in; compare and count. Never stalls the Reader |
| [`dma_frame_rom`](dma_frame_rom.sv) | the logos, 7,680 bytes, read-only block RAM with two read ports: one for the generator, one for the checker |
| [`make-logos.py`](make-logos.py) | the logos from [`0.doc/artwork`](../../../0.doc/artwork) to 4 colours, 128 x 48: `dma_frame_logo_pkg.sv` and the host's `dma_frame_logos.h` |

## Registers
BAR0 `0xC800` (LitePCIe offset `0x4800`), bank 9 of [`dma_csr`](../dma_csr.sv):

| Offset | Register | Bits |
|---|---|---|
| `0x00` | id | `0x46540002`: frame format v2 in [7:0]; [8] logos built in |
| `0x04` | ctrl | [0] generator on, [1] checker on (0 → 1 restarts that side), [4:2] scene, [5] overlay, [6] buffer words, [7] stop at the first error, [10:8] pace, [15:11] demo |
| `0x08` | size | [11:0] width, a multiple of 4; [27:16] height (320 x 240) |
| `0x0C` | limit | frames to send; 0: no end |
| `0x10` | sent | frames sent |
| `0x14` | fault | [2:0] kind, [31:16] one frame in N |
| `0x18` | planted | faults planted |
| `0x1C` | bsize | the Writer's buffer, bytes: where the generator puts its buffer words |
| `0x20` | frames | frames checked |
| `0x24` | errs | [7:0] sync, [15:8] seq, [23:16] geom, [31:24] sum; each stops at 255 |
| `0x28` | pix | pixel words wrong |
| `0x2C`, `0x30` | first_seq, first_pos | the first bad frame word: its frame, its word ([31] valid) |
| `0x34` | us | the time, µs, free-running (a PCLK strobe divider) |
| `0x38` | bufs | buffer words checked |
| `0x3C` | berrs | [7:0] bseq: buffer words wrong, stops at 255; first bad one: [30] no magic, [31] valid |
| `0x40`-`0x4C` | text | the overlay's characters 16-31, the host's |
| `0x50`, `0x54` | bfirst_exp, bfirst_rcv | the first bad buffer word: the number expected, received |
| `0x60`-`0x88` | record | the first error, any kind: the table below |

**Buffer words** (ctrl [6]). Word 0 of each DMA buffer is `{number, "OCPB"}` (`0x4250434F` in [31:0]), the buffer's rank since that side's start; the frame stream goes on in word 1. h2c: the host numbers the buffers it fills, the checker expects the Reader's (it ends a buffer at the Reader's retire). c2h: the generator numbers them, the host checks. Read bseq beside the frame errors: **bseq > 0** is the wrong buffer, the host's side (stale, skipped, repeated; bfirst_rcv says which it got). **bseq 0 with frame errors**: the data changed in the card or on the link. A wrong buffer also breaks its frames, so sync and sum count too.

**First-error record** (checker, h2c), taken at the first error of any kind, kept until the checker restarts:

| Offset | Field |
|---|---|
| `0x60` | [2:0] kind: 1 sync, 2 seq, 3 geom, 4 pix, 5 sum, 6 bseq; [8] halted; [31] valid |
| `0x64` | the time then, µs |
| `0x68`-`0x74` | the word expected (`0x68` low), received (`0x70` low) |
| `0x78`, `0x7C` | the buffer's number, the word in it (0: its buffer word) |
| `0x80`-`0x88` | the link counters then, 16 bits each: `0x80` code errors, Naks received; `0x84` Recovery, replay timeouts; `0x88` link downs |

**Stop** (ctrl [7]): at the first error the checker halts its Reader stream and the generator, so the DMA stops with the bad buffer still in host memory (`0x78` names it). The host dumps it, then clears ctrl [7] to go on, or takes ctrl [1] 0 → 1 to restart and clear. c2h errors are the host's to find: it stops reading itself.

**Frame v2.** Word 2 of the header is the time, `{0, µs}`: the generator's clock as the header goes out; the host puts its own in. It is in the sums, not checked. The text is in words 3-6, the pixels from word 7. The host tool reads id, then bsize, bufs, berrs, bfirst and the record; [`dma_frame.h`](../../../6.test/1.sw/host/dma_frame.h) has the offsets (`DFT_REC_*`) and checks c2h the same way.

[`dma_top`](../dma_top.sv) puts the generator in front of the Writer while it is on, in place of the loopback. It waits while the Writer is off, which would drop its words. The checker takes the Reader's stream while it is on. With `PLUS_DMA_TEST = 0` the logic is the same as before.

## `dma_spi_tap`: the loopback's data on the JTAG pins

What the host sent, read from outside over the card's JTAG cable, for the [demos between two PCs](../../../6.test/2.a7rc-tests/README.md#demos). [`dma_spi_tap`](dma_spi_tap.sv) (`PLUS_DMA_SPI` in [`top_pkg`](../../top_pkg.sv)) takes a copy of the DMA loopback's stream, or the DWs the host writes to its registers, and holds them in a 32 KB FIFO.

GateMate has no user JTAG, but its JTAG pins are `IO_WA` pins that a design may take after the configuration (DS1001, 3.4), the same four as Cologne Chip's ILA (UG1005). **With them the chip's JTAG is gone until the next power-up.**

| JTAG pin | Package pin | SPI |
|---|---|---|
| TCK | `IO_WA_A5` | SCK, up to PCLK / 12 |
| TDI | `IO_WA_A4` | MOSI |
| TDO | `IO_WA_B3` | MISO |
| TMS | `IO_WA_B4` | SS# |

**A frame,** SPI mode 0, MSB first:

| Line | What goes over it |
|---|---|
| MOSI | the key, `0x4F43_5031` ("OCP1"), then anything |
| MISO | high-Z up to the key's last bit, then a 64-bit status, then the words waiting, host byte A first; after them, 0 |
| status | [63:48] ID `0x5031`, [47] link up, [46:32] words waiting, [31:0] words taken since the link came up |

The key turns the tap on for about 2 s, and each word read for 2 s more. While it is on, the loopback waits when the FIFO is full, so no word is lost. Off, the FIFO is empty and the loopback runs as without the tap.

| BAR0 | | Register |
|---|---|---|
| `0xCC00` | RO | [31:16] ID, [15] on, [14:0] words waiting |
| `0xCC04` | RO | words taken since the link came up |
| `0xCE00`-`0xCFFF` | WO | each DW the same: the next 4 bytes, for PIO. Two make a word. Nothing waits here: with the tap off, or the FIFO full, they are lost, and `0xCC04` shows it |

The MISO buffer carries `(* keep *)`: no net leaves it, so synthesis would drop it, and the tap with it. [`build-ep.sh`](../../../6.test/2.a7rc-tests/build-ep.sh) checks that it is still there.

## Size

What the test adds to the build, and how it meets timing:

- **Logos:** 4 `RAM_HALF`, and their counters and palettes, twice.
- **Two of everything:** the generator and the checker each walk the frame, so the pixel logic is there twice.
- **Buffer words, record, stop, time:** 1,688 LT halves (about 850 CPE) and 610 flip-flops, no RAM: the buffer words and frame v2 221 FF, the record 206, the time 103, the link counters 80, stop none. `PLUS_DMA` with the test, no other option: 31,605 of 40,960 LT halves, 7,871 FF, 22 RAM halves; PCLK 36.2 MHz (31.25 needed).
- **All options plus the test** fit the CCGM1A1. Some seeds stall in nextpnr's "Strict legalising" ([nextpnr#2015](https://github.com/YosysHQ/nextpnr/issues/2015)): take another seed.
- **Timing fixes:** the generator's sums take each word a clock after it goes out; it decides a frame's fault a clock before the header; the overlay looks up both glyph rows, then picks one.

## Simulation
`bash sim/run-frame.sh [--seed N] [--phases N] [--nologos] [--mutant N] [--dump]` prints `TEST PASSED` or `TEST FAILED`. [`run-lint.sh`](../../../4.build/hw_build/run-lint.sh) lints it (bench phase).

| Bench | What |
|---|---|
| [`run-spi-tap.sh`](sim/run-spi-tap.sh) | [`dma_spi_tap`](dma_spi_tap.sv) (`PLUS_DMA_SPI`), the loopback's copy on the JTAG pins: a random stream and PIO writes in, an SPI master at PCLK / 12 to PCLK / 40 out. Every word once and in order; the stream waits on a full FIFO, 32 KB of PIO writes fit without a stop; a wrong key stays high-Z; off by itself after 2 s without a reader |
| [`run-frame.sh`](sim/run-frame.sh) | generator and checker against the host's own model, [`dma_frame.h`](../../../6.test/1.sw/host/dma_frame.h), through DPI: random sizes, scenes, pace, demo and text; the Writer taking words in random gaps, the Reader giving them in random gaps. Every generator word as the model's; the model's checker finds each fault the generator plants; the EP checker's registers equal the model's on the same words. Each fault kind both ways. Buffers of random sizes, words on or off; stale phases (every 2nd or 3rd buffer a copy of the one before): bseq counts each, both ways. The record as the model's, with the time and link counters of its clock; stop phases halt both sides at it. `--nologos`: without the ROM |

Mutants caught (`--mutant N`, 16 of 16): the source word's wrap off by one, the generator's sum, no seq errors, a pixel unchecked, the demo's turns, the logos' bounce, the trailer before its sums, a resync that keeps the old step; the buffer number off by one, the Writer's buffer a word long, the Reader's buffer ends missed, the record's sum halves swapped, no halt, a slow microsecond, the time word not the header's, no link counters.

**DMA test in the co-simulation.** With `PLUS_DMA_TEST = 1`, `make EP=rtl LITEPCIE=1 A7RC_CASE=dma-frame run` runs [`usercode/a7rc_dma_test.h`](../../../5.sim/usercode/a7rc_dma_test.h): each way clean, each fault kind each way, stale h2c buffers, both at once; every word checked by `dma_frame.h`, buffer words on, the record checked. It passes with 0 violations. Rates at MPS 256, 64 KB a run in buffers of 512 bytes, steady state only (the window and its rules: the file's header). First our core's own, with no host limit (the RC model's `max_perf`), then behind a host (`RC_HOST`, [host profiles](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#host-profiles-the-host-behind-the-rc)), 2026-12-18:

<table>
<tr><th><sub>Host</sub></th><th><sub>Run</sub></th><th><sub>EP → host, MB/s</sub></th><th><sub>host → EP, MB/s</sub></th></tr>
<tr><td rowspan="2"><sub><b>none</b> (<code>max_perf</code>)</sub></td><td><sub>one way at a time</sub></td><td><sub><b>215</b></sub></td><td><sub><b>224</b></sub></td></tr>
<tr><td><sub>both at once</sub></td><td><sub>205</sub></td><td><sub>223</sub></td></tr>
<tr><td rowspan="2"><sub>Raspberry Pi CM5 (<code>cm5_rpi</code>, 2026-12-22)</sub></td><td><sub>one way at a time</sub></td><td><sub>215</sub></td><td><sub>228</sub></td></tr>
<tr><td><sub>both at once</sub></td><td><sub>200</sub></td><td><sub>206</sub></td></tr>
<tr><td rowspan="2"><sub>x86 desktop (<code>linux_pc</code>, estimated)</sub></td><td><sub>one way at a time</sub></td><td><sub>215</sub></td><td><sub>178</sub></td></tr>
<tr><td><sub>both at once</sub></td><td><sub>195</sub></td><td><sub>181</sub></td></tr>
<tr><td colspan="2"><sub>the line's limit, Gen1 x1</sub></td><td><sub>229: 256 of 280 bytes</sub></td><td><sub>232 with 256-byte CplDs; 190 with a host's 64-byte ones (64 of 84 bytes)</sub></td></tr>
</table>

The board, for comparison (Raspberry Pi CM5, 2026-12-21): 219.1 MB/s EP → host, 224.3 host → EP, 0 errors. The `cm5_rpi` model is within 2 % of both: fitted to the board, it answers our reads in MPS-sized Completions ([Rates](../../../README.md#rates)).

Both at once, each way gives up a little: the EP sends its reads and Acks on the same lane as its writes. At MPS 128, no host limit: one way at a time 191 MB/s EP → host (limit 211) and 207 host → EP; both at once 181 / 201. The Tx turns behind these numbers: [why 6 a turn](../README.md#what-limits-it).

--------------------
#### End of Document
