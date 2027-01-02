# Lab Test

Tests of our EndPoint on a board. Its host is either a Linux machine it plugs into (a Raspberry Pi CM5, a PC), which runs the test itself, or openPCIE's [Artix-7 Root Complex](#interoperability-with-artix7-rc), run from a PC over JTAG. The simulation counterpart is [5.sim](../5.sim/README.md).

| File | What it does |
|---|---|
| [`1.sw/host/ep-link-test.c`](1.sw/host/ep-link-test.c) | the link and data-link test below; `-b 2` runs it in BAR2, `-c` prints the EP's [link counters](#link-counters) and [AER](#aer) status |
| [`1.sw/host/test-ep-link-test.sh`](1.sw/host/test-ep-link-test.sh) | `ep-link-test` against a mock sysfs tree, no board needed: each fault (a dead EP, a retrain, an uncorrectable error, ...) must fail it |
| [`1.sw/host/dma-frame-test.c`](1.sw/host/dma-frame-test.c) | the [DMA test](#dma-test-plus_dma_test): frames both ways over LitePCIe's DMA, every pixel checked; a live picture for ffplay |
| [`2.a7rc-tests`](2.a7rc-tests/README.md) | everything with the [Artix-7 RC](#interoperability-with-artix7-rc): the interoperability test in one command, the demos in the videos below, and the build of our bitstream for them |

## Interoperability with Artix7-RC

Two open-source PCIe cores now talk to each other on a board. The Root Complex is [openPCIE](https://github.com/chili-chips/openpcie) on its Artix-7 card (A7RC); the EndPoint is ours, on Goran Mahovlic's ULX5M-M2 GateMate card. Both plug into the openPCIE backplane, and the link runs at Gen1 x1. The only closed parts are the chips' hard macros: the SerDes on both, and the Artix-7's `PCIE_2_1`. Anes built the test and ran it.

| Access | Both directions | Write, MB/s | Read, MB/s |
|---|---|---|---|
| Singular PIO, 4 bytes a TLP | ✅ | 3.84 | 0.53 |
| Burst PIO, 128 bytes a TLP | ✅ | 13.56 | 5.15 |
| DMA, 256 bytes a TLP | ✅ | **219.2** | **222.3** |

**Stress test, 34 minutes:** ✅ 355.5 GB, 4.2 million pictures: no wrong data, no link errors, no link drop.

PIO: the RC writes and reads our EP. DMA: our EP writes and reads the RC's memory, at 95 % of what the line can carry. MB/s are 10^6 bytes of data a second.

This is the Direct link, card to card.

**Setup, bitstreams, commands, and how each part works: [2.a7rc-tests](2.a7rc-tests/README.md).**

### The demo

A laptop connects only to the Artix-7 (JTAG), a PC only to the GateMate (through a Pico). The only data path between the two boards is PCIe. There is one program on each side.

https://github.com/user-attachments/assets/f797f828-c7e3-4fb3-9055-e3a540eb5fa5

<div align="center"><em>A picture sent from a laptop to a PC over PCIe, then the time the transfer took</em></div>

**A picture.** Choose one on the laptop, choose DMA, Burst PIO or Singular PIO, and press Send. The picture shows up on the PC, and the laptop shows the time the PCIe transfer took. For one photo of 82 KB that was 0.49 ms by DMA, 6.42 ms by Burst PIO, and 29.2 ms by Singular PIO ([more](2.a7rc-tests/README.md#a-picture-from-one-pc-to-another)).

https://github.com/user-attachments/assets/585f892f-5c29-4923-8574-7efc91bda52b

<div align="center"><em>Drawn on the laptop, shown on the PC as it is drawn</em></div>

**A drawing page.** The laptop sends the RC only the small pieces that the pen touched. The RC puts them together, our DMA fetches them over PCIe, and they show up on the PC, over the same background.

https://github.com/user-attachments/assets/85978007-eaf3-4217-bedc-adbfc52175f3

<div align="center"><em>A small game played on the laptop, every frame sent to the PC over PCIe</em></div>

**A game.** The laptop runs the game, and tells the RC only where the bird and the pipes are now. The RISC-V in the RC draws the whole picture from that, 640x360, and our DMA fetches it over PCIe: 41 to 50 pictures a second, about 0.02 ms each on the link ([how both work](2.a7rc-tests/README.md#a-game-and-a-drawing-page)).

### The stress test

The demo is for show. The 34-minute run is a separate test that loops by itself:

1. The RISC-V in the Artix-7 runs round after round. The GateMate generates pictures and writes them by DMA into the Artix-7's memory, then reads them back and checks them.
2. A comparator in the GateMate checks every pixel against what it should be, and counts the errors.
3. Five counters watch the link itself: code errors, Naks, Recoveries, replay timeouts and link drops.
4. At the end the Artix-7 flips one bit on purpose, and the comparator must find exactly that one. That proves the check works.

JTAG only starts the test and reads the results at the end ([command and details](2.a7rc-tests/README.md#the-34-minute-run)).

**Spread spectrum ([#82](https://github.com/chili-chips/openCologne-PCIE/issues/82)).** The backplane's REFCLK has it on, -0.5 %, within the PCIe spec. With the integral gain of our SerDes PLL (`PHY_PLL_CI`) at 1, the link had errors, which replays repaired; no data arrived wrong. At 4, the default now, 10 of 10 loads and the 34 minutes ran without one. The sweep of settings, why CI matters, and what is still to be tested with the spread off: [PHY settings](2.a7rc-tests/README.md#phy-settings).

## Test and debug features

What finds a fault, and what proves there is none. ✅ done, 🟠 partly, ⬜ planned.

**On the board**

| Feature | For | Turn it on | It proves | Status |
|---|---|---|---|---|
| [Link counters](#link-counters), [AER](#aer) | the EP's view of the link: five 16-bit counters at A0h, and its AER status at 100h | always in: Vendor-Specific Capability (`CAP_VNDR`), revision 4 (5 with error injection). `ep-link-test -c` prints both; every run reads them each second | which side fails: the host → EP signal, the EP → host signal, or our logic | ✅ |
| [Bit error rate](#bit-error-rate) | the line against the spec's 1e-12 | `ep-link-test -i 1200 -t 60` (20 min of link time) | host → EP from our counters; EP → host from the root port's errors, once error injection shows it counts them | ✅ host → EP, both cards below 1e-12, also with the Artix-7 RC; 🟠 EP → host |
| [Error injection](#error-injection) | errors on purpose, EP → host | build with `PLUS_ERR_INJ = 1` ([`top_pkg`](../2.rtl/top_pkg.sv)); run `ep-link-test -e MODE[:N]` | the root port Naks and counts each corrupted TLP, so its count can be trusted | ✅ simulated, and on a Raspberry Pi CM5 (2026-12-21) |
| [DMA test](#dma-test-plus_dma_test) | a frame generator and checker in the EP, both ways over the DMA: a picture sliding top to bottom, then left to right in negative | build with `PLUS_DMA = 1`, `PLUS_DMA_TEST = 1`; run `dma-frame-test` | the DMA path end to end, every pixel, seen on a screen | ✅ simulated, and on a Raspberry Pi CM5 (2026-12-21); built from @goran-mahovlic's seed ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)) |
| [Artix-7 RC](2.a7rc-tests/README.md#interoperability-test) | our EP against an open Root Complex: PIO, bursts, DMA, the link counters | run `rc-interop.py`, on two boards in the openPCIE backplane | that both ends work together | ✅ Direct (2026-12-24) |
| [Eye scan](#eye-scan-jitter-and-protocol-analysis) | the eye at the SerDes receiver, and the jitter behind it | JTAG only, any build: SerDes register file, instructions `0x25`/`0x26` | why a setting gives clean loads, not only that it does | ⬜ planned, with Goran Mahovlic and Cologne Chip ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)) |

**In simulation**

| Feature | For | Turn it on | It proves | Status |
|---|---|---|---|---|
| Error injection runs | the EP's injection, end to end | `bash top-copy.sh errinj PLUS_ERR_INJ=1`, in it `make EP=rtl A7RC_CASE=err-inj run` (an LCRC bit), with `IFACE=serial` (also an invalid code); `tb_dll_phy` step 11 ([4.dll](../2.rtl/4.dll/sim/README.md)) | each corrupted TLP Naked once, replayed good, counted alike by the EP and the RC | ✅ |
| Silent-endpoint trigger | the reads that silenced another EP (pci_eerie) on a board: BAR reads of 1-16 DW, all 32 tags busy, config reads among them | `make EP=rtl A7RC_CASE=cfg-race CFG_RACE=N run` | our EP answers every read and stays alive | ✅ PIPE and serial |
| Planted race | pci_eerie's TX arbiter race, in our `tlp_tx` | `TX_RACE=1` (simulation only) | the trigger catches the bug it was made for | ✅ caught: silent after 346 reads |
| Host faults, noise, PERST# | the host corrupts, drops and delays packets; line noise; a Fundamental Reset | the tester's default run; `NOISE=20`, `PERST=1` | Naks, replays, Recovery; the link counters match the faults | ✅ |
| Checker mutants | broken EP models | `make mutants` | the host's spec checker catches each broken rule | ✅ 56 of 56 ([5.sim](../5.sim/README.md#make-options)) |
| Known failures | runs that must fail: `rtl-txrace-bug` (the planted race), `fault-nocpl` (an EP model that never completes) | `run-regression.sh` (`KNOWN`) | each fails as expected, with its own message | ✅ |

`run-regression.sh` runs the whole simulation table ([5.sim](../5.sim/README.md#sanity-and-regression)).

## ep-link-test

A long run in two phases against the EP's BAR0, its 4 KB PIO memory, or with `-b 2` against BAR2 ([Burst PIO](#burst-pio-bar2)). Who answers BAR0 depends on the build. By default (`PLUS_EDUBOS5 = 0` in [`top_pkg`](../2.rtl/top_pkg.sv)) it is a `hw_pio`, block RAM in hardware, like BAR2. With `PLUS_EDUBOS5 = 1` it is the firmware on the CPU ([3.sw](../3.sw/README.md)).

| Phase | Default | What it does |
|---|---|---|
| Idle | 600 s | a known value written once, then one 1-DW read of it a second, checked: the link stays up with no traffic |
| Inject (`-e` only) | as traffic | the EP corrupts one TLP in N it sends, while the host reads 1,000 times a second ([error injection](#error-injection)) |
| Traffic | 600 s | every 5 s: a burst of 20,000 posted 1-DW writes to BAR0, timed (MB/s) and read back; then a write of a known value and 500 single reads of it, 20 µs apart, each timed (latency) and checked |

Every second it reads the root port's AER (receiver error, bad TLP, bad DLLP, replay rollover, replay timeout, uncorrectable) and its Link Status (a retrain or a link drop). It reads [our EP's AER](#aer) too, and [the link counters](#link-counters).

When Linux's AER driver owns a device (it has `aer_dev_*` files in sysfs), the tool reads that driver's counters and writes nothing. The driver clears the status registers itself, and a second reader clearing them would hide errors from it. Without the driver, the tool reads the status registers and clears them (RW1C; the EP's only when a bit is set).

Each phase ends with one report line: the root port's AER (the driver's event counts, or the seconds with each flag set), retrains and link-down seconds, reads checked and mismatches (an all-ones read, no answer, counts as one). Traffic adds the burst rate and the read latency (min / mean / max). The EP's AER adds its counts; the link counters add what they grew by, and the EP receiver's bits and [BER bound](#bit-error-rate).

**PASS** (exit 0) needs all of these: the link held (no drop, no retrain), the root port saw no uncorrectable error, the EP's AER no error, none of its five link counters grew, and every read checked came back right (at least one). Otherwise it exits 1, with the reasons.

No board at hand? `bash 1.sw/host/test-ep-link-test.sh` runs the tool against a mock sysfs tree, one fault at a time.

### Build and run

On the host, as root:

```sh
gcc -O2 -o ep-link-test 1.sw/host/ep-link-test.c -lm
echo 1 > /sys/bus/pci/rescan            # if the EP is not on the bus yet
sudo ./ep-link-test                     # the first device 1397:CC00, 10 + 10 min
sudo ./ep-link-test -d 0001:01:00.0 -i 60 -t 60
```

| Option | Default | Meaning |
|---|---|---|
| `-d BDF` | the first `1397:CC00` | the EP; another ID needs it |
| `-b BAR` | 0 | 0: BAR0's PIO (hardware, or the firmware with `PLUS_EDUBOS5 = 1`); 2: Burst PIO in hardware (BAR2, its first 4 KB) |
| `-i S`, `-t S` | 600, 600 | idle and traffic phase, seconds |
| `-n N` | 20000 | posted writes in a burst |
| `-m N`, `-g US` | 500, 20 | reads after a burst, and the gap between them |
| `-c` | | print the EP's [link counters](#link-counters) and [AER](#aer) status, and end |
| `-e MODE[:N]` | N = 100 | [error injection](#error-injection): an inject phase between idle and traffic |

### What to compare with

- **Write rate:** 1-DW writes at Gen1 x1 carry 4 bytes in 24 symbols, so the line limit is 41.7 MB/s. The RC model's tester measures the same in simulation (`5.sim`, `make BURST=2400`; the `===> Probe: posted burst` line). A rate far below the limit points at the EP's credits or its receive buffer ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)).
- **Read latency:** the host's view, from the MRd to the CplD; the RC model prints its own (`===> Probe: read`).
- **AER:** a replay timeout or rollover means the EP's TLPs needed a replay. A bad TLP or DLLP means the line or our framing (the EP's side: [its link counters](#link-counters)).
- **A board, for reference** (Raspberry Pi CM5): the root port's AER stays clear ([Board campaign](#board-campaign-2026-12-10)); DMA at MPS 256, 219.1 MB/s EP → host and 224.3 host → EP ([the DMA test](#dma-test-plus_dma_test), [Rates](../README.md#rates)); 64-byte write-combined writes to BAR2 182 MB/s.

## Link counters

**When the link misbehaves, ask the EP first:**

```sh
sudo ./ep-link-test -c
```

It prints five counters that our EP keeps in hardware ([`link_counters`](../2.rtl/link_counters.sv), [#27](https://github.com/chili-chips/openCologne-PCIE/issues/27)), then the EP's [AER](#aer) status. The counters tell how often; AER tells which errors happened. They survive a link drop, so after one, bring the link back (`echo 1 > /sys/bus/pci/rescan`) and read what led to it. A normal run reads them every second and reports what they grew by. It never clears them: a clear would lose the events between the read and the write.

```
code errors                 0
Naks received               0
Recoveries                  2
replay timeouts             0
link downs                  0
AER uncorrectable  0x00000000
AER correctable    0x00000000
```

**On a healthy link all five stay 0 after boot.** The host may retrain a few times at boot, for its settings.

#### The A0h register block

A stable layout: the host tool may rely on it across builds. The Vendor-Specific Capability is at `A0h` (`CAP_VNDR`), the last one on the list.

<table>
<tr><th><sub>Offset</sub></th><th><sub>Bits</sub></th><th><sub>Counter</sub></th><th><sub>What it counts</sub></th><th><sub>Look at</sub></th></tr>
<tr><td><sub><code>A0h</code></sub></td><td><sub>[31:0]</sub></td><td><sub>header</sub></td><td><sub><code>04100009</code>: ID 09h, Next 00h, 16 bytes, revision 4. With <a href="#error-injection">error injection</a>: <code>05180009</code>, 24 bytes, revision 5</sub></td><td></td></tr>
<tr><td><sub><code>A4h</code></sub></td><td><sub>[15:0]</sub></td><td><sub>Code</sub></td><td><sub>a word with an 8b/10b code or disparity error, in L0</sub></td><td><sub><b>the host → EP signal</b>: eye, REFCLK, our receiver's settings</sub></td></tr>
<tr><td><sub><code>A4h</code></sub></td><td><sub>[31:16]</sub></td><td><sub>Nak RX</sub></td><td><sub>a Nak received: the host got a bad TLP from us</sub></td><td><sub><b>the EP → host signal</b>: TX settings, or our transmit logic</sub></td></tr>
<tr><td><sub><code>A8h</code></sub></td><td><sub>[15:0]</sub></td><td><sub>Recovery</sub></td><td><sub>L0 left for Recovery: the link retrained</sub></td><td><sub>either signal; a few at boot are normal</sub></td></tr>
<tr><td><sub><code>A8h</code></sub></td><td><sub>[31:16]</sub></td><td><sub>Replay timeout</sub></td><td><sub>our Replay Timer expired: no Ack in time</sub></td><td><sub>the EP → host signal, or a host with slow Acks</sub></td></tr>
<tr><td><sub><code>ACh</code></sub></td><td><sub>[15:0]</sub></td><td><sub>Link down</sub></td><td><sub>the link was lost, and trained anew from Detect</sub></td><td><sub>power, PERST#, the signal</sub></td></tr>
<tr><td><sub><code>ACh</code></sub></td><td><sub>[31:16]</sub></td><td><sub>reserved</sub></td><td><sub>reads 0</sub></td><td></td></tr>
<tr><td><sub><code>B0h</code>, <code>B4h</code></sub></td><td><sub>[31:0]</sub></td><td><sub>error injection</sub></td><td><sub>revision 5 only: <a href="#error-injection">control and count</a></sub></td><td></td></tr>
</table>

- **Width, wrap:** 16 bits each. They wrap, never saturate: the host takes differences mod 2^16.
- **Since when:** totals since the counters' reset, PERST# (and power-up, a new bitstream). A link down or a hot reset does not clear them.
- **Clear:** optional. A config write clears the counter under its byte enables: `setpci -s <BDF> CAP_VNDR+4.W=0` clears Code.
- **Read order:** any. Each 32-bit read is one snapshot of two counters; the three words are read one after another, so an event may land between them.
- **Rates:** the hardware keeps no window. A host tool reads every 60 s and subtracts: the 60 s figure is that difference. A counter must not grow by 65,536 between two reads, so above about 1,000 events a second, read more often.

A word holds 8 symbols, so several errors in one count once. Errors while the link trains are normal and not counted. When the host drops the link by itself, the last symbols may be damaged, so a few code errors next to a link down are no sign of a bad signal. An older bitstream (revisions 1 to 3, twelve counters) has another layout: the tool says so and does not read them.

**On a board** ([Board campaign](#board-campaign-2026-12-10)), read every 0.2 s, the error counters stayed at 0 on 18 of 20 loads of five bitstreams (the other 2: 1 and 2 errors). Another bitstream gave code errors on 7 of 8 loads while `dma_test` saw none. So judge a bitstream by its counters over several loads ([how the lab qualifies one](#how-the-lab-loads-and-qualifies-a-bitstream)), not by its data alone.

### Bit error rate

`ep-link-test` prints it for each phase:

```
         EP RX: 1.5e+12 bits in 600 s (2.5 GT/s x1, 10 bits a symbol), 0 code + disparity errors: BER < 2e-12 (95 %; a word counts once)
```

The bits are those on the line: the seconds the counters cover, times the link's rate and lanes from the root port's Link Status. The errors are the code and disparity errors. The bound is the Poisson upper bound at 95 % confidence: 3.0 over the bits with no error, 4.7 with one, 6.3 with two (chi-square, `chi2(0.95, 2k + 2) / 2`). A word with several bad symbols counts once, so the errors are a lower bound on the bit errors, and the BER bound holds for single-bit errors.

The spec asks for 1e-12 (Base 4.3). That takes 3e12 bits with no error, about **20 minutes** of link time; a 10-minute phase shows only 2e-12. Every symbol counts, SKP and idle too, so the line need not carry traffic all along: `ep-link-test -i 1200 -t 60`.

On the board so far, by Goran Mahovlic. He divides 3.69 by the bits: the upper limit of a two-sided 95 % interval, about 23 % more cautious than `ep-link-test`'s 3.0. Each load under DMA counts on its own; loads are not pooled, as the error rate changes from load to load.

| Card | Run | BER |
|---|---|---|
| ULX5-PCIe-1x in a CM5 | [Board campaign](#board-campaign-2026-12-10), a clean load | < 1.5e-11 (about 2.46e11 bits) |
| | the same, the loads with errors | 1e-10 to 3.6e-9 |
| | PLL calibration floor at 8 ([1.phy](../2.rtl/1.phy/README.md)) | < 9.8e-13 on each of 3 loads of 1501 s; < 9.8e-14 on one load of 4.2 h |
| ULX5M-M2 on the v005 GS board | not yet in a CM5 with the latest build | < 1e-12 |
| ULX5M-M2 with [openPCIE's Artix-7 RC](2.a7rc-tests/README.md#the-34-minute-run), REFCLK with -0.5 % spread | one load of 34 minutes, 4.2e12 bits under DMA, by Anes, 2026-12-25 | < 7.2e-13 (3.0 over the bits) |

Both cards meet the spec, both with VDD_CORE at 1.1 V ([4.build](../4.build/README.md#core-voltage)). A bound from clean loads falls with the bits counted, so the two bounds rank the link time, not the cards ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

Without the tool, as root: `setpci -s <BDF> CAP_VNDR+4.L CAP_VNDR+8.L CAP_VNDR+C.L` reads the three words ([the layout](#the-a0h-register-block)).

**If the link never comes up,** the host cannot read them: that takes a logic analyzer ([#31](https://github.com/chili-chips/openCologne-PCIE/issues/31)).

### AER

Our EP has Advanced Error Reporting at `100h` (PCIe 2.1, 7.10; [5.tlp](../2.rtl/5.tlp/README.md#error-handling)). It sets a status bit for each error it detects, and sends the error Message the host enables.

| Register | Bits we set |
|---|---|
| Uncorrectable Status (`104h`) | Data Link Protocol 4, Poisoned TLP 12, Completion Timeout 14, Receiver Overflow 17, Malformed TLP 18, Unsupported Request 20 |
| Correctable Status (`110h`) | Receiver Error 0, Bad TLP 6, Bad DLLP 7, REPLAY_NUM Rollover 8, Replay Timer Timeout 12, Advisory Non-Fatal 13 |

The bits are sticky: only PERST# clears them, or a write of 1. Masks and severities are fixed at the spec's defaults; Advisory Non-Fatal (a non-posted UR, an Unexpected Completion) is masked, so it sends no Message.

How Linux shows it:
- `lspci -vvv -s <BDF>`: the `Capabilities: [100 v1] Advanced Error Reporting` block, `UESta:` and `CESta:` with a `+` on each bit set.
- The AER driver, when the root port has it: it reads and clears the bits on each Message, counts them in `/sys/bus/pci/devices/<BDF>/aer_dev_correctable`, `aer_dev_nonfatal` and `aer_dev_fatal`, and logs `AER: ... error received` with the bit names in `dmesg`.
- Without the driver: `setpci -s <BDF> ECAP_AER+4.L ECAP_AER+10.L` reads the two status words; writing them back clears them.

`ep-link-test` reads the EP's AER every second beside the root port's (the driver's counters if it has them, else the status words, cleared). Any EP AER error fails the run. `-c` prints both words.

### On the board

Which build: any; with error injection for step 3.

1. `sudo ./ep-link-test -c`: after boot, all five counters 0 (a few Recoveries are fine) and both AER words 0.
2. `sudo ./ep-link-test -i 1200 -t 60`: the counters and the EP's AER must not grow, and gives the [BER bound](#bit-error-rate).
3. `sudo ./ep-link-test -e 1:100 -i 60 -t 600`: each TLP the EP corrupts must grow its Nak RX by one and the root port's Bad TLP count by one ([error injection](#error-injection)); Replay timeout stays.
4. For a 60 s rate, read `-c` (or the three words) every 60 s and subtract, mod 2^16.

### Error injection

A root port that counts no error proves little: it may not count them at all ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)). So a bitstream built with `PLUS_ERR_INJ = 1` ([`top_pkg`](../2.rtl/top_pkg.sv)) can corrupt one TLP in N that the EP sends, on command. Only the first transmission is corrupted; the replay is good, so no data is lost. Each one must come back as a Nak, and the root port must count it. Then, with injection off, the root port's count is the line's: an EP → host error bound.

| Word | Bits | Meaning |
|---|---|---|
| `B0h` (`+10`) control | `[31:16]` N, `[1:0]` mode | one TLP in N (1 to 65535); mode 0 off, 1 an LCRC bit flipped, 2 an LCRC symbol sent as an invalid 8b/10b code |
| `B4h` (`+14`) count | `[31:0]` | the TLPs corrupted, read-only; it wraps |

Both clear when the link goes down. One corruption at a time: the next waits until the host has Acked the last, so Nak RX (`A4h [31:16]`) grows by exactly the count, mod 2^16. The root port counts mode 1 as a bad TLP, mode 2 as a receiver error.

On the board, one bitstream:

```sh
sudo ./ep-link-test -e 1:100 -i 60 -t 1200   # mode 1, then 20 min clean
sudo ./ep-link-test -e 2:100 -i 60 -t 60
```

The inject phase reads the PIO 1,000 times a second for `-t` seconds. To pass, the count must equal the EP's Naks received and the root port's bad TLPs (mode 1) or receiver errors (mode 2), and not be 0. The clean phase after it prints `host RX (EP -> root port, injection off): ... BER < ...`, a bound over the root port's receiver errors, bad TLPs and bad DLLPs. It is called a bound only when the inject phase passed. Without the tool: `setpci -s <BDF> CAP_VNDR+10.L=00640001` (N 100, mode 1), `CAP_VNDR+14.L` to read the count, `CAP_VNDR+10.L=0` to stop.

In simulation: `tb_dll_phy` step 11 ([4.dll](../2.rtl/4.dll/README.md)), and the RC model's testcase `err-inj` ([5.sim](../5.sim/README.md)), on PIPE (mode 1) and the serial line (both modes).

## Burst PIO (BAR2)

BAR2 is 4 KB of block RAM, aliased over its 64 KB, that the EP answers in hardware, with no CPU in the path ([how it works](../2.rtl/README.md#burst-pio-bar2-in-hardware)). The point is TLP size: one MemWr or MemRd moves up to 256 bytes (Max_Payload_Size), not 4. What the host can send decides the test.

| Host | What its CPU sends to BAR2 | What the test shows |
|---|---|---|
| openPCIE's Artix-7 RC | 32-DW MemWr and MemRd, built by its firmware | the bursts themselves, both ways, against BAR0 |
| Linux (Raspberry Pi CM5, PC) | 1-DW loads and stores (2-DW for a 64-bit one) through `resource2`, uncached; BAR2 is prefetchable when it is only RAM (`BAR2_PF`), so `resource2_wc` also gives write-combined stores, 64 B a MemWr | the hardware path: correct data; with `PLUS_EDUBOS5 = 1`, how much faster a read comes back than from the firmware |

### With openPCIE's RC

openPCIE's RC firmware already sends bursts. `pcie_burst_test()` writes 32 DW in one MemWr and reads them back in one MemRd; `pcie_perf_test()` times 1-DW requests against one burst. With `PIO_BURST=1`, `RC-direct` runs both in BAR0, then again in BAR2 ([openPCIE 3.sw](https://github.com/chili-chips/openPCIE/blob/main/3.sw/README.md#3-self-test--debug-codes)).

✅ On the board (2026-12-24): bursts write 13.56 MB/s and read 5.15, in BAR0 and in BAR2 alike. Both boards' builds, the run and the result are one test with the DMA's: [2.a7rc-tests](2.a7rc-tests/README.md#interoperability-test).

BAR0 lands at `0x8000_0000`. BAR2 is 64-bit and prefetchable when it is only RAM (`BAR2_PF` in [`top_pkg`](../2.rtl/top_pkg.sv)), and the RC's enumeration decides where it lands; with `BAR2_PREFETCH = 0` it is a 32-bit BAR at `0x8001_0000`. The RC's PASS (`0x0000_FACE`) means every burst came back as written, in both BARs; `0xBAD0_0004` means a burst, or the throughput test, did not.

### With a Linux host

```sh
sudo ./ep-link-test -b 0 -i 60 -t 60    # BAR0's PIO
sudo ./ep-link-test -b 2 -i 60 -t 60    # Burst PIO in hardware: same test
```

Compare the two report lines. The write rate stays near the 1-DW line limit (41.7 MB/s) in both, as the host sends 1-DW writes either way. The read latency differs only in a build with the CPU (`PLUS_EDUBOS5 = 1`), where the firmware answers a BAR0 read in software and BAR2 answers in a few clocks. In the default build both BARs are a `hw_pio`, so their latencies should match. For burst writes from Linux, map `resource2_wc` (64-byte write-combined MemWr; 182 MB/s on a Raspberry Pi CM5). Burst reads need the DMA.

### In simulation

- **Block bench:** [`2.rtl/5.tlp/sim/run-pio.sh`](../2.rtl/5.tlp/sim/run-pio.sh), random BAR2 MemWr and MemRd (3-DW and 4-DW headers, Byte Enables, up to 128 DW) against a reference memory.
- **Co-simulation:** the RC model's random mix writes and reads every BAR it finds, BAR2 too, across their first 4 KB ([5.sim](../5.sim/README.md)).

## DMA (LitePCIe)

**It runs on a board:** a Raspberry Pi CM5 host, 0 errors at MPS 256 ([Board campaign](#board-campaign-2026-12-10); rates: [README](../README.md#rates)). That holds with 32-bit DMA addresses and a 32-bit DMA window (`dtoverlay=pcie-32bit-dma-pi5`), and with `PLUS_DMA_ADDR64` without that overlay (4 of 4 loads), once the driver has the fix in step 2.

Our DMA ([8.dma](../2.rtl/8.dma/README.md)) keeps LitePCIe's register map, so the test is LitePCIe's own: its Linux driver and `litepcie_util dma_test`, unchanged. The data goes host TX buffers → MemRd → our Reader → loopback → our Writer → MemWr → host RX buffers, and `dma_test` checks it.

1. Build our bitstream with `PLUS_DMA = 1` in [`top_pkg`](../2.rtl/top_pkg.sv). On a host with RAM above 4 GB (e.g. a Raspberry Pi CM5), also set `PLUS_DMA_ADDR64 = 1` for 64-bit DMA addresses ([8.dma](../2.rtl/8.dma/README.md#64-bit-addresses)).
2. Build LitePCIe's `software/kernel` and `software/user` with our [`csr.h`](1.sw/litepcie/csr.h) and [`soc.h`](1.sw/litepcie/soc.h) copied in. With `PLUS_DMA_ADDR64 = 1`, set `DMA_ADDR_WIDTH` to 64 in `soc.h`. With 32, the driver asks Linux for buffers below 4 GB; on such a host it fails with "Failed to allocate dma buffers" unless an overlay gives it 32-bit DMA memory. With 64 it fails the same way until `software/kernel/main.c` calls `dma_set_mask_and_coherent()` instead of `dma_set_mask()`. That one-line fix is offered to LitePCIe as [litepcie#273](https://github.com/enjoy-digital/litepcie/pull/273) ([why](../2.rtl/8.dma/README.md#64-bit-addresses)).
3. Load the driver and bind it to our IDs: `insmod litepcie.ko`, then `echo 1397 cc00 > /sys/bus/pci/drivers/litepcie/new_id`.
4. Run `litepcie_util dma_test -t 10`; it passes when `ERRORS` stays 0. Then run `litepcie_util dma_rate`.
5. Read [the link counters](#link-counters) before and after. They show the line errors that the DLL's replays hid from `dma_test`.

In simulation, the same steps run in the co-simulation's LitePCIe stage ([8.dma, Simulation](../2.rtl/8.dma/README.md#simulation)).

### DMA test (`PLUS_DMA_TEST`)

✅ Simulated, and run on a Raspberry Pi CM5 (2026-12-21): 219.1 MB/s EP → host, 224.3 host → EP, 0 errors; the checker caught 14 of 14 planted errors ([Rates](../README.md#rates)). `dma_test` checks a loop. This checks each direction alone or both at once, at full rate, every pixel, with pictures worth showing.

**Credit.** The idea and the first seed are Goran Mahovlic's (Intergalaktik): `PLUS_DMA_FRAMESRC`, a frame source in front of the DMA Writer, and his host checker. On a Raspberry Pi CM5, EP → host, it ran 30 minutes: 327 GB, 0 bad frames, for +1,621 CPE. We built ours from that seed. The scenes come from eduBOS5's HDMI labs ([02.HDMI123](https://github.com/chili-chips/eduBOS5), BSD-3, same owner).

<table>
<tr><th><sub>Direction</sub></th><th><sub>Source</sub></th><th><sub>Checker</sub></th><th><sub>Result</sub></th></tr>
<tr><td><sub>EP → host</sub></td><td><sub>the generator, in front of the DMA Writer</sub></td><td><sub><code>dma-frame-test</code>, every word</sub></td><td><sub>errors by kind, MB/s, a live picture</sub></td></tr>
<tr><td><sub>host → EP</sub></td><td><sub><code>dma-frame-test</code>, the same frames</sub></td><td><sub>in the EP, behind the DMA Reader</sub></td><td><sub>errors by kind in registers</sub></td></tr>
</table>

**The frame.** A header (magic, sequence number, size and settings), 32 characters of text, the pixels in RGB565, and a trailer of two Fletcher sums. No CRC-32: each pixel is checked against its formula, so the sums only need to catch lost, doubled or swapped words and bad text. They take 64 flip-flops; a CRC-32 over 64 bits a clock takes a large XOR network.

**The picture.** Every pixel is a formula of the scene, the frame number and x, y, so nothing is stored but the logos.

<table>
<tr><th><sub>Layer</sub></th><th><sub>What</sub></th></tr>
<tr><td><sub>overlay</sub></td><td><sub>the top 10 rows: scene, frame number, then the host's 16 characters (MB/s, errors), written into the EP each second</sub></td></tr>
<tr><td><sub>logos</sub></td><td><sub>scene LOGOS: openCologne-PCIE, Chili.CHIPS, NLnet, Intergalaktik, Cologne Chip, bouncing (<code>DMA_TEST_LOGOS</code>)</sub></td></tr>
<tr><td><sub>scene</sub></td><td><sub>colour bars, a focus chart, a bouncing ball, a bird in flight; the low colour bits from x XOR y</sub></td></tr>
</table>

The scene slides top to bottom, then left to right a word (4 pixels) a step with every bit inverted. So rows cross the DMA buffers at every offset, and every bit is seen as 0 and 1. Demo mode shows the scenes in turn, the logos every other turn. Both checkers take the overlay's text as received (the trailer guards it) and draw its pixels exactly; no region is masked.

**Faults.** `-f KIND[:N]` has the EP plant one fault in one frame in N; `-F` has the host plant it in what it sends. Each must show in its checker.

<table>
<tr><th><sub>Kind</sub></th><th><sub>Planted</sub></th><th><sub>Counted as</sub></th></tr>
<tr><td><sub><code>pix</code></sub></td><td><sub>one bit of the first pixel word</sub></td><td><sub>pixel words</sub></td></tr>
<tr><td><sub><code>magic</code></sub></td><td><sub>a header without its magic</sub></td><td><sub>sync</sub></td></tr>
<tr><td><sub><code>seq</code></sub></td><td><sub>a frame number skipped</sub></td><td><sub>seq</sub></td></tr>
<tr><td><sub><code>geom</code></sub></td><td><sub>a wrong slide step in the header</sub></td><td><sub>geom</sub></td></tr>
<tr><td><sub><code>sum</code></sub></td><td><sub>a wrong trailer</sub></td><td><sub>sum</sub></td></tr>
<tr><td><sub><code>drop</code></sub></td><td><sub>the last pixel word lost</sub></td><td><sub>sync, sum</sub></td></tr>
<tr><td><sub><code>dup</code></sub></td><td><sub>the first pixel word sent twice</sub></td><td><sub>sum, pixel words</sub></td></tr>
<tr><td><sub>stale buffer (<code>-S</code> and benches only)</sub></td><td><sub>a DMA buffer that repeats the one before</sub></td><td><sub>bseq (and sync, sum)</sub></td></tr>
</table>

**Which side?** Word 0 of every DMA buffer carries its number (frame format v2). A wrong number (bseq) is the host's side: a stale, skipped or repeated buffer. Frame errors with bseq 0: the data changed in the card or on the link. Each checker keeps its first error: kind, the word expected and received, the buffer and the word in it, the time and the link counters. `-x` stops there: the EP halts its DMA, and the tool dumps the bad buffer from host memory ([record](../2.rtl/8.dma/test/README.md#registers)).

**Run it.** Build with `PLUS_DMA = 1` and `PLUS_DMA_TEST = 1` in [`top_pkg`](../2.rtl/top_pkg.sv), and set up the driver as for [`dma_test`](#dma-litepcie). Build the tool in LitePCIe's `software/user`, with [`dma-frame-test.c`](1.sw/host/dma-frame-test.c), [`dma_frame.h`](1.sw/host/dma_frame.h) and [`dma_frame_logos.h`](1.sw/host/dma_frame_logos.h) copied in:

```sh
gcc -O2 -I../kernel -Iliblitepcie -o dma-frame-test dma-frame-test.c liblitepcie/liblitepcie.a
sudo ./dma-frame-test -d both -t 60          # both ways; PASS: 0 errors, frames > 0
sudo ./dma-frame-test -f drop:16 -F pix:16   # planted faults: each must be caught
sudo ./dma-frame-test -d h2c -x -t 3600      # stop at the first error, dump its buffer
./dma-frame-test -S                          # no board: the checker against the generator
```

**Demo,** on the Pi, one line:

```sh
sudo ./dma-frame-test -D 12 -p 4 -t 3600 -o - | ffplay -f rawvideo -pixel_format rgb565le -video_size 320x240 -framerate 30 -
```

At 180 MB/s the EP sends some 1,100 frames of 320 x 240 a second; the tool shows 30 of them. `-D 12` keeps each scene for 4,096 frames (about 4 s), `-p 4` steps the motion every 16 frames.

It prints MPS, MRRS, MB/s and the counts; it exits 0 only with 0 errors and frames in each direction run. Registers and sizes: [8.dma/test](../2.rtl/8.dma/test/README.md).

**In simulation.** One model, [`dma_frame.h`](1.sw/host/dma_frame.h), serves the tool, the block bench and the co-simulation, so the EP matches the host bit for bit.

<table>
<tr><th><sub>Run</sub></th><th><sub>What</sub></th><th><sub>Result</sub></th></tr>
<tr><td><sub><code>dma-frame-test -S</code></sub></td><td><sub>the host's checker against its generator, in buffers: 5 scenes, clean, each fault kind, stale buffers</sub></td><td><sub>✅ 45 of 45</sub></td></tr>
<tr><td><sub><a href="../2.rtl/8.dma/test/sim/run-frame.sh"><code>run-frame.sh</code></a></sub></td><td><sub>generator and checker RTL against the model: random sizes, scenes, pace, demo, gaps; each fault kind both ways; stale buffers, the record, stop</sub></td><td><sub>✅; 16 of 16 mutants caught</sub></td></tr>
<tr><td><sub>co-simulation, case <code>dma-frame</code></sub></td><td><sub>through the whole stack, the RC model as host: each way clean, each fault kind each way, both at once</sub></td><td><sub>✅ 0 violations; MPS 256, no host limit (<code>max_perf</code>): 215 MB/s EP → host, 224 host → EP; behind the CM5 model (<code>cm5_rpi</code>): 215 and 228 (<a href="../2.rtl/8.dma/test/README.md#simulation">all hosts</a>)</sub></td></tr>
</table>

## Performance

What each way in moves, in co-simulation and on the board: the core with no host limit, behind models of real hosts, and the CM5 board ([DMA test](#dma-test-plus_dma_test), [Rates](../README.md#rates)).

<div align="center"><img alt="Throughput in MB/s, host to EP and EP to host. Linux CPU: Firmware PIO 0.49 and 0.25 with 4 bytes, 0.66 and 0.47 with 8; Burst PIO 41 and 3.2 with 4, 62 and 5.8 with 8, 178 and 31 with 64. Embedded eduBOS5: PIO 3.8 and 0.8 with 4 bytes, 13.5 and 6.1 with 128. Hardware bursts of 128 bytes: 205 and 182; of 256 bytes: 220 and 197. DMA with 128 bytes: 185 and 185; with 256 bytes: 206 and 206; no host limit" src="../0.doc/2.rtl/dma-throughput.svg" width="85%"></div>

- **On Linux, DMA beats 8-byte PIO more than 3 times toward the EP, and 35 times toward the host.** And the CPU is free.
- **With full packets back to back, Burst PIO and DMA are in the same class.** Both are hardware on the same link.
- **DMA is for long transfers.** For a packet or less, use PIO ([below](#one-packet-or-many-when-dma-pays-off)).
- **256-byte packets need the host to agree** (Max_Payload_Size; [how to check](../2.rtl/8.dma/README.md#max_payload_size-128-or-256-bytes)).

### Speed of our Access Methods

Expressed in user-visible MByte/s of data. Each way in/out keeps its speed within 1.5%, regardless of other build options.

<table>
<tr><th rowspan="2">Way in</th><th rowspan="2">Build option</th><th rowspan="2">Direction</th><th colspan="3">A Linux CPU's access</th><th colspan="2">Full packets</th></tr>
<tr><th>4 B</th><th>8 B</th><th>64 B</th><th>128 B</th><th>256 B</th></tr>
<tr><td rowspan="2">⚡ <b>BAR0 in hardware</b><br><sub>or BAR2, Burst PIO</sub></td><td rowspan="2"><b>default</b><br><sub><code>PLUS_BAR2_BURSTPIO</code></sub></td><td>host → EP</td><td align="right">40.6</td><td align="right">62</td><td align="right">178</td><td align="right"><b>205</b></td><td align="right"><b>220</b></td></tr>
<tr><td>EP → host</td><td align="right">3.2</td><td align="right">5.8</td><td align="right">31</td><td align="right"><b>182</b></td><td align="right"><b>197</b></td></tr>
<tr><td rowspan="2">🧠 <b>BAR0, eduBOS5 firmware</b></td><td rowspan="2"><code>PLUS_EDUBOS5</code></td><td>host → EP</td><td align="right">0.49</td><td align="right">0.66</td><td align="right">2.9</td><td align="center">–</td><td align="center">–</td></tr>
<tr><td>EP → host</td><td align="right">0.25</td><td align="right">0.47</td><td align="right">2.8</td><td align="right">5.6</td><td align="right">5.6</td></tr>
<tr><td rowspan="2">🚚 <b>DMA</b></td><td rowspan="2"><code>PLUS_DMA</code></td><td>host → EP</td><td colspan="3" rowspan="2" align="center"><sub>a DMA moves full packets only</sub></td><td align="right">185</td><td align="right">206</td></tr>
<tr><td>EP → host</td><td align="right">185</td><td align="right">206</td></tr>
</table>

- **4, 8 and 64 B:** one load or store of a Linux CPU (64 is write-combined: on BAR2 from user space, on BAR0 with a kernel driver). **128 and 256 B:** full packets, from host hardware (bursts) or the DMA.
- **– :** no such access. The firmware answers bursts only for reads: about 90 µs for a 512-byte read.
- **Small differences:** without the CPU, BAR2 writes 4 B at 41.3. `PLUS_DMA_ADDR64` costs the DMA loop 1.9 % at 256 B and 3.7 % at 128: its headers are longer ([64-bit addresses](../2.rtl/8.dma/README.md#64-bit-addresses)).
- **eduBOS5 as the *host*** (openPCIE's Root Complex), writing / reading: 3.84 / 0.53 MB/s with 4 bytes, 13.56 / 5.15 with 128, [on the board](2.a7rc-tests/README.md#run-it). The charts have openPCIE's simulation: 3.8 / 0.8 and 13.5 / 6.1.

Measured 2026-12-18 in co-simulation, our RTL against openPCIE_BFM's Root Complex with no host limit (`max_perf`: no read latency, MPS-sized Completions, infinite credits), Gen1 x1 ([`5.sim/run-perf.sh`](../5.sim/run-perf.sh)), Linux CPU at Max_Payload_Size 256, DMA with an MSI every 64 buffers (`MSI_EVERY`). These are our core's own rates; a real host takes some away ([below](#with-a-real-host)). Size per build: [Build options](../README.md#build-options-size-and-utilization).

### With a real host

The same RTL behind a model of a host ([host profiles](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#host-profiles-the-host-behind-the-rc)), MPS 256, MB/s. `cm5_rpi` answers our reads in MPS-sized Completions, fitted to the board, so host to EP runs as fast as with no host. `linux_pc` assumes 64-byte ones (its RCB), so host to EP stops near 178 there. Their memory latency (0.5-1 µs) costs nothing: our 2 KB of reads in flight hide it up to about 5 µs. The loop asks for an MSI every 32 buffers, as LitePCIe's driver; `max_perf` every 64.

<table>
<tr><th><sub>Host</sub></th><th><sub>DMA EP → host</sub></th><th><sub>DMA host → EP</sub></th><th><sub>Both at once</sub></th><th><sub><code>dma_test</code> loop</sub></th></tr>
<tr><td><sub>none (<code>max_perf</code>, the table above)</sub></td><td><sub>215.0</sub></td><td><sub>226.6</sub></td><td><sub>204.3 / 225.3</sub></td><td><sub>206.3 / 206.0</sub></td></tr>
<tr><td><sub>Raspberry Pi CM5 (<code>cm5_rpi</code>, 2026-12-22)</sub></td><td><sub>215.0</sub></td><td><sub>223.1</sub></td><td><sub>204.7 / 221.3</sub></td><td><sub>206.2 / 205.6</sub></td></tr>
<tr><td><sub>x86 desktop (<code>linux_pc</code>, estimated)</sub></td><td><sub>215.0</sub></td><td><sub>178.5</sub></td><td><sub>203.7 / 180.2</sub></td><td><sub>181.3 / 181.2</sub></td></tr>
<tr><td><sub><b>The CM5 board</b> (<code>PLUS_DMA_TEST</code>, 2026-12-24)</sub></td><td><sub>219.1</sub></td><td><sub>224.3</sub></td><td><sub>206.0 / 216.9</sub></td><td><sub>–</sub></td></tr>
<tr><td><sub><b>openPCIE's Artix-7 RC, on the board</b> (<a href="2.a7rc-tests/README.md#run-it">2026-12-24</a>)</sub></td><td><sub>219.2</sub></td><td><sub>222.3</sub></td><td><sub>–</sub></td><td><sub>–</sub></td></tr>
</table>

The board matches `cm5_rpi` within 2 % each way alone. Both at once, the board ran the RTL before the 8 read slots: 206.0 / 216.9, where `cm5_rpi` gives 204.0 / 211.0 for that RTL (204.7 / 221.3 now) ([Rates](../README.md#rates), [fit](https://github.com/chili-chips/openPCIE_BFM/blob/main/3.sw/a7rc/README.md#cm5_rpi-against-the-board)).

The CM5's CPU, build +BAR2 +DMA, on BAR2:

- **PIO writes hit the host's ceiling, not ours.** The CM5 issues about 4.9 million writes a second at any size. So 4- and 8-byte writes reach 20 and 39 MB/s, not 41 and 62.
- **64-byte write-combined writes match the table within 3 %.** DMA on the board: [Rates](../README.md#rates).
- **Reads one at a time are about 40 % slower:** the CM5 adds about 1 µs to each. A CPU reading an array keeps about 4 in flight: 7.8 and 15 MB/s with 4 and 8 bytes, more than the table's.

**Write-combined from user space.** A BAR that is only RAM is prefetchable (BAR2, 64-bit), so Linux gives user space `resource2_wc`, no driver needed. The board's 64-byte write-combined writes (182 MB/s) went through a kernel `ioremap_wc()` mapping ([details](../2.rtl/8.dma/README.md#prefetchable-bar2-write-combined-writes-from-user-space)).

### Time it takes to transfer 1 MByte

Worked out from the rates above.

| Host | Method | Bytes a packet | Host → EP | EP → host | Host's CPU |
|---|---|---|---|---|---|
| Linux | Firmware PIO (`PLUS_EDUBOS5`) | 8 | 1.5 s | 2.1 s | busy |
| Linux | Burst PIO | 8 | 16 ms | 170 ms | busy |
| Linux | Burst PIO, write-combined | 64 | 5.6 ms | 32 ms | busy |
| eduBOS5 | PIO | 128 | 74 ms | 160 ms | busy |
| Hardware | Burst PIO | 256 | 4.5 ms | 5.1 ms | free |
| any | **DMA** | 128 / 256 | **5.4 / 4.9 ms** | **5.4 / 4.9 ms** | **free** |

### One packet or many: when DMA pays off

<div align="center"><img alt="Time for one transfer against its size, log scales, host to EP and EP to host. Linux PIO with 8 bytes is fastest at 8 bytes (1.5 and 1.4 µs, DMA 4.1 and 3.2); at 64 KB, DMA takes 400 and 470 µs, 8-byte PIO 1,060 and 11,500, 64-byte write-combined PIO 360 and streaming loads 2,100, eduBOS5 4,900 and 11,000" src="../0.doc/2.rtl/dma-latency.svg" width="85%"></div>

- **For a packet or less, use PIO.** DMA's set-up and interrupt take longer than the data.
- **For many packets, use DMA.** It breaks even with 8-byte PIO at a few hundred bytes toward the EP, a few tens toward the host. Counting the host's software, at a few hundred bytes to a few KB.

The numbers behind the chart, how they were measured and what limits them: [8.dma](../2.rtl/8.dma/README.md#one-transfer-short-or-long).

## Eye scan, jitter and protocol analysis

⬜ Planned: a joint project with Goran Mahovlic (Intergalaktik, Radiona) and Cologne Chip ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

**Why.** On the ULX5-PCIe-1x in a CM5, a PLL charge-pump floor of 64 (`PHY_BISC_CP_MIN = 8`) gives clean loads; the loads that settled at 32 to 57 had errors ([1.phy](../2.rtl/1.phy/README.md)). An eye or jitter measurement at CP 32 and at CP 64 would show why.

**The GateMate SerDes measures its own eye** ([DS1001](../0.doc/0.Cologne-Chip/ds1001-GateMate-datasheet.Nov2026.pdf), 3.4.7, receiver margin analysis):

| What | Registers |
|---|---|
| a second receive sampler, monitor 2 | phase `RX_MON_PH_OFFSET` (64 steps), threshold `RX_TH_MON2` (32 steps) |
| eye counters | `RX_EYE_MEAS_EN`, `RX_EYE_MEAS_CFG`; correct and wrong counts of 11, 00, 001 and 110 (0x14 to 0x1D) |
| access | JTAG `0x25` (write or read the register file), `0x26` (the read data): on a live link, no logic in the FPGA |

A sweep of phase × threshold gives a 2-D eye, like Xilinx's IBERT. We asked Cologne Chip for the step sizes in ps and mV.

Cologne Chip's own material: [DS1001](../0.doc/0.Cologne-Chip/ds1001-GateMate-datasheet.Nov2026.pdf), "Receiver Margin Analysis" (page 77) and tables 2.46 and 2.47 (page 81); the [SerDes talk](https://www.colognechip.com/docs/presentations/gatemate-serdes-fpgaconf2025.pdf), FPGA Conference 2025 (the Eye Scan block, slides 10 and 18; [our copy](../0.doc/0.Cologne-Chip/GateMate-SerDes.FPGAconf2025.pdf)).

<div align="center">
  <img alt="Cologne Chip's SerDes Wizard: a terminal view of every SerDes register, read over JTAG; among them the eye counters RX_EYE_MEAS_* and the PLL calibration result PLL_BISC_CP" src="../0.doc/0.Cologne-Chip/serdes-wizard.FPGAconf2025-slide14.png" width="85%">
  <br><em>Cologne Chip's SerDes Wizard: every register, the eye counters and the PLL calibration result (PLL_BISC_CP) among them (FPGA Conference 2025, slide 14)</em>
</div>

**Tools.** Patrick Urban's [`serdestool.py`](https://github.com/pu-cc/gm_serdes_lb) (Cologne Chip) reads and writes the register file over an FTDI JTAG cable (pyftdi). It has an eye test case (`--tceyemeas`) with a plot (`eyetools.py`). On two ULX5M boards, though, the eye counters stay at 0 and `RX_EYE_MEAS_EN` never clears, with Cologne Chip's bitstream too. Other write-to-clear bits work, and a million extra TCK change nothing ([Goran Mahovlic's notes](https://github.com/goran-mahovlic/ulx5m-litex-ai/blob/main/ulx5m-gs-m2-serdes/docs/EYE_MEAS_UZROK.md), in Croatian). The cause is open, a question for Cologne Chip. Our build clocks the register file (`REGFILE_CLK_I`, the 25 MHz board clock), which those boards' bitstreams tied to 0. It also pins the PLL charge pump at 64; JTAG can unpin it.

**Both directions**

| Direction | Receiver | How |
|---|---|---|
| host → card | the card, in the CM5 | its own eye scan, at CP 32 and at CP 64 |
| card → host | a second GateMate | board A sends the SerDes PRBS at CP 32 or 64; board B, unchanged, counts errors and scans the eye. B's own jitter is the same in both runs, so the difference is A's. `TX_PRBS_FORCE_ERR` on A first shows that B counts errors |
| card → host, BER | the CM5's root port | [error injection](#error-injection) shows that it counts errors; then `ep-link-test` gives the bound |
| either | a scope of 4 GHz or more | the transmit eye and its jitter |

The CM5 has no eye scan of its own: PCIe's receiver margining starts at Gen4 (16 GT/s).

**Where it leads**

- 📈 **An IBERT for GateMate:** the sweep in [ngscopeclient](https://www.ngscopeclient.org) as a BERT instrument, through a small bridge, the way it shows MultiLANE's BERT. Open and scriptable.
- 🔎 **A PCIe protocol analyzer:** a GateMate card that listens on the link and feeds ngscopeclient's PCIe decoders. Our EP's [Extended Synch](../2.rtl/3.mac/README.md#a-disturbed-link-back-without-going-down) sends 1024 TS1 in Recovery, so an analyzer can lock. One SerDes listens to one direction. The CCGM1A2 has two, one per die (`SER0`, `SER1`), in the CCGM1A1's package, so one card can listen to both.

### References
- [PCIE Utils](https://mj.ucw.cz/sw/pciutils)
- [Debug PCIE issues using 'lspci' and 'setpci'](https://adaptivesupport.amd.com/s/article/1148199?language=en_US)
- [fpgas.online: PCIE enumeration test](https://github.com/fpgas-online/fpgas.online-test-designs/blob/main/docs/tests/pcie-enumeration.md)
- [Cologne Chip: Applications and IP](https://www.colognechip.com/programmable-logic/applications-and-ip), the SerDes Wizard among them
- [gm_serdes_lb](https://github.com/pu-cc/gm_serdes_lb): GateMate SerDes loopback tests and `serdestool.py` (register file and eye over JTAG)
- [openCologne-PCIe-linux-pio-tools](https://github.com/fractaslabs/openCologne-PCIe-linux-pio-tools) (Milan Mitch Jelicanin / [Fractas Labs](https://www.fractas.com)): `blink.py`, a first PIO check from a Linux host, tested on a Linux PC and a Raspberry Pi: finds the card in sysfs, maps BAR0 through `resource0`, writes and reads back one word

### PCIE protocol analyzers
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

## How the lab loads and qualifies a bitstream
This is @goran-mahovlic's routine ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)). The load and rebind commands are in [4.build](../4.build/README.md#load-the-bitstream).

1. **Load** over the card's DirtyJTAG probe, into configuration RAM only. No power cycle between loads.
2. **Enumerate:** on the CM5, rebind the PCIe controller (`brcm-pcie`) until `lspci` shows `1397:cc00`.
3. **Same start every time:** before each load, a reference bitstream, a rebind and 300 s of rest.
4. **Measure** 16 steps per load: 10 PIO (4-, 8- and 64-byte reads and writes, uncached and write-combined) and 6 DMA (`dma_test`, `dma_rate` both ways, MPS 256 and 128). Our link counters and the host's AER are read every 0.2 s, and `lspci -vvv` of both ends is taken after link-up, PIO and DMA.
5. **Qualify a release bitstream:** at least 4 loads, and its `CC_SERDES` configuration block compared byte for byte with a known-good bitstream (0 of 186 bytes differ).

## Board campaign, 2026-12-10
44 loads on a Raspberry Pi CM5 host, main `1762a03`, 2.5 GT/s x1, PIO and DMA in each. Two builds (32-bit DMA, and `PLUS_DMA_ADDR64`), three placement seeds each, 132 `lspci -vvv` snapshots of both ends. By @goran-mahovlic ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

- 💪 **The error handling holds under real line errors.** On one bitstream our receiver saw up to 902 code errors in a load, a bit error rate up to 3.6e-9: over 3,000 times what the spec allows. The data still came through whole: `dma_test` 0 errors, the link at 2.5 GT/s x1 in every snapshot, and the host's AER clean. Each bad symbol becomes EDB, the DLL drops the TLP and Naks it, and the host replays it. The line errors cost a few replays, nothing more.
- **64-bit DMA addresses cost no throughput** on the board: the same `dma_rate` with `PLUS_DMA_ADDR64` and without. In simulation with no host limit the longer headers cost 1.9 % at MPS 256, 3.7 % at 128 ([the cost](../2.rtl/8.dma/README.md#64-bit-addresses)).
- **The errors come during traffic,** not only at link training: in one load right after link-up, otherwise only once traffic ran.
- **The host's receiver is near clean.** Its AER error status was clear in all 132 snapshots; sampled every 0.2 s during traffic, one sample in 44 loads showed a bit.
- **The bit error rate.** A clean load here proved below 1.5e-11; 1e-12 takes about 20 minutes of link time. Both cards: BER below 1e-12 ([Bit error rate](#bit-error-rate)).

The errors came on our receiver only. They looked like one placement's (1 of 8 loads clean, against 18 of 20 for the others), but they are not: on a new IO board other seeds failed too, 0 of 4 clean. The cause is the PLL's calibration at each load, which the floor of 8 fixed ([1.phy](../2.rtl/1.phy/README.md)). This campaign also ran with the CM5's under-voltage flag set (4.82 to 4.86 V); the later ones did not.

> **`CC_SERDES` has no timing model at all today.** nextpnr times none of its ports, inputs or outputs, so a timing PASS says nothing about the paths between the SerDes and the fabric ([prjpeppercorn#43](https://github.com/YosysHQ/prjpeppercorn/issues/43), where Cologne Chip will add the timings; same gap in [nextpnr#1882](https://github.com/YosysHQ/nextpnr/issues/1882)). Until then, every `CC_SERDES` port of the PCLK domain meets a falling-edge flop: half a clock from the SerDes's rising edge, wherever the placer puts it ([`pipe_top`](../2.rtl/2.pipe/pipe_top.sv), [`phy_top`](../2.rtl/1.phy/phy_top.sv); on the TX side since [#35](https://github.com/chili-chips/openCologne-PCIE/issues/35)).

--------------------

#### End of Document
