# Lab Test

Tests of our EndPoint on a board, from the Linux host it is plugged into (a Raspberry Pi CM5, a PC). The simulation counterpart is [5.sim](../5.sim/README.md).

| File | What it does |
|---|---|
| [`1.sw/host/ep-link-test.c`](1.sw/host/ep-link-test.c) | the link and data-link test below; `-b 2` runs it in BAR2 |

## ep-link-test

A long run against the EP's BAR0, the firmware's 4 KB PIO memory ([3.sw](../3.sw/README.md)), or with `-b 2` against BAR2 ([Burst PIO](#burst-pio-bar2)), in two phases:

| Phase | Default | What it does |
|---|---|---|
| Idle | 600 s | one 1-DW read of BAR0 a second: the link stays up with no traffic |
| Traffic | 600 s | every 5 s: a burst of 20,000 posted 1-DW writes to BAR0, timed (MB/s) and read back; then a write of a known value and 500 single reads of it, 20 µs apart, each timed (latency) and checked |

Every second, in both phases, it reads the root port's AER status (receiver error, bad TLP, bad DLLP, replay rollover, replay timeout, uncorrectable) and clears it (RW1C), and the root port's Link Status: a retrain or a link drop. Our EP has no AER, so the root port is where the host sees errors.

It ends with one report line per phase: the seconds with each AER flag set, retrains and link-down seconds; for traffic, the burst rate (min / mean / max), the read latency (min / mean / max) and the mismatches. It exits 0 when the link held and every read came back right.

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
| `-b BAR` | 0 | 0: the firmware's PIO (BAR0); 2: Burst PIO in hardware (BAR2, its first 4 KB) |
| `-i S`, `-t S` | 600, 600 | idle and traffic phase, seconds |
| `-n N` | 20000 | posted writes in a burst |
| `-m N`, `-g US` | 500, 20 | reads after a burst, and the gap between them |

### What to compare with

- **Write rate:** 1-DW writes at Gen1 x1 carry 4 bytes in 24 symbols, so the line limit is 41.7 MB/s. The RC model's tester measures the same in simulation (`5.sim`, `make BURST=2400`; the `===> Probe: posted burst` line). A rate far below the limit points at the EP's credits or its receive buffer ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)).
- **Read latency:** the host's view, from the MRd to the CplD; the RC model prints its own (`===> Probe: read`).
- **AER:** any replay timeout or rollover means the EP's TLPs needed a replay; any bad TLP or DLLP means the line or our framing ([#27](https://github.com/chili-chips/openCologne-PCIE/issues/27) adds the EP's own counters).

## Burst PIO (BAR2)

BAR2 is 64 KB of block RAM that the EP answers in hardware, with no CPU in the path ([how it works](../2.rtl/README.md#burst-pio-bar2-in-hardware)). The point of it is TLP size: one MemWr or MemRd moves up to 128 bytes, not 4. Which host can show that decides the test.

| Host | What its CPU sends to BAR2 | What the test shows |
|---|---|---|
| openPCIE's Artix-7 RC | 32-DW MemWr and MemRd, built by its firmware | the bursts themselves, both ways, against BAR0's firmware |
| Linux (Raspberry Pi CM5, PC) | 1-DW loads and stores (2-DW for a 64-bit one): BAR2 is not prefetchable, so the kernel maps it uncached | the hardware path: correct data, and how much faster a read comes back than from the firmware |

### With openPCIE's RC

openPCIE's RC firmware already sends bursts: `pcie_burst_test()` writes 32 DW in one MemWr and reads them back in one MemRd, and `pcie_perf_test()` times 1-DW requests against one burst. With `PIO_BURST=1`, `RC-direct` runs both in BAR0, then again in BAR2 ([openPCIE 3.sw](https://github.com/chili-chips/openPCIE/blob/main/3.sw/README.md#3-self-test--debug-codes)).

1. Build our bitstream as usual: BAR2 is on by default (`PLUS_BAR2_BURSTPIO` in [`top_pkg`](../2.rtl/top_pkg.sv)).
2. Build openPCIE's firmware with bursts: `make PIO_BURST=1` in its `4.build/sw_build`, and load it on the Artix-7 board.
3. Plug our card in and power up. BAR0 lands at `0x8000_0000`, BAR2 at `0x8001_0000`.
4. Read the result on the RC board: the PASS LED (`0x0000_FACE`) means every burst came back as written, in both BARs; `0xBAD0_0004` means a burst, or the throughput test, did not.

### With a Linux host

```sh
sudo ./ep-link-test -b 0 -i 60 -t 60    # the firmware's PIO
sudo ./ep-link-test -b 2 -i 60 -t 60    # Burst PIO in hardware: same test
```

Compare the two report lines. The write rate stays near the 1-DW line limit (41.7 MB/s) in both: the host sends 1-DW writes either way. The read latency is where BAR2 shows: the firmware answers a read in software, BAR2 in a few clocks. Bursts from Linux need a prefetchable BAR2 (`resource2_wc`, write-combined stores) for writes, and DMA for reads: the next step, [#39](https://github.com/chili-chips/openCologne-PCIE/issues/39).

### In simulation

- **Block bench:** [`2.rtl/5.tlp/sim/run-pio.sh`](../2.rtl/5.tlp/sim/run-pio.sh), random BAR2 MemWr and MemRd (3-DW and 4-DW headers, Byte Enables, up to 128 DW) against a reference memory.
- **Co-simulation:** the RC model's random mix writes and reads every BAR it finds, BAR2 too, across their first 4 KB ([5.sim](../5.sim/README.md)).

## DMA (LitePCIe)

**Planned: not yet run on a board.** The DMA ([8.dma](../2.rtl/8.dma/README.md)) keeps LitePCIe's register map, so the test is LitePCIe's own: its Linux driver and `litepcie_util dma_test`, unchanged. The data goes host TX buffers → MemRd → our Reader → loopback → our Writer → MemWr → host RX buffers, and `dma_test` checks it.

1. Build our bitstream with `PLUS_DMA = 1` in [`top_pkg`](../2.rtl/top_pkg.sv).
2. Build LitePCIe's `software/kernel` and `software/user` with our [`csr.h`](1.sw/litepcie/csr.h) and [`soc.h`](1.sw/litepcie/soc.h) copied in.
3. Load the driver and bind it to our IDs: `insmod litepcie.ko`, then `echo 1397 cc00 > /sys/bus/pci/drivers/litepcie/new_id`.
4. Run `litepcie_util dma_test -t 10`. Pass: `ERRORS` stays 0.

In simulation, the same steps run in the co-simulation's LitePCIe stage ([8.dma, Simulation](../2.rtl/8.dma/README.md#simulation)).

--------------------
#### End of Document
