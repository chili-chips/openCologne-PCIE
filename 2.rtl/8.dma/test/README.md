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

XXSIZEXX

## Simulation
`bash sim/run-frame.sh [--seed N] [--phases N] [--nologos] [--mutant N] [--dump]` prints `TEST PASSED` or `TEST FAILED`. [`run-lint.sh`](../../../4.build/hw_build/run-lint.sh) lints it (bench phase).

| Bench | What |
|---|---|
| [`run-frame.sh`](sim/run-frame.sh) | generator and checker against the host's own model, [`dma_frame.h`](../../../6.test/1.sw/host/dma_frame.h), through DPI: random sizes, scenes, pace, demo and text; the Writer taking words in random gaps, the Reader giving them in random gaps. Every generator word as the model's; the model's checker finds each fault the generator plants; the EP checker's registers equal the model's on the same words. Each fault kind both ways. `--nologos`: without the ROM |

Mutants caught (`--mutant N`, 8 of 8): the source word's wrap off by one, the generator's sum, no seq errors, a pixel unchecked, the demo's turns, the logos' bounce, the trailer before its sums, a resync that keeps the old step.

**DMA test in the co-simulation.** With `PLUS_DMA_TEST = 1`, `make EP=rtl LITEPCIE=1 A7RC_CASE=dma-frame run` runs [`usercode/a7rc_dma_test.h`](../../../5.sim/usercode/a7rc_dma_test.h): each way clean, each fault kind each way, both at once; every word checked by `dma_frame.h`. It passes with 0 violations; at MPS 256, 165 MB/s EP → host and 187 MB/s host → EP (16 buffers of 512 bytes).

--------------------
#### End of Document
