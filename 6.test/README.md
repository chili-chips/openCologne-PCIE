# Lab Test

Tests of our EndPoint on a board, from the Linux host it is plugged into (a Raspberry Pi CM5, a PC). The simulation counterpart is [5.sim](../5.sim/README.md).

| File | What it does |
|---|---|
| [`1.sw/host/ep-link-test.c`](1.sw/host/ep-link-test.c) | the link and data-link test below; `-b 2` runs it in BAR2, `-c` prints the EP's [link counters](#link-counters) |
| [`1.sw/host/test-ep-link-test.sh`](1.sw/host/test-ep-link-test.sh) | `ep-link-test` against a mock sysfs tree, no board needed: each fault (a dead EP, a retrain, an uncorrectable error, ...) must fail it |

## ep-link-test

A long run against the EP's BAR0, its 4 KB PIO memory, or with `-b 2` against BAR2 ([Burst PIO](#burst-pio-bar2)), in two phases. Who answers BAR0 depends on the build: by default (`PLUS_EDUBOS5 = 0` in [`top_pkg`](../2.rtl/top_pkg.sv)) a `hw_pio`, block RAM in hardware, as BAR2; with `PLUS_EDUBOS5 = 1` the firmware on the CPU ([3.sw](../3.sw/README.md)).

| Phase | Default | What it does |
|---|---|---|
| Idle | 600 s | a known value written once, then one 1-DW read of it a second, checked: the link stays up with no traffic |
| Traffic | 600 s | every 5 s: a burst of 20,000 posted 1-DW writes to BAR0, timed (MB/s) and read back; then a write of a known value and 500 single reads of it, 20 µs apart, each timed (latency) and checked |

Every second, in both phases, it reads the root port's AER (receiver error, bad TLP, bad DLLP, replay rollover, replay timeout, uncorrectable) and its Link Status: a retrain or a link drop. Our EP has no AER, so the root port is where the host sees errors; of our own receiver's errors the host sees only `CorrErr+` in our Device Status (`lspci -vvv`), so read [the link counters](#link-counters) for them. When Linux's AER driver owns the root port (it has `aer_dev_*` files in sysfs), the tool reads that driver's counters and writes nothing: the driver reads and clears the status registers itself, and a second reader clearing them would hide errors from it. Without the driver, the tool reads the status registers and clears them (RW1C).

It ends with one report line per phase: AER (the driver's event counts, or the seconds with each flag set), retrains and link-down seconds, the reads checked and the mismatches (a read that comes back all ones, no answer, is one); for traffic, the burst rate (min / mean / max) and the read latency (min / mean / max). It exits 0 (`PASS`) when the link held (no drop, no retrain), the root port saw no uncorrectable error, and at least one read was checked and all came back right; else 1, with the reasons.

No board at hand: `bash 1.sw/host/test-ep-link-test.sh` runs the tool against a mock sysfs tree, one fault at a time.

### Build and run

On the host, as root:

```sh
gcc -O2 -o ep-link-test 1.sw/host/ep-link-test.c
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

### What to compare with

- **Write rate:** 1-DW writes at Gen1 x1 carry 4 bytes in 24 symbols, so the line limit is 41.7 MB/s. The RC model's tester measures the same in simulation (`5.sim`, `make BURST=2400`; the `===> Probe: posted burst` line). A rate far below the limit points at the EP's credits or its receive buffer ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)).
- **Read latency:** the host's view, from the MRd to the CplD; the RC model prints its own (`===> Probe: read`).
- **AER:** any replay timeout or rollover means the EP's TLPs needed a replay; any bad TLP or DLLP means the line or our framing (the EP's side: [its link counters](#link-counters)).
- **A board, for reference** (Raspberry Pi CM5, [Board campaign](../README.md#board-campaign-2026-12-10)): the root port's AER stays clear; DMA 176.2 MB/s at MPS 256 (`litepcie_util dma_rate`); 64-byte write-combined writes to BAR2 182 MB/s.

## Link counters

**When the link misbehaves, ask the EP first:**

```sh
sudo ./ep-link-test -c
```

It prints twelve counters that our EP keeps in hardware ([`link_counters`](../2.rtl/link_counters.sv), [#27](https://github.com/chili-chips/openCologne-PCIE/issues/27)). They survive a link drop: only PERST#, a new bitstream or a write clears them. So after a drop, bring the link back (`echo 1 > /sys/bus/pci/rescan`) and read what led to it. The normal run reads them every second, never clears them (a clear would lose the events between the read and the write), and reports what they grew by beside the root port's AER; `+` marks a counter that reached 255.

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

Each stops at 255. When the host drops the link by itself, the last symbols may be damaged, so a few code errors next to a link down are no sign of a bad signal.

**From a board** (Raspberry Pi CM5, 44 loads, [Board campaign](../README.md#board-campaign-2026-12-10)): read every 0.2 s through 16 PIO and DMA steps, the error counters stayed at 0 on 18 of 20 loads of five bitstreams (the other 2 loads: 1 and 2 errors). One placement of the same RTL gave code errors on 7 of 8 loads, up to 902 in a load, while the data stayed whole (`dma_test` 0 errors): so judge a bitstream by its counters over several loads and at least two seeds ([how the lab qualifies one](../README.md#how-the-lab-loads-and-qualifies-a-bitstream)), not by its data alone.

### Bit error rate

From the counters: code and disparity errors over the bits received, the line's 2.5 Gb/s (10 bits a symbol) times the seconds of the run. With no errors, the bound at 95% confidence is 3.69 over the bits (0 errors, Poisson). The spec asks for 1e-12 (Base 4.3): that takes 3.69e12 bits, about **25 minutes** of link time with no error; a 10-minute traffic phase shows only 2.5e-12. Every symbol counts, SKP and idle too, so the line need not carry traffic all along: `ep-link-test -i 1500 -t 60`, and what its report says the counters grew by. On the board so far, a clean load shows below 1.5e-11 (about 2.46e11 bits), and the bad placement 1e-10 to 3.6e-9. A 25-minute run is still to do.

Without the tool, as root: `setpci -s <BDF> CAP_VNDR+4.L CAP_VNDR+8.L CAP_VNDR+C.L` reads them, four to a word; a write of 0 clears:

| Word | `[7:0]` | `[15:8]` | `[23:16]` | `[31:24]` |
|---|---|---|---|---|
| `+4` | L0 exits | link downs | code errors | disparity errors |
| `+8` | Bad TLPs | Bad DLLPs | Naks sent | duplicate TLPs |
| `+C` | Naks received | replay timeouts | replay rollovers | RX buffer errors |

**If the link never comes up,** the host cannot read them: that takes a logic analyzer ([#31](https://github.com/chili-chips/openCologne-PCIE/issues/31)).

## Burst PIO (BAR2)

BAR2 is 64 KB of block RAM that the EP answers in hardware, with no CPU in the path ([how it works](../2.rtl/README.md#burst-pio-bar2-in-hardware)). The point of it is TLP size: one MemWr or MemRd moves up to 128 bytes, not 4. Which host can show that decides the test.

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

**Run on a board:** a Raspberry Pi CM5 host, 0 errors, 176.2 MB/s at MPS 256 ([Board campaign](../README.md#board-campaign-2026-12-10)): with 32-bit DMA addresses and a 32-bit DMA window (`dtoverlay=pcie-32bit-dma-pi5`), and with `PLUS_DMA_ADDR64` without that overlay (4 of 4 loads), once the driver has the fix in step 2. The DMA ([8.dma](../2.rtl/8.dma/README.md)) keeps LitePCIe's register map, so the test is LitePCIe's own: its Linux driver and `litepcie_util dma_test`, unchanged. The data goes host TX buffers → MemRd → our Reader → loopback → our Writer → MemWr → host RX buffers, and `dma_test` checks it.

1. Build our bitstream with `PLUS_DMA = 1` in [`top_pkg`](../2.rtl/top_pkg.sv). On a host with RAM above 4 GB (e.g. a Raspberry Pi CM5) also `PLUS_DMA_ADDR64 = 1`: 64-bit DMA addresses ([8.dma](../2.rtl/8.dma/README.md#64-bit-addresses)).
2. Build LitePCIe's `software/kernel` and `software/user` with our [`csr.h`](1.sw/litepcie/csr.h) and [`soc.h`](1.sw/litepcie/soc.h) copied in. With `PLUS_DMA_ADDR64 = 1`, set `DMA_ADDR_WIDTH` to 64 in `soc.h`. With 32, the driver asks Linux for buffers below 4 GB, and on such a host it fails with "Failed to allocate dma buffers" unless an overlay gives it 32-bit DMA memory. With 64 it fails the same way until `software/kernel/main.c` calls `dma_set_mask_and_coherent()` instead of `dma_set_mask()`: one line, offered to LitePCIe as [litepcie#273](https://github.com/enjoy-digital/litepcie/pull/273) ([why](../2.rtl/8.dma/README.md#64-bit-addresses)).
3. Load the driver and bind it to our IDs: `insmod litepcie.ko`, then `echo 1397 cc00 > /sys/bus/pci/drivers/litepcie/new_id`.
4. Run `litepcie_util dma_test -t 10`. Pass: `ERRORS` stays 0. Then `litepcie_util dma_rate`: on a CM5 at MPS 256, 176.2 MB/s.
5. Read [the link counters](#link-counters) before and after: they show the line's errors that the DLL's replays hid from `dma_test`.

In simulation, the same steps run in the co-simulation's LitePCIe stage ([8.dma, Simulation](../2.rtl/8.dma/README.md#simulation)).

--------------------
#### End of Document
