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
| `0x00` | id | `0x46540001`; [8] logos built in |
| `0x04` | ctrl | [0] generator on, [1] checker on (0 → 1 restarts that side), [4:2] scene, [5] overlay, [10:8] pace, [15:11] demo |
| `0x08` | size | [11:0] width, a multiple of 4; [27:16] height (320 x 240) |
| `0x0C` | limit | frames to send; 0: no end |
| `0x10` | sent | frames sent |
| `0x14` | fault | [2:0] kind, [31:16] one frame in N |
| `0x18` | planted | faults planted |
| `0x20` | frames | frames checked |
| `0x24` | errs | [7:0] sync, [15:8] seq, [23:16] geom, [31:24] sum; each stops at 255 |
| `0x28` | pix | pixel words wrong |
| `0x2C`, `0x30` | first_seq, first_pos | the first bad word: its frame, its word ([31] valid) |
| `0x40`-`0x4C` | text | the overlay's characters 16-31, the host's |

[`dma_top`](../dma_top.sv) puts the generator in front of the Writer while it is on, in place of the loopback. It waits while the Writer is off, which would drop its words. The checker takes the Reader's stream while it is on. With `PLUS_DMA_TEST = 0` the logic is the same as before.

## Size

Seed 1, Yosys 0.71+220, nextpnr-himbaechel 0.11.1-144, ULX5M-M2 pins; PCLK target 31.25 MHz. The two rows with logos are from 2026-12-17, after the timing fixes; the others from before.

<table>
<tr><th><sub>Build</sub></th><th><sub><code>CPE_LT</code></sub></th><th><sub><code>CPE_FF</code></sub></th><th><sub><code>RAM_HALF</code></sub></th><th><sub>PCLK</sub></th></tr>
<tr><td><sub><code>PLUS_DMA</code></sub></td><td align="right"><sub>15,903</sub></td><td align="right"><sub>4,625</sub></td><td align="right"><sub>18</sub></td><td align="right"><sub>36.0 MHz</sub></td></tr>
<tr><td><sub>+ <code>PLUS_DMA_TEST</code>, no logos</sub></td><td align="right"><sub>+9,868</sub></td><td align="right"><sub>+2,148</sub></td><td align="right"><sub>+0</sub></td><td align="right"><sub>36.6 MHz</sub></td></tr>
<tr><td><sub>+ <code>PLUS_DMA_TEST</code> with logos (<code>DMA_TEST_LOGOS</code>)</sub></td><td align="right"><sub>+13,588</sub></td><td align="right"><sub>+2,525</sub></td><td align="right"><sub>+4</sub></td><td align="right"><sub>36.0 MHz</sub></td></tr>
<tr><td><sub>all options</sub></td><td align="right"><sub>21,023</sub></td><td align="right"><sub>5,973</sub></td><td align="right"><sub>56</sub></td><td align="right"><sub>33.3 MHz</sub></td></tr>
<tr><td><sub>all options + <code>PLUS_DMA_TEST</code> with logos</sub></td><td align="right"><sub>34,850 (85%)</sub></td><td align="right"><sub>8,498</sub></td><td align="right"><sub>60</sub></td><td align="right"><sub>33.1 MHz; seeds 2-4: 32.9-36.9</sub></td></tr>
</table>

- **Logos:** 4 `RAM_HALF` and about 3,200 `CPE_LT` (their counters and palettes, twice).
- **Two of everything:** the generator and the checker each walk the frame, so the pixel logic is there twice.
- **All options:** fits at 85% and meets 31.25 MHz with seeds 1-4. The worst paths are outside the test now: the LTSSM, `dma_table`, config space.
- **Timing fixes:** the generator's sums take each word a clock after it goes out; it decides a frame's fault a clock before the header; the overlay looks up both glyph rows, then picks one.

## Simulation
`bash sim/run-frame.sh [--seed N] [--phases N] [--nologos] [--mutant N] [--dump]` prints `TEST PASSED` or `TEST FAILED`. [`run-lint.sh`](../../../4.build/hw_build/run-lint.sh) lints it (bench phase).

| Bench | What |
|---|---|
| [`run-frame.sh`](sim/run-frame.sh) | generator and checker against the host's own model, [`dma_frame.h`](../../../6.test/1.sw/host/dma_frame.h), through DPI: random sizes, scenes, pace, demo and text; the Writer taking words in random gaps, the Reader giving them in random gaps. Every generator word as the model's; the model's checker finds each fault the generator plants; the EP checker's registers equal the model's on the same words. Each fault kind both ways. `--nologos`: without the ROM |

Mutants caught (`--mutant N`, 8 of 8): the source word's wrap off by one, the generator's sum, no seq errors, a pixel unchecked, the demo's turns, the logos' bounce, the trailer before its sums, a resync that keeps the old step.

**DMA test in the co-simulation.** With `PLUS_DMA_TEST = 1`, `make EP=rtl LITEPCIE=1 A7RC_CASE=dma-frame run` runs [`usercode/a7rc_dma_test.h`](../../../5.sim/usercode/a7rc_dma_test.h): each way clean, each fault kind each way, both at once; every word checked by `dma_frame.h`. It passes with 0 violations. Rates at MPS 256, 64 KB a run in buffers of 512 bytes, steady state only (the window and its rules: the file's header). First our core's own, with no host limit (the RC model's `max_perf`), then behind a host (`RC_HOST`, [host profiles](../../../5.sim/vip/openPCIE_BFM/3.sw/a7rc/README.md#host-profiles-the-host-behind-the-rc)), 2026-12-17:

<table>
<tr><th><sub>Host</sub></th><th><sub>Run</sub></th><th><sub>EP → host, MB/s</sub></th><th><sub>host → EP, MB/s</sub></th></tr>
<tr><td rowspan="2"><sub><b>none</b> (<code>max_perf</code>)</sub></td><td><sub>one way at a time</sub></td><td><sub><b>213</b></sub></td><td><sub><b>224</b></sub></td></tr>
<tr><td><sub>both at once</sub></td><td><sub>205</sub></td><td><sub>223</sub></td></tr>
<tr><td rowspan="2"><sub>Raspberry Pi CM5 (<code>cm5_rpi</code>)</sub></td><td><sub>one way at a time</sub></td><td><sub>213</sub></td><td><sub>178</sub></td></tr>
<tr><td><sub>both at once</sub></td><td><sub>205</sub></td><td><sub>181</sub></td></tr>
<tr><td rowspan="2"><sub>x86 desktop (<code>linux_pc</code>, estimated)</sub></td><td><sub>one way at a time</sub></td><td><sub>214</sub></td><td><sub>180</sub></td></tr>
<tr><td><sub>both at once</sub></td><td><sub>197</sub></td><td><sub>182</sub></td></tr>
<tr><td colspan="2"><sub>the line's limit, Gen1 x1</sub></td><td><sub>229: 256 of 280 bytes</sub></td><td><sub>232 with 256-byte CplDs; 190 with a host's 64-byte ones (64 of 84 bytes)</sub></td></tr>
</table>

The board, for comparison: a frame generator in front of the Writer held 181.71 MB/s EP → host on the CM5, with an older `dma_tx`; `cm5_rpi` with that `dma_tx` gives 184.6.

Both at once, each way gives up a little: the EP sends its reads and Acks on the same lane as its writes. At MPS 128, no host limit: one way at a time 190 MB/s EP → host (limit 211) and 207 host → EP; both at once 181 / 201.

--------------------
#### End of Document
