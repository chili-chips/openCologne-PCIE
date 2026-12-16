# Lab Test

Tests of our EndPoint on a board, from the Linux host it is plugged into (a Raspberry Pi CM5, a PC). The simulation counterpart is [5.sim](../5.sim/README.md).

| File | What it does |
|---|---|
| [`1.sw/host/ep-link-test.c`](1.sw/host/ep-link-test.c) | the link and data-link test below; `-b 2` runs it in BAR2, `-c` prints the EP's [link counters](#link-counters) |
| [`1.sw/host/test-ep-link-test.sh`](1.sw/host/test-ep-link-test.sh) | `ep-link-test` against a mock sysfs tree, no board needed: each fault (a dead EP, a retrain, an uncorrectable error, ...) must fail it |

## Test and debug features

What finds a fault, and what proves there is none: on the board, from the host, and in simulation ([5.sim](../5.sim/README.md)). ✅ done, 🟠 partly, ⬜ planned.

**On the board**

| Feature | For | Turn it on | It proves | Status |
|---|---|---|---|---|
| [Link counters](#link-counters) | the EP's view of the link: 12 counters of errors, retrains, replays | always in: Vendor-Specific Capability (`CAP_VNDR`), revision 2; 3 with error injection. `ep-link-test -c` prints them; every run reads them each second | which side fails: the host → EP signal, the EP → host signal, or our logic | ✅ |
| [Bit error rate](#bit-error-rate) | the line against the spec's 1e-12 | `ep-link-test`, 20 min of link time: `-i 1200 -t 60` | host → EP: from our counters. EP → host: from the root port's errors, once error injection has shown it counts them | ✅ host → EP, both cards below 1e-12; 🟠 EP → host |
| [Error injection](#error-injection) | errors on purpose, EP → host | build: `PLUS_ERR_INJ = 1` ([`top_pkg`](../2.rtl/top_pkg.sv)). Run time: `CAP_VNDR+34` = N `[31:16]`, mode `[1:0]` (1 an LCRC bit, 2 an invalid 8b/10b code), `+38` the count; or `ep-link-test -e MODE[:N]` | the root port Naks and counts each corrupted TLP: its count can be trusted | 🟠 simulated; board run pending |
| [DMA test](#dma-test-plus_dma_test) | a frame generator and checker in the EP, both ways over the DMA: a picture sliding top to bottom, then left to right in negative | build: `PLUS_DMA_TEST = 1` | the DMA path end to end, every pixel, seen on a screen | ⬜ planned, asked of @goran-mahovlic ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)) |
| [Eye scan](#eye-scan-jitter-and-protocol-analysis) | the eye at the SerDes receiver, and the jitter behind it, e.g. at PLL CP 32 against 64 | JTAG only, any build: SerDes register file, instructions `0x25`/`0x26` | why a setting gives clean loads, not only that it does | ⬜ planned, with Goran Mahovlic and Cologne Chip ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)) |

**In simulation**

| Feature | For | Turn it on | It proves | Status |
|---|---|---|---|---|
| Error injection runs | the EP's injection, end to end | `bash top-copy.sh errinj PLUS_ERR_INJ=1`, in it `make EP=rtl A7RC_CASE=err-inj run` (an LCRC bit), with `IFACE=serial` (also an invalid code); `tb_dll_phy` step 11 ([4.dll](../2.rtl/4.dll/sim/README.md)) | each corrupted TLP Naked once, replayed good, counted alike by the EP and the RC | ✅ |
| Silent-endpoint trigger | the reads that silenced another EP (pci_eerie) on a board: BAR reads of 1-16 DW, all 32 tags busy, config reads among them | `make EP=rtl A7RC_CASE=cfg-race CFG_RACE=N run` | our EP answers every read and stays alive | ✅ PIPE and serial |
| Planted race | pci_eerie's TX arbiter race, in our `tlp_tx` | `TX_RACE=1` (simulation only) | the trigger catches the bug it was made for | ✅ caught: silent after 346 reads |
| Host faults, noise, PERST# | the host corrupts, drops and delays packets; line noise; a Fundamental Reset | the tester's default run; `NOISE=20`, `PERST=1` | Naks, replays, Recovery; the link counters match the faults | ✅ |
| Checker mutants | broken EP models | `make mutants` | the host's spec checker catches each broken rule | ✅ 39 of 39 |
| Known failures | runs that must fail: `rtl-txrace-bug` (the planted race), `fault-nocpl` (an EP model that never completes) | `run-regression.sh` (`KNOWN`) | each fails as expected, with its own message | ✅ |

All of the simulation table runs in `run-regression.sh` ([5.sim](../5.sim/README.md#sanity-and-regression)).

## ep-link-test

A long run against the EP's BAR0, its 4 KB PIO memory, or with `-b 2` against BAR2 ([Burst PIO](#burst-pio-bar2)), in two phases. Who answers BAR0 depends on the build: by default (`PLUS_EDUBOS5 = 0` in [`top_pkg`](../2.rtl/top_pkg.sv)) a `hw_pio`, block RAM in hardware, as BAR2; with `PLUS_EDUBOS5 = 1` the firmware on the CPU ([3.sw](../3.sw/README.md)).

| Phase | Default | What it does |
|---|---|---|
| Idle | 600 s | a known value written once, then one 1-DW read of it a second, checked: the link stays up with no traffic |
| Inject (`-e` only) | as traffic | the EP corrupts one TLP in N it sends, while the host reads 1,000 times a second ([error injection](#error-injection)) |
| Traffic | 600 s | every 5 s: a burst of 20,000 posted 1-DW writes to BAR0, timed (MB/s) and read back; then a write of a known value and 500 single reads of it, 20 µs apart, each timed (latency) and checked |

Every second, in both phases, it reads the root port's AER (receiver error, bad TLP, bad DLLP, replay rollover, replay timeout, uncorrectable) and its Link Status: a retrain or a link drop. Our EP has no AER, so the root port is where the host sees errors; of our own receiver's errors the host sees only `CorrErr+` in our Device Status (`lspci -vvv`), so read [the link counters](#link-counters) for them. When Linux's AER driver owns the root port (it has `aer_dev_*` files in sysfs), the tool reads that driver's counters and writes nothing: the driver reads and clears the status registers itself, and a second reader clearing them would hide errors from it. Without the driver, the tool reads the status registers and clears them (RW1C).

It ends with one report line per phase: AER (the driver's event counts, or the seconds with each flag set), retrains and link-down seconds, the reads checked and the mismatches (a read that comes back all ones, no answer, is one); for traffic, the burst rate (min / mean / max) and the read latency (min / mean / max). With [the link counters](#link-counters), also what they grew by, and a line for the EP's receiver: the bits it received and an upper bound of its bit error rate ([below](#bit-error-rate)). It exits 0 (`PASS`) when the link held (no drop, no retrain), the root port saw no uncorrectable error, none of the EP's twelve link counters grew (each counts trouble), and at least one read was checked and all came back right; else 1, with the reasons. An older bitstream has 8-bit counters (revision 1): they are printed, but neither judged nor used for a BER.

No board at hand: `bash 1.sw/host/test-ep-link-test.sh` runs the tool against a mock sysfs tree, one fault at a time.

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
| `-c` | | print the EP's [link counters](#link-counters) and end |
| `-e MODE[:N]` | N = 100 | [error injection](#error-injection): an inject phase between idle and traffic |

### What to compare with

- **Write rate:** 1-DW writes at Gen1 x1 carry 4 bytes in 24 symbols, so the line limit is 41.7 MB/s. The RC model's tester measures the same in simulation (`5.sim`, `make BURST=2400`; the `===> Probe: posted burst` line). A rate far below the limit points at the EP's credits or its receive buffer ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)).
- **Read latency:** the host's view, from the MRd to the CplD; the RC model prints its own (`===> Probe: read`).
- **AER:** any replay timeout or rollover means the EP's TLPs needed a replay; any bad TLP or DLLP means the line or our framing (the EP's side: [its link counters](#link-counters)).
- **A board, for reference** (Raspberry Pi CM5, [Board campaign](#board-campaign-2026-12-10)): the root port's AER stays clear; DMA 176.2 MB/s at MPS 256 (`litepcie_util dma_rate`); 64-byte write-combined writes to BAR2 182 MB/s.

## Link counters

**When the link misbehaves, ask the EP first:**

```sh
sudo ./ep-link-test -c
```

It prints twelve counters that our EP keeps in hardware ([`link_counters`](../2.rtl/link_counters.sv), [#27](https://github.com/chili-chips/openCologne-PCIE/issues/27)). They survive a link drop: only PERST#, a new bitstream or a write clears them. So after a drop, bring the link back (`echo 1 > /sys/bus/pci/rescan`) and read what led to it. The normal run reads them every second, never clears them (a clear would lose the events between the read and the write), and reports what they grew by beside the root port's AER. They are 32 bits and wrap, so the tool takes differences mod 2^32. An older bitstream has 8-bit counters that stop at 255 (capability revision 1): the tool prints them as before, `+` marking one that reached 255.

What it looks like, here with the values of our serial co-simulation, where the host injects one fault of each kind and retrains the link (not from a board):

```
L0 exits             9
link downs           0
code errors          1
disparity errors     1
bad TLPs             2
bad DLLPs            1
Naks sent            4
duplicate TLPs       2
Naks received        2
replay timeouts     12
replay rollovers     1
RX buffer errors     0
```

**On a healthy link everything but L0 exits stays 0.**

| Counter | It means | Look at |
|---|---|---|
| L0 exits | the link retrained (Recovery), or dropped | a few at boot are normal: the host retrains for its settings |
| link downs | the link was lost, and trained anew from Detect | power, PERST#, the signal |
| code errors, disparity errors | a symbol arrived damaged, in L0 (8b/10b) | **the host → EP signal**: eye, REFCLK, our receiver's settings |
| Bad TLPs, Bad DLLPs | a packet with a wrong checksum | the same, if there are 8b/10b errors too; without them, our receive logic |
| Naks sent | we asked for a packet again | follows the Bad TLPs |
| duplicate TLPs | the host sent a packet again that we had | our Acks got lost, or came too late for it |
| Naks received | the host got a bad packet from us | **the EP → host signal**: TX settings, or our transmit logic |
| replay timeouts | no answer from the host to a packet in time | the EP → host signal, or a host with slow Acks |
| replay rollovers | four replays in a row with no answer: we retrained the link | the same, much worse |
| RX buffer errors | the SerDes receive buffer ran over or empty | the two ends do not share REFCLK |

Each is 32 bits and wraps: even at an event every clock, that takes 137 s, so a read a second misses none. When the host drops the link by itself, the last symbols may be damaged, so a few code errors next to a link down are no sign of a bad signal.

**From a board** (Raspberry Pi CM5, 44 loads, [Board campaign](#board-campaign-2026-12-10)): read every 0.2 s through 16 PIO and DMA steps, the error counters stayed at 0 on 18 of 20 loads of five bitstreams (the other 2 loads: 1 and 2 errors). One placement of the same RTL gave code errors on 7 of 8 loads, up to 902 in a load, while the data stayed whole (`dma_test` 0 errors): so judge a bitstream by its counters over several loads and at least two seeds ([how the lab qualifies one](#how-the-lab-loads-and-qualifies-a-bitstream)), not by its data alone.

### Bit error rate

`ep-link-test` prints it for each phase:

```
         EP RX: 1.5e+12 bits in 600 s (2.5 GT/s x1, 10 bits a symbol), 0 code + disparity errors: BER < 2e-12 (95 %; a word counts once)
```

The bits are those on the line: the seconds the counters cover, times the link's rate and lanes from the root port's Link Status (2.5 Gb/s at Gen1 x1, 10 bits a symbol). The errors are the code and disparity errors. The bound is the Poisson upper bound at 95 % confidence: 3.0 over the bits with no error, 4.7 with one, 6.3 with two (chi-square, `chi2(0.95, 2k + 2) / 2`). A word with several bad symbols counts once, so the errors are a lower bound on the bit errors, and the BER bound holds for single-bit errors.

The spec asks for 1e-12 (Base 4.3): that takes 3e12 bits, about **20 minutes** of link time with no error; a 10-minute phase shows only 2e-12. Every symbol counts, SKP and idle too, so the line need not carry traffic all along: `ep-link-test -i 1200 -t 60`. On the board so far (Goran Mahovlic's numbers, with 3.69 over the bits: the upper limit of a two-sided 95 % interval, about 23 % more cautious than `ep-link-test`'s 3.0): a clean load below 1.5e-11 (about 2.46e11 bits), the bad placement 1e-10 to 3.6e-9; with the PLL calibration floor at 8 ([1.phy](../2.rtl/1.phy/README.md)), the ulx5-PCIe-1x in a CM5, each load under DMA on its own (loads are not pooled: the error rate changes from load to load): below 9.8e-13 on each of 3 loads of 1501 s, below 9.8e-14 on one load of 4.2 h; the ULX5M-M2 on the v005 GS board, below 1e-12 (not yet in a CM5 with the latest build). Both meet the spec, both at 1.1 V. A bound from clean loads falls with the bits counted, so the two bounds rank the link time, not the cards ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

Without the tool, as root: `setpci -s <BDF> CAP_VNDR+4.L CAP_VNDR+8.L ...` reads them, one to a word; a write to a word clears its counter. `CAP_VNDR.L` is `02340009` (revision 2, 52 bytes; revision 3, with [error injection](#error-injection): `033C0009`, 60 bytes; revision 1: `01100009`, the twelve counters a byte each in `+4` to `+C`):

| Word | Counter | Word | Counter | Word | Counter |
|---|---|---|---|---|---|
| `+4` | L0 exits | `+14` | Bad TLPs | `+24` | Naks received |
| `+8` | link downs | `+18` | Bad DLLPs | `+28` | replay timeouts |
| `+C` | code errors | `+1C` | Naks sent | `+2C` | replay rollovers |
| `+10` | disparity errors | `+20` | duplicate TLPs | `+30` | RX buffer errors |
| `+34` | error injection: control (revision 3) | `+38` | error injection: TLPs corrupted | | |

**If the link never comes up,** the host cannot read them: that takes a logic analyzer ([#31](https://github.com/chili-chips/openCologne-PCIE/issues/31)).

### Error injection

A root port that counts no error proves little: it may not count them ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)). A bitstream built with `PLUS_ERR_INJ = 1` ([`top_pkg`](../2.rtl/top_pkg.sv)) can corrupt one TLP in N that the EP sends, on command, its first transmission only: the replay is good, so no data is lost. Each one must come back as a Nak, and the root port must count it. Then, with injection off, the root port's count is the line's: an EP → host error bound.

| Word | Bits | Meaning |
|---|---|---|
| `+34` control | `[31:16]` N, `[1:0]` mode | one TLP in N (1 to 65535); mode 0 off, 1 an LCRC bit flipped, 2 an LCRC symbol sent as an invalid 8b/10b code |
| `+38` count | `[31:0]` | the TLPs corrupted, read-only; it wraps |

Both clear when the link goes down. One corruption at a time: the next waits until the host has Acked the last, so the Naks received grow by the count exactly. The root port counts mode 1 as a bad TLP, mode 2 as a receiver error.

On the board, one bitstream:

```sh
sudo ./ep-link-test -e 1:100 -i 60 -t 1200   # mode 1, then 20 min clean
sudo ./ep-link-test -e 2:100 -i 60 -t 60
```

The inject phase reads the PIO 1,000 times a second for `-t` seconds; PASS needs: count = the EP's Naks received = the root port's bad TLPs (mode 1) or receiver errors (mode 2), not 0. The clean phase after it prints `host RX (EP -> root port, injection off): ... BER < ...`, the bound over the root port's receiver errors, bad TLPs and bad DLLPs; it is only called a bound when the inject phase passed. Without the tool: `setpci -s <BDF> CAP_VNDR+34.L=00640001` (N 100, mode 1), `CAP_VNDR+38.L` to read the count, `CAP_VNDR+34.L=0` to stop.

In simulation: `tb_dll_phy` step 11 ([4.dll](../2.rtl/4.dll/README.md)), and the RC model's testcase `err-inj` ([5.sim](../5.sim/README.md)), on PIPE (mode 1) and the serial line (both modes).

## Burst PIO (BAR2)

BAR2 is 64 KB of block RAM that the EP answers in hardware, with no CPU in the path ([how it works](../2.rtl/README.md#burst-pio-bar2-in-hardware)). The point of it is TLP size: one MemWr or MemRd moves up to 256 bytes (Max_Payload_Size), not 4. Which host can show that decides the test.

| Host | What its CPU sends to BAR2 | What the test shows |
|---|---|---|
| openPCIE's Artix-7 RC | 32-DW MemWr and MemRd, built by its firmware | the bursts themselves, both ways, against BAR0 |
| Linux (Raspberry Pi CM5, PC) | 1-DW loads and stores (2-DW for a 64-bit one) through `resource2`, uncached; BAR2 is prefetchable when it is only RAM (`BAR2_PF`), so `resource2_wc` also gives write-combined stores, 64 B a MemWr | the hardware path: correct data; with `PLUS_EDUBOS5 = 1`, how much faster a read comes back than from the firmware |

### With openPCIE's RC

openPCIE's RC firmware already sends bursts: `pcie_burst_test()` writes 32 DW in one MemWr and reads them back in one MemRd, and `pcie_perf_test()` times 1-DW requests against one burst. With `PIO_BURST=1`, `RC-direct` runs both in BAR0, then again in BAR2 ([openPCIE 3.sw](https://github.com/chili-chips/openPCIE/blob/main/3.sw/README.md#3-self-test--debug-codes)).

1. Build our bitstream with `PLUS_BAR2_BURSTPIO = 1` in [`top_pkg`](../2.rtl/top_pkg.sv): BAR2 is off by default.
2. Build openPCIE's firmware with bursts: `make PIO_BURST=1` in its `4.build/sw_build`, and load it on the Artix-7 board.
3. Plug our card in and power up. BAR0 lands at `0x8000_0000`. BAR2 is 64-bit and prefetchable when it is only RAM (`BAR2_PF` in [`top_pkg`](../2.rtl/top_pkg.sv)): where it lands is up to the RC's enumeration; with `BAR2_PREFETCH = 0` it is a 32-bit BAR, at `0x8001_0000`.
4. Read the result on the RC board: the PASS LED (`0x0000_FACE`) means every burst came back as written, in both BARs; `0xBAD0_0004` means a burst, or the throughput test, did not.

### With a Linux host

```sh
sudo ./ep-link-test -b 0 -i 60 -t 60    # BAR0's PIO
sudo ./ep-link-test -b 2 -i 60 -t 60    # Burst PIO in hardware: same test
```

Compare the two report lines. The write rate stays near the 1-DW line limit (41.7 MB/s) in both: the host sends 1-DW writes either way. The read latency shows the difference only in a build with the CPU (`PLUS_EDUBOS5 = 1`): there the firmware answers a BAR0 read in software, BAR2 in a few clocks. In the default build both BARs are a `hw_pio`, so their latencies should match. Burst writes from Linux: map `resource2_wc` (64-byte write-combined MemWr; 182 MB/s on a Raspberry Pi CM5). Burst reads need the DMA.

### In simulation

- **Block bench:** [`2.rtl/5.tlp/sim/run-pio.sh`](../2.rtl/5.tlp/sim/run-pio.sh), random BAR2 MemWr and MemRd (3-DW and 4-DW headers, Byte Enables, up to 128 DW) against a reference memory.
- **Co-simulation:** the RC model's random mix writes and reads every BAR it finds, BAR2 too, across their first 4 KB ([5.sim](../5.sim/README.md)).

## DMA (LitePCIe)

**Run on a board:** a Raspberry Pi CM5 host, 0 errors, 176.2 MB/s at MPS 256 ([Board campaign](#board-campaign-2026-12-10)): with 32-bit DMA addresses and a 32-bit DMA window (`dtoverlay=pcie-32bit-dma-pi5`), and with `PLUS_DMA_ADDR64` without that overlay (4 of 4 loads), once the driver has the fix in step 2. The DMA ([8.dma](../2.rtl/8.dma/README.md)) keeps LitePCIe's register map, so the test is LitePCIe's own: its Linux driver and `litepcie_util dma_test`, unchanged. The data goes host TX buffers → MemRd → our Reader → loopback → our Writer → MemWr → host RX buffers, and `dma_test` checks it.

1. Build our bitstream with `PLUS_DMA = 1` in [`top_pkg`](../2.rtl/top_pkg.sv). On a host with RAM above 4 GB (e.g. a Raspberry Pi CM5) also `PLUS_DMA_ADDR64 = 1`: 64-bit DMA addresses ([8.dma](../2.rtl/8.dma/README.md#64-bit-addresses)).
2. Build LitePCIe's `software/kernel` and `software/user` with our [`csr.h`](1.sw/litepcie/csr.h) and [`soc.h`](1.sw/litepcie/soc.h) copied in. With `PLUS_DMA_ADDR64 = 1`, set `DMA_ADDR_WIDTH` to 64 in `soc.h`. With 32, the driver asks Linux for buffers below 4 GB, and on such a host it fails with "Failed to allocate dma buffers" unless an overlay gives it 32-bit DMA memory. With 64 it fails the same way until `software/kernel/main.c` calls `dma_set_mask_and_coherent()` instead of `dma_set_mask()`: one line, offered to LitePCIe as [litepcie#273](https://github.com/enjoy-digital/litepcie/pull/273) ([why](../2.rtl/8.dma/README.md#64-bit-addresses)).
3. Load the driver and bind it to our IDs: `insmod litepcie.ko`, then `echo 1397 cc00 > /sys/bus/pci/drivers/litepcie/new_id`.
4. Run `litepcie_util dma_test -t 10`. Pass: `ERRORS` stays 0. Then `litepcie_util dma_rate`: on a CM5 at MPS 256, 176.2 MB/s.
5. Read [the link counters](#link-counters) before and after: they show the line's errors that the DLL's replays hid from `dma_test`.

In simulation, the same steps run in the co-simulation's LitePCIe stage ([8.dma, Simulation](../2.rtl/8.dma/README.md#simulation)).

### DMA test (`PLUS_DMA_TEST`)

⬜ Planned: asked of @goran-mahovlic, from his frame source ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)). `dma_test` checks a loop; this checks each direction alone, at its full rate, with data that is easy to see.

| Direction | Source | Checker | Result |
|---|---|---|---|
| EP → host | a picture generator in front of the DMA writer | the host, frame by frame; shown live | bad frames, MB/s |
| host → EP | the host sends the same frames | in the EP, behind the DMA reader | error count in registers |

The picture moves: frame k is a base picture shifted by (dx, dy). It slides top to bottom first, then left to right with every bit inverted. So each row crosses the buffer boundaries at every offset, and every bit is seen as 0 and as 1. The base picture is a formula (colour bars, a grid, low bits from a hash of x and y), so both checkers compute each expected pixel from the frame number alone.

On a Raspberry Pi CM5, EP → host, Goran's generator held 181.71 MB/s for 30 minutes: 327 GB, 0 bad frames.

## Eye scan, jitter and protocol analysis

⬜ Planned: a joint project with Goran Mahovlic (Intergalaktik, Radiona) and Cologne Chip ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

**Why.** On the ulx5-PCIe-1x in a CM5, a PLL charge-pump floor of 64 (`PHY_BISC_CP_MIN = 8`) gives clean loads; the loads that settled at 32 to 57 had errors ([1.phy](../2.rtl/1.phy/README.md)). An eye or jitter measurement at CP 32 and at CP 64 would show why.

**The GateMate SerDes measures its own eye** ([DS1001](../0.doc/0.Cologne-Chip/ds1001-GateMate-datasheet.Nov2026.pdf): receiver margin analysis; 3.4.7):

| What | Registers |
|---|---|
| a second receive sampler, monitor 2 | phase `RX_MON_PH_OFFSET` (64 steps), threshold `RX_TH_MON2` (32 steps) |
| eye counters | `RX_EYE_MEAS_EN`, `RX_EYE_MEAS_CFG`; correct and wrong counts of 11, 00, 001 and 110 (0x14 to 0x1D) |
| access | JTAG `0x25` (write or read the register file), `0x26` (the read data): on a live link, no logic in the FPGA |

A sweep of phase × threshold gives a 2-D eye, like Xilinx's IBERT. The step sizes in ps and mV: asked of Cologne Chip.

Cologne Chip on it: [DS1001](../0.doc/0.Cologne-Chip/ds1001-GateMate-datasheet.Nov2026.pdf), "Receiver Margin Analysis" (page 77) and tables 2.46 and 2.47 (page 81); the [SerDes talk](https://www.colognechip.com/docs/presentations/gatemate-serdes-fpgaconf2025.pdf), FPGA Conference 2025 (the Eye Scan block, slides 10 and 18; [our copy](../0.doc/0.Cologne-Chip/GateMate-SerDes.FPGAconf2025.pdf)).

<div align="center">
  <img alt="Cologne Chip's SerDes Wizard: a terminal view of every SerDes register, read over JTAG; among them the eye counters RX_EYE_MEAS_* and the PLL calibration result PLL_BISC_CP" src="../0.doc/0.Cologne-Chip/serdes-wizard.FPGAconf2025-slide14.png" width="85%">
  <br><em>Cologne Chip's SerDes Wizard: every register, the eye counters and the PLL calibration result (PLL_BISC_CP) among them (FPGA Conference 2025, slide 14)</em>
</div>

**Tools.** Patrick Urban's [`serdestool.py`](https://github.com/pu-cc/gm_serdes_lb) (Cologne Chip) reads and writes the register file over an FTDI JTAG cable (pyftdi), and has an eye test case (`--tceyemeas`) with a plot (`eyetools.py`). On two ULX5M boards the eye counters stay at 0 and `RX_EYE_MEAS_EN` never clears, with Cologne Chip's bitstream too, though other write-to-clear bits work and a million extra TCK change nothing ([Goran Mahovlic's notes](https://github.com/goran-mahovlic/ulx5m-litex-ai/blob/main/ulx5m-gs-m2-serdes/docs/EYE_MEAS_UZROK.md), in Croatian). The cause is open: a question for Cologne Chip. Our build clocks the register file (`REGFILE_CLK_I`, the 25 MHz board clock), which those boards' bitstreams tied to 0, and pins the PLL charge pump at 64; JTAG can unpin it.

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
- 🔎 **A PCIe protocol analyzer:** a GateMate card that listens on the link and feeds ngscopeclient's PCIe decoders. Our EP's [Extended Synch](../2.rtl/3.mac/README.md#a-disturbed-link-back-without-going-down) sends 1024 TS1 in Recovery, so an analyzer can lock. One SerDes listens to one direction. The CCGM1A2 has two, one per die (`SER0`, `SER1`), in the CCGM1A1's package: one card can listen to both.

### References
- [PCIE Utils](https://mj.ucw.cz/sw/pciutils)
- [Debug PCIE issues using 'lspci' and 'setpci'](https://adaptivesupport.amd.com/s/article/1148199?language=en_US)
- [fpgas.online: PCIE enumeration test](https://github.com/fpgas-online/fpgas.online-test-designs/blob/main/docs/tests/pcie-enumeration.md)
- [Cologne Chip: Applications and IP](https://www.colognechip.com/programmable-logic/applications-and-ip), the SerDes Wizard among them
- [gm_serdes_lb](https://github.com/pu-cc/gm_serdes_lb): GateMate SerDes loopback tests and `serdestool.py` (register file and eye over JTAG)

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
By @goran-mahovlic's lab ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)); the commands in [4.build](../4.build/README.md#load-the-bitstream).

1. **Load:** openFPGALoader over a Raspberry Pi Pico running DirtyJTAG, built onto the card; into configuration RAM only, at 250 kHz, a bitstream packed with `gmpack --reset`. No power cycle between loads.
2. **Enumerate:** on the CM5, unbind and bind the PCIe controller (`brcm-pcie`), up to 3 times, until `lspci` shows `1397:cc00`.
3. **Same start every time:** before each load, a reference bitstream, a rebind and 300 s of rest.
4. **Measure:** 16 steps per load, 10 PIO (4-, 8- and 64-byte reads and writes, uncached and write-combined) and 6 DMA (`dma_test`, `dma_rate` both ways, MPS 256 and 128), with our link counters and the host's AER read every 0.2 s, and `lspci -vvv` of both ends after link-up, PIO and DMA.
5. **Qualify a release bitstream:** at least 4 loads, and its `CC_SERDES` configuration block compared byte for byte with a known-good bitstream (0 of 186 bytes differ).

## Board campaign, 2026-12-10
44 loads on a Raspberry Pi CM5 host, main `1762a03`, 2.5 GT/s x1, PIO and DMA in each: two builds (32-bit DMA, and `PLUS_DMA_ADDR64`), three placement seeds each, 132 `lspci -vvv` snapshots of both ends. By @goran-mahovlic ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

- 💪 **The error handling holds under real line errors.** On one placement our receiver saw up to 902 code errors in a load, a bit error rate up to 3.6e-9: over 3,000 times what the spec allows. The data came through whole all the same: `dma_test` 0 errors, 176.2 MB/s, the link at 2.5 GT/s x1 in every snapshot, and the host's AER clean. Each bad symbol becomes EDB (8.15.1), the DLL drops the TLP and Naks it, and the host replays it: the line errors cost a few replays, nothing more.
- **64-bit DMA addresses cost no throughput** on the board either: 176.2 MB/s with `PLUS_DMA_ADDR64` and without, as in simulation ([the cost](../2.rtl/8.dma/README.md#64-bit-addresses)).
- **The errors come during traffic,** not only at link training: in one load at once after link-up, otherwise only once traffic ran.
- **The host's receiver is near clean:** its AER error status clear in all 132 snapshots; sampled every 0.2 s during traffic, one sample in 44 loads showed a bit.
- **The bit error rate is not yet shown to meet the spec.** A clean load proves below 1.5e-11 (95%, about 2.46e11 bits); the spec asks for 1e-12 (Base 4.3), which takes about 3e12 bits: one load with about 20 minutes of link time, `ep-link-test -i 1200 -t 60` (it prints the bound itself). Shown since: both cards below 1e-12 ([Bit error rate](#bit-error-rate)).

The errors came on our receiver only. They looked like one placement's (1 of 8 loads clean, against 18 of 20 for the others), but they are not: on a new IO board other seeds failed too, 0 of 4 clean. The cause is the PLL's calibration at each load, which the floor of 8 fixed ([1.phy](../2.rtl/1.phy/README.md)). This campaign also ran with the CM5's under-voltage flag set (4.82 to 4.86 V); the later ones did not.

> **`CC_SERDES` has no timing model at all today.** nextpnr times none of its ports, inputs or outputs, so a timing PASS says nothing about the paths between the SerDes and the fabric ([nextpnr#1882](https://github.com/YosysHQ/nextpnr/issues/1882), where Cologne Chip is adding the timings). Until it has one, every `CC_SERDES` port of the PCLK domain meets a falling-edge flop: half a clock from the SerDes's rising edge, wherever the placer puts it ([`pipe_top`](../2.rtl/2.pipe/pipe_top.sv), [`phy_top`](../2.rtl/1.phy/phy_top.sv); on the TX side since [#35](https://github.com/chili-chips/openCologne-PCIE/issues/35)).

--------------------

#### End of Document
