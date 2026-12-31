# Tests with the Artix-7 RC

Our EndPoint on a GateMate against [openPCIE](https://github.com/chili-chips/openPCIE)'s Root Complex on an Artix-7 (A7RC), side by side in the [openPCIE backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb), Gen1 x1. The results in short, and the videos: [6.test](../README.md#interoperability-with-artix7-rc).

  * [Setup](#setup)
  * [Bitstreams](#bitstreams)
  * [Interoperability test](#interoperability-test): [run it](#run-it), [what it does](#what-it-does), [the 34-minute run](#the-34-minute-run)
  * [Demos](#demos): [a picture](#a-picture-from-one-pc-to-another), [a game and a drawing page](#a-game-and-a-drawing-page)
  * [How the data leaves the GateMate](#how-the-data-leaves-the-gatemate)
  * [PHY settings](#phy-settings): spread spectrum, and why `PHY_PLL_CI` is 4

| Folder | What is in it |
|---|---|
| [`build-ep.sh`](build-ep.sh) | builds our bitstream, for the test and for the demos |
| [`1.interop-test`](1.interop-test) | [`rc-interop.py`](1.interop-test/rc-interop.py): one command loads both boards, runs PIO, bursts and DMA, prints the rates and PASS or FAIL. [`rc-interop.tcl`](1.interop-test/rc-interop.tcl) is its Vivado side |
| [`2.demos`](2.demos) | Two PCs: [`rc-send.py`](2.demos/rc-send.py) (a picture) or [`rc-live.py`](2.demos/rc-live.py) (a game, a drawing page) on the RC's side, [`ep-receive.py`](2.demos/ep-receive.py) on the endpoint's |
| | Shared: [`rc_loop.py`](2.demos/rc_loop.py) and [`rc-loop.tcl`](2.demos/rc-loop.tcl) (the RC over JTAG), [`ep_tap.py`](2.demos/ep_tap.py) (the GateMate over the Pico), [`live.py`](2.demos/live.py) (the game's and the drawing's scenes) |

## Setup

<div align="center">
  <img alt="The backplane with the Artix-7 on its baseboard and the ULX5M-M2 card, a Xilinx Platform Cable USB and a Raspberry Pi Pico as JTAG probes" width="60%" src="../../0.doc/1.pcb/A7RC-with-ULX5M-M2.png">
  <br><em>Both cards in the openPCIE backplane, each with its own JTAG probe</em>
</div>

| | Endpoint | Root Complex |
|---|---|---|
| Card | [ULX5M-M2 v0.2](../../1.pcb/README.md) (GateMate CCGM1A1), VDD_CORE at 1.1 V (jumper J3, pins 2-3) | SQRL Acorn CLE-215+ (Artix-7 200T), on an Acorn Baseboard Mini (M.2 to slot) |
| Backplane | M.2 connector J7, marked RC4 | slot J5, marked EP4. The two are wired straight to each other, TX to RX, so either end may sit in either |
| JTAG | a [Raspberry Pi Pico](../../0.doc/1.pcb/test-results/Artix-7-RC---2026-12-24/ULX5M-M2-with-Pico-JTAG.jpg) with DirtyJTAG | Xilinx Platform Cable USB |
| Loaded with | [openFPGALoader](https://github.com/trabucayre/openFPGALoader) | Vivado |

The common 100 MHz REFCLK comes from the backplane, but only to a card that holds CLKREQ# low; both designs do. **Seat the M.2 card flat:** it is 60 mm long, the backplane has no standoff there, and a CLKREQ# pin without contact means no clock and no link.

This is the Direct link, card to card.

## Bitstreams

| Bitstream | For | Build |
|---|---|---|
| `ep.bit` | the test | here, in Linux or WSL: `bash build-ep.sh` |
| `ep-spi.bit` | the demos | `SPI=1 bash build-ep.sh 3 ep-spi.bit` (3 is the seed) |
| `top.bit` | the test, and the picture demo | openPCIE, with Vivado: [Host memory for an endpoint's DMA](https://github.com/chili-chips/openPCIE/blob/main/2.rtl/README.md#host-memory-for-an-endpoints-dma) |
| `top-live.bit` | the game and the drawing page | the same, with `set ::live 1` |

`build-ep.sh` builds a copy of the repository with BAR2, the DMA and its test logic on. It takes about 10 minutes, and stops with an error if PCLK does not reach 31.25 MHz: take another seed then. `CI=n` sets another `PHY_PLL_CI` ([below](#phy-settings)).

## Interoperability test

### Run it

```sh
python3 1.interop-test/rc-interop.py --rc-bit top.bit --ep-bit ep.bit --picture
```

Both cables are in one PC, so nothing is touched between runs. It takes about a minute:

```
openCologne-PCIE endpoint, openPCIE Root Complex: interoperability test, 2026-12-24 01:35
RC: top.bit loaded into the xc7a200t_0
EP: ep.bit
load 1 of 1: PASS, 1397:cc00 at Gen1 x1, 0.1 GB by DMA in 0.8 s
picture: .../rc-interop.2026-12-24.013521/frame.png

MB/s            B a TLP          write           read
Singular PIO          4           3.84           0.53
Burst PIO           128          13.56           5.15
DMA                 128          195.1          205.1
DMA                 256          219.2          222.3
PIO: the RC writes and reads the endpoint. DMA: the endpoint writes and reads
the RC's memory. MB/s: 10^6 bytes of data a second.

data:  0.1 GB by DMA, 1200 frames checked pixel by pixel
link:  0 code errors, 0 Naks received, 0 Recoveries, 0 replay timeouts, 0 link downs
       RC to EP: 1.2e+09 bits while the DMA ran, 0 errors: BER < 2e-09 (95 %)

PASS: 1 of 1
```

- **DMA runs at the pace of the line.** 256-byte TLPs, with 20 bytes of overhead each, carry at most 231.9 MB/s at Gen1 x1. Ours reach 95 % of it writing and 96 % reading, close to what the [CM5 board](../README.md#with-a-real-host) gave.
- **PIO runs at the pace of the RC's CPU.** Its firmware builds every TLP a word at a time, and a read waits for its Completion. BAR0 and BAR2 give the same.

| Option | Default | Meaning |
|---|---|---|
| `--rc-bit`, `--ep-bit` | | the bitstreams; a board without one keeps what it runs |
| `--loads N` | 1 | load the endpoint and test, N times: each load calibrates its PLL anew. Without `--ep-bit`, N runs on the load it has |
| `--rounds N` | 100 | DMA rounds at each packet size: 100 take 0.6 s, 200,000 about 20 minutes, for a BER |
| `--out DIR` | `rc-interop.<time>` | `results.json` with every number, Vivado's log, the picture |
| `--picture` | | save a frame from the RC's memory |
| `--no-bar2` | | an endpoint without BAR2: PIO in BAR0 only. Otherwise a run without BAR2's PIO fails |
| `--ep-cable`, `--ep-freq` | `dirtyJtag`, 250000 | openFPGALoader's cable and its clock |

`VIVADO` and `OPENFPGALOADER` name the tools when they are not on `PATH`. The exit code is 0 for PASS, 1 for FAIL, 2 when the test could not run, so a script can call it. Python 3.8 or newer, no packages.

### What it does

1. **Loads** both FPGAs over JTAG, then resets the RC over JTAG: link training, enumeration, its self-test. No button, no power cycle.
2. **PIO,** 100 times in BAR0 and in BAR2: 32 words written and read back, first a word a TLP, then all 32 in one.
3. **DMA write:** our [picture generator](../README.md#dma-test-plus_dma_test) fills 248 KB of the RC's memory.
4. **DMA read:** our EP reads the same bytes back, and its checker compares every pixel, frame number and checksum. Steps 3 and 4 repeat with a new picture each time, at Max_Payload_Size 128 and at 256.
5. **Control:** the RC flips one bit in its memory. The checker must find exactly that one, or a clean count would prove nothing.
6. **Report:** the script reads the results, and our [link counters](../README.md#link-counters), out of the RC's memory over JTAG.

**PASS** needs every check above, all `--rounds` done, and none of our five link counters moved from the first PIO to the last DMA. A replay repairs a bad TLP, so the data alone would hide a poor signal. A load with a single code error therefore fails, though every byte arrived right.

<div align="center">
  <img alt="A frame our DMA wrote into the RC's memory, read out over JTAG: the logo scene, frame number 5 in its top line" width="40%" src="../../0.doc/1.pcb/test-results/Artix-7-RC---2026-12-24/frame-from-RC-memory.png">
  <br><em><code>--picture</code>: a frame our DMA wrote into the RC's memory, read out over JTAG</em>
</div>

The RC's side: [the memory](https://github.com/chili-chips/openPCIE/blob/main/2.rtl/README.md#host-memory-for-an-endpoints-dma) and [the firmware](https://github.com/chili-chips/openPCIE/blob/main/3.sw/README.md#5-interoperability-test-with-an-endpoints-dma) in openPCIE.

### The 34-minute run

The same test, only longer. It has nothing to do with the demos: nobody presses anything, and no picture comes over JTAG.

```sh
python3 1.interop-test/rc-interop.py --rc-bit top.bit --ep-bit ep.bit --rounds 350000
```

- **The loop** runs in the RC's firmware. A round is steps 3 and 4 [above](#what-it-does): our generator, in the GateMate, writes 6 frames into the RC's memory, and our DMA reads them back. 350,000 rounds at each of the two packet sizes make 4,200,000 frames, 355.5 GB. JTAG only starts the run, and reads the results at its end.
- **The data** is compared in hardware, at full rate: our checker, in the GateMate too, knows what every pixel must be, and counts the wrong pixels, frames and buffers. The RC's firmware adds the counts up after each round.
- **The link** has [five counters](../README.md#link-counters) of its own, in our EP: code errors, Naks, Recoveries, replay timeouts, link downs. They show an error that a replay has already repaired, which the data cannot.
- **The checker itself** is tested at the end of the run: the RC flips one bit in its memory, and exactly that one must be found.

**Result: every count was 0.** That is 4.2e12 bits from the RC without an error, a bit error rate below 7.2e-13 (95 %). The spec asks for 1e-12.

## Demos

Each PC has the cable of one FPGA only. What is made on the first is seen on the second.

<div align="center">
  <img alt="The demo setup: the first PC drives the Artix-7 RC over a Xilinx Platform Cable USB; the RC's CPU makes the picture in its memory; the GateMate endpoint's DMA reads it over PCIe Gen1 x1 in the openPCIE backplane, the only path between the two; a Raspberry Pi Pico reads it out of the GateMate's JTAG pins as SPI, and the second PC shows it full screen" width="90%" src="../../0.doc/6.test/a7rc-demos.drawio.png">
  <br><em>The demos, from the first PC to the second (<a href="../../0.doc/6.test/a7rc-demos.drawio">draw.io source</a>)</em>
</div>

**Does it really go over PCIe?** It has no other way. Each JTAG cable ends in its own FPGA, and on the backplane the slots' own JTAG pins are not connected. PCIe is the only data path between the two cards. With the link down, nothing arrives.

**Start the second PC first.** It loads `ep-spi.bit`, fills the screen, and waits. Esc makes it a window, F11 changes between the two:

```sh
python3 2.demos/ep-receive.py --ep-bit ep-spi.bit
```

It takes a picture, the game and the drawing page alike; it shows whatever comes.

### A picture from one PC to another

```sh
python3 2.demos/rc-send.py --rc-bit top.bit
```

Choose a picture, choose how it goes, press Send. The window shows how long PCIe took:

| Way | Who moves the bytes | One TLP carries | On the boards | |
|---|---|---|---|---|
| **DMA** (default) | our DMA Reader fetches them from the RC's memory | up to 256 bytes | 0.49 ms | 182 MB/s |
| **Burst PIO** | the RC's CPU writes them | 128 bytes | 6.42 ms | 14.0 MB/s |
| **Singular PIO** | the RC's CPU writes them | 4 bytes | 29.2 ms | 3.1 MB/s |

Measured with one photo of 81,870 bytes (90,112 with headers and padding), sent once each way. Every byte arrived right, with no link errors. With JTAG and SPI the same photo took about 4.4 s: the cables set the pace, not PCIe.

- **The time is PCIe only,** and the RC's firmware takes it. For DMA it runs from the Reader's start until the last byte is back in the RC's memory: the DMA is in loopback, and its Writer returns them all. For PIO it runs from the first write until a read sent behind the last one is answered, so every byte has landed.
- **The receiver's pace is not in it.** Each part waits until the GateMate's 32 KB buffer is empty, and then fits into it.
- **The picture** goes as a JPEG, in parts of up to 32 KB, each with a CRC-32. A damaged part is dropped, not shown. The endpoint counts what it took, and the firmware compares.

| `rc-send.py` | Default | Meaning |
|---|---|---|
| `--rc-bit` | | the bitstream; without one the board keeps what it runs |
| `--picture FILE` | a test card | the picture to start with |
| `--by` | `dma` | `dma`, `burst` or `pio`; `all`: one after the other, with `--once` |
| `--once` | | no window, send once |
| `--quality` | 88 | JPEG quality |
| `--size WxH` | 800x600 | the picture is fitted into this many pixels |

### A game and a drawing page

The picture moves, and both screens show it at once.

```sh
python3 2.demos/rc-live.py game --rc-bit top-live.bit
python3 2.demos/rc-live.py draw --rc-bit top-live.bit
```

- **`game`:** a bird flies about. A click, or Space, starts a game: the bird goes through pipes, and jumps on every click.
- **`draw`:** what the mouse draws or writes, over a background picture. Six colours, an eraser, four sizes of the pen (the mouse wheel changes them too).

**Who does what.** The first PC runs the game and tells the RC what the scene looks like now. The RC's CPU, eduBOS5, draws the picture. Our DMA Reader fetches it over PCIe, and the second PC shows it.

1. **JTAG carries a description, not pictures.** It moves about 20 KB/s, and one 640x360 picture has 691 KB. So the bird's 15 pictures, for its wings and its tilt, go into the RC's memory once, at the start. After that go only the numbers that changed: which of the 15, and where the bird and the pipes are. For the drawing: the pieces of 16x32 pixels that the pen touched.
2. **The RC makes the picture:** 640x360 in 16 colours, packed as runs of one colour. A picture of the game is about 1.5 KB that way.
3. **DMA takes it** to the GateMate, in about 0.02 ms.
4. **The Pico reads it out,** and the second PC unpacks and shows it.

The first PC draws the same scene for its own window ([`live.py`](2.demos/live.py)). The drawing's background goes over once, as a JPEG.

**On the boards** the game ran at 41 to 50 pictures a second, every sum right, with no link errors. The drawing page ran on them too; its rate was not noted.

**Lost bytes show.** The RC adds up what came by JTAG; the first PC compares the sum with its own, and sends again if they differ. The second PC checks a sum over each picture: a damaged one is dropped, and the next replaces it. The drawing page also sends up to 16 of its pieces again every quarter of a second, in turn, so a lost one comes back.

| `rc-live.py` | Default | Meaning |
|---|---|---|
| `--rc-bit` | | the bitstream; without one the board keeps what it runs |
| `--background FILE` | a sunset | `draw`: the picture behind the drawing |
| `--seconds N` | | no window: it plays or draws by itself for N seconds, and prints how many pictures went |
| `--tck HZ` | the cable's own | the JTAG clock |

| `ep-receive.py` | Default | Meaning |
|---|---|---|
| `--ep-bit` | | the bitstream, loaded only if it is not running yet |
| `--save JPG` | | no window, wait for one picture and save it |
| `--khz` | 1000 | the SPI clock, up to 2500 |
| `--ahead` | 1 | USB packets on the way at once, up to 4 |

The first PC needs Python with [Pillow](https://python-pillow.org) and Vivado's `xsdb`. The second needs Python with Pillow and [pyusb](https://github.com/pyusb/pyusb), and openFPGALoader. On Windows, `LIBUSB_DIR` names the folder of `libusb-1.0.dll` when it is not beside openFPGALoader.

## How the data leaves the GateMate

The chip has no user JTAG, as the Artix-7 has. But its four JTAG pins may become ordinary pins once it is configured, as for Cologne Chip's own logic analyzer ([UG1005](../../0.doc/0.Cologne-Chip/ug1005-GateMate-ILA.Aug2025.pdf)). With `PLUS_DMA_SPI`, [`dma_spi_tap`](../../2.rtl/8.dma/test/README.md#dma_spi_tap-the-loopbacks-data-on-the-jtag-pins) puts a copy of our DMA Reader's data on them, as SPI, and the Pico clocks it out. PIO writes go to its register at BAR0 `0xCE00`.

- **JTAG is gone while this bitstream runs.** To load another one, turn the board off and on.
- **No byte is lost.** When the second PC is slower than PCIe, the DMA waits.

## PHY settings

Every PHY setting is at its default in [`top_pkg`](../../2.rtl/top_pkg.sv). One of them is there because of this pair: `PHY_PLL_CI`, the integral gain of the SerDes PLL's loop filter, **4 instead of 1** ([#82](https://github.com/chili-chips/openCologne-PCIE/issues/82)).

**What we saw.** At 1 the link had bit errors both ways. No data arrived wrong, since the DLL replays a bad TLP, but the counters moved. The backplane's REFCLK has spread spectrum on: resistor R16 pulls `SS_SEL_TRI` of its [clock generator](https://github.com/chili-chips/openPCIE/blob/main/1.pcb/1.datasheets/ClkGen--PI6CG18801.pdf) high, which gives -0.5 %. PCIe allows that. REFCLK then slides between 100 and 99.5 MHz and back, some 31,600 times a second, and every PLL on the link must follow.

- Our PCLK, counted against the card's 25 MHz oscillator, is 31.17 MHz, not 31.25: 0.26 % low, as a -0.5 % spread averages.
- The PLL's tuning word (`PLL_CAP_FT`, read over JTAG) wanders evenly over 13 steps on a live link.
- The errors go when the integral gain rises, and nothing else changes. Code errors in one run of 0.1 GB, the PLL restarted before each:

| `PHY_BISC_CP_MIN` | `PHY_PLL_CI` 1 | 2 | 3 | **4** | 6 | 8 | 12 |
|---|---|---|---|---|---|---|---|
| 4 | 5,216 | 81 | 1 | 0 | 0 | 0 | 0 |
| 6 | 168 | 10 | 5 | 0 | 0 | 0 | 0 |
| **8** (default) | 65 | 0 | 0 | **0** | 0 | 0 | 0 |
| 11 | 1 | 0 | 0 | 0 | 0 | 0 | 0 |
| 16 | 598 | 0 | 0 | 12 | 0 | 15 | 0 |

**At 4, every other setting at its default:** 10 of 10 loads without a single error, 1 GB each. Then the [34-minute run](#the-34-minute-run), all five counters at 0.

**At 1, with a workaround:** a stronger charge pump (`PHY_BISC_CP_MIN` 11) and a faster clock recovery made it better, not good. 36 of 42 loads were clean, and a run of 31 minutes had 1,025 code errors, 10 Naks, 4 Recoveries and 5 replay timeouts. The link never went down, and all 3,840,000 frames were right.

**Why CI, a classic control problem.** The SerDes PLL is all-digital: it measures the phase error, filters it, and steers its oscillator ([4.build](../../4.build/README.md)). The filter is a PI controller:

| Term | Acts on | Role |
|---|---|---|
| CP, proportional | the phase error now | quick correction of each step |
| CI, integral | the error summed over time | pulls the frequency onto the reference, and follows it when it moves |

Spread spectrum is a moving target. If the integral path is too weak, the phase error piles up until bits land wrong. The price is the usual one: a stronger integral term filters less of the reference's own jitter and, set too high, overshoots and rings. Cologne Chip's default is 3; how CI scales is not in the datasheet, so 4 is a measured value, not a computed one.

**In simulation.** `make EP=rtl IFACE=serial SSC=1 run` ([5.sim](../../5.sim/README.md#make-options)) drives both link ends from one spread clock, 5000 ppm at 31.5 kHz, with the SerDes model's PLL loop on. At CI 4 the PLL stays within 0.01 ns of REFCLK and the link runs clean. At CI 1 the model's PLL slips, yet its RX buffer may still deliver correct data. The loop's gain scale is an assumption, fitted to the board, so the simulation agrees with it but does not prove the cause.

**Still open.** The table shows that a higher CI cures the errors with the spread on. That the spread is what CI 1 cannot follow needs the other half of the test: the same two settings with the spread off ([#82](https://github.com/chili-chips/openCologne-PCIE/issues/82)).

| | `PHY_PLL_CI` 1 | `PHY_PLL_CI` 4 |
|---|---|---|
| Spread on | errors: 65 in 0.1 GB | clean: 34 minutes |
| Spread off | not run yet | not run yet |

---

All board numbers here are from 2026-12-24 to 2026-12-27, on the RTL of those days. The DMA has changed since (8 reads in flight, 4 before), so the test is to be run again on the present RTL.

--------------------
#### End of Document
