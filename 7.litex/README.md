# LiteX Integration

The plan: our core as LitePCIe for GateMate, so LiteX gets PCIE on GateMate ([#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)). The core already holds LitePCIe's DMA, so LiteX gets no LitePCIe endpoint or DMA of its own: a thin gasket connects the core's DMA streams and BAR0 to the SoC.

- **Done:** LitePCIe's DMA lives in the core (`PLUS_DMA`, [8.dma](../2.rtl/8.dma/README.md)), with its register map. Its Linux driver and tools work unchanged. It has run on a Raspberry Pi CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).
- **Done:** the DMA's data leaves the core: with the driver's loopback 0, the Reader's words go out and the Writer takes its words from outside ([8.dma](../2.rtl/8.dma/README.md#the-users-streams)), as LitePCIe's DMA source and sink.
- **Done:** every `top_pkg` setting is a LiteX option ([`top_pkg_gen.py`](top_pkg_gen.py)), and [`litepcie_gatemate`](../2.rtl/litepcie_gatemate.sv) gives the EP flat ports for Migen's `Instance`.
- **Done:** the gasket, [`litepcie_gatemate.py`](litepcie_gatemate.py): `litepcie_gatemate` in a LiteX SoC, the DMA's streams crossed to `sys`, and the driver's headers.
- **Done:** BAR0 to LiteX's bus ([below](#bar0-to-litexs-bus)): the host's BAR0 requests past BAR0's RAM as a Wishbone master.
- **In progress** ([#80](https://github.com/chili-chips/openCologne-PCIE/pull/80)): Example 1, host DMA to SDRAM on the ULX5M-GS, ULX5M-M2 and ULX5-PCIe-1x ([below](#example-1-host-dma-to-sdram-on-the-ulx5m-m2)).
- **Next:** the SDRAM's setup by the host over BAR0, then Example 2, eduBOS5 in charge (`PLUS_EDUBOS5 = 1`). The first PHY wrapper ([#60](https://github.com/chili-chips/openCologne-PCIE/pull/60), closed) stacked LitePCIe's endpoint and DMA on the core; this replaces it. We offered it upstream ([litepcie#271](https://github.com/enjoy-digital/litepcie/issues/271)).

## Files

| File | What it is |
|---|---|
| [`litepcie_gatemate.py`](litepcie_gatemate.py) | `LitePCIeGateMate`, the gasket: `litepcie_gatemate` as an `Instance`, its sources and the build's `top_pkg.sv`; the DMA's streams as `source` (host to card) and `sink` (card to host) in `sys`, through clock-crossing FIFOs in block RAM; BAR0 as a Wishbone master, `bar0_bus` (`SocIfToWishbone`); `cd_pcie`; a `link_status` CSR; `generate_software()`, the driver's `csr.h` and `soc.h` |
| [`top_pkg_gen.py`](top_pkg_gen.py) | each literal `localparam` of [`top_pkg`](../2.rtl/top_pkg.sv) as a `--pcie-<name>` option; writes the build's own `top_pkg.sv` with the values given. `--list` shows them |
| [`pcie_dma_sdram.py`](pcie_dma_sdram.py) | Example 1: a LiteX SoC with no CPU, on the ULX5M-GS, ULX5M-M2 or ULX5-PCIe-1x: the DMA's data through the SDRAM (`LiteDRAMFIFO`), BAR0 to the CSRs |
| [`platforms/`](platforms) | one LiteX platform file a board, as in litex-boards: its pins and SDRAM module |
| [`../2.rtl/litepcie_gatemate.sv`](../2.rtl/litepcie_gatemate.sv) | `phy_top` and `pcie_top`, as `top` has them, with flat ports: clocks and resets, `fw_pass`, the DMA's streams `dma_src` and `dma_snk` |
| [`../2.rtl/litepcie_gatemate.filelist`](../2.rtl/litepcie_gatemate.filelist) | its sources, in compile order; the SerDes model's `synth.filelist` comes after it, as for `top` |

## `top_pkg` settings

```
python3 7.litex/top_pkg_gen.py --list
python3 7.litex/top_pkg_gen.py --out-dir build/top_pkg --pcie-plus-dma 1
```

The build compiles the written `top_pkg.sv` in place of the repository's. A changed line ends in `// set by LiteX, top_pkg.sv: <old value>`. The derived settings (`PLUS_BAR0_PIO`, `BAR2_PF`, `DMA_ADDR_W`) follow in the RTL and are not options. A value too wide for its type, or a setting `top_pkg` does not have, stops the script.

## The gasket

```python
from litepcie_gatemate import LitePCIeGateMate

self.pcie = LitePCIeGateMate(platform, platform.request("pcie_x1"), self.crg.clk_brd,
    settings = {"PLUS_DMA": 1})            # top_pkg settings; the rest as in top_pkg
# self.pcie.source: the Reader's data, host -> card (sys)
# self.pcie.sink:   the Writer's data, card -> host (sys)
self.pcie.generate_software("build/software/litepcie")   # csr.h, soc.h for LitePCIe's driver
```

The streams carry data only while the driver's loopback is 0 (`litepcie_util -e dma_test`, `dma_rate`). They are 64-bit words in host byte order, with no packet framing. `clk_brd` is the board oscillator's pad signal, which the CRG's PLL may take too.

The chip has one `CC_USR_RSTN`, and `clk_rst_gen` in `pcie_top` uses it: a CRG beside the gasket must not add another (nextpnr crashes with an `entry == nullptr` assertion).

## `litepcie_gatemate`

| Port | Dir | What it is |
|---|---|---|
| `clk_brd`, `perst_n` | in | the board oscillator, PERST# |
| `clkreq_n` | out | CLKREQ#, held low |
| `pcie_clk`, `pcie_rst_n` | out | PCLK (31.25 MHz at Gen1) and the core's reset: hold the LiteX side in reset with it, as PCLK runs only once the SerDes PLL is up |
| `dll_up`, `fw_pass` | out | for LEDs: the data link is up; PASS, the firmware's or, without the CPU, `msi_doorbell`'s |
| `dma_src_vld`, `dma_src_rdy`, `dma_src_dat[63:0]` | out, in, out | the DMA Reader's data, in `pcie_clk` |
| `dma_snk_vld`, `dma_snk_rdy`, `dma_snk_dat[63:0]` | in, out, in | the DMA Writer's data, in `pcie_clk` |
| `bar0_vld`, `bar0_rdy`, `bar0_addr[29:0]`, `bar0_we[3:0]`, `bar0_wdat[31:0]`, `bar0_rdat[31:0]` | out, in, out, out, out, in | BAR0's `soc_if` (`BAR0_SOC_IF = 1`), in `pcie_clk`: a DW a request, held until `bar0_rdy`; `we` 0 is a read |

The SOC is in it, as `pcie_top` has it: with `PLUS_EDUBOS5 = 1`, eduBOS5 and its firmware answer BAR0 below `0x8000`; with 0, `soc_top` is off and `hw_pio` and `msi_doorbell` answer BAR0 in hardware.

## BAR0 to LiteX's bus

With `with_bar0_bus=True`, the gasket sets `BAR0_SOC_IF = 1`: BAR0's `hw_pio` keeps its RAM at the start of the window and sends the rest out on `soc_if`, which `SocIfToWishbone` makes a Wishbone master (`bar0_bus`, 32-bit, word addressed) in the gasket's `cd`. It needs BAR0's `hw_pio`, so no CPU (`PLUS_EDUBOS5 = 0`).

```python
self.pcie = LitePCIeGateMate(platform, platform.request("pcie_x1"), self.crg.clk_brd,
    settings      = {"PLUS_DMA": 1},
    with_bar0_bus = True,
    bar0_base     = 0x1000_0000)           # where BAR0 offset 0x1000 lands on the bus
self.bus.add_master(name="pcie_bar0", master=self.pcie.bar0_bus)
```

| BAR0 offset | What answers |
|---|---|
| `0x0000`-`0x0FFF` | `hw_pio`'s RAM (`BAR0_RAM_KB` 4), the MSI doorbell at `0x0F80` |
| `0x1000`-`0x7FFF` | LiteX: `bar0_base` + (offset - `0x1000`) |
| `0x8000`-`0xFFFF` | LitePCIe's DMA registers (`PLUS_DMA`); without the DMA, LiteX up to `0xFFFF` |

- **A DW a request.** Each of the host's DWs is a Wishbone access, one at a time, and a MemRd waits for each: a control path for registers and setup, such as the SDRAM's, not for data (the DMA's streams are).
- **Byte enables** become `sel`; a DW with none is not sent. Data is in the host's byte order, as LiteX's.
- **Every request is answered.** An `err` ends it, a read giving `0xFFFFFFFF`, as a failed PCIe read does. An address with no slave is ended by the SoC's bus timeout: keep it (`bus_timeout`, `--bus-timeout`) well under the host's Completion Timeout (50 us to 50 ms), as `hw_pio` waits for the answer and the BAR stalls meanwhile.
- **Clocks.** `soc_if` runs on PCLK; `wishbone.ClockDomainCrossing` takes it to `cd` (a wire when `cd` is `"pcie"`).
- **`bar0_base`** need not be aligned: the gasket adds it.

## Example 1: host DMA to SDRAM on the ULX5M-M2

[`pcie_dma_sdram.py`](pcie_dma_sdram.py): a LiteX SoC with no CPU. The DMA Reader's words go into the card's SDRAM and come back out to the DMA Writer, so LitePCIe's external-loopback test runs through it. BAR0 reaches LiteX's CSRs (`with_bar0_bus`, `bar0_base` the CSR region), so the host can set the SDRAM up.

```
host → DMA Reader → pcie.source → LiteDRAMFIFO (SDRAM, 8 MB ring) → pcie.sink → DMA Writer → host
```

- **CRG** as litex-boards' `intergalaktik_ulx5m_gs.py`: `sys` (31.25 MHz) and `sys_ps` (90° later) from the 25 MHz board clock, the SDRAM's clock from `sys_ps` through a `DDROutput`. Without its `CC_USR_RSTN`: the gasket has the chip's one.
- **SDRAM:** 64 MB, 16 bits wide, on all three boards; `GENSDRPHY`, LiteDRAM's `IS42S16320`. Pins from the boards' KiCad files.
- **Boards** (`--board`), each a file in [`platforms/`](platforms). A new one is a file there and a line in the script's `BOARDS`:

  | `--board` | Board | PERST#, CLKREQ# | LED0 (link up), LED1 (PASS) | SDRAM |
  |---|---|---|---|---|
  | `gs` | ULX5M-GS | BTN1 `IO_EA_B4`, LED7 `IO_SB_A3`: neither is routed. See "Board setup" in [`top.GS.ccf`](../4.build/hw_build/top.GS.ccf) | `IO_SB_A0`, `IO_SB_B0` | IS42VM16320E |
  | `m2` (default) | ULX5M-M2 | `IO_SA_A1`, `IO_SA_B3` | `IO_EB_A7`, `IO_EB_B6` | IS42S16320D |
  | `pcie` | ULX5-PCIe-1x | `IO_SB_A1`, `IO_SB_B3` | `IO_EB_A7`, `IO_EB_B6` | IS42VM16320E |

- **The SDRAM FIFO** has no bypass: every word goes through the SDRAM. Its ports are 64-bit; the crossbar converts to the SDRAM's 16 bits. A full FIFO holds the Reader: nothing is lost.
- **Rate:** the SDRAM's one 16-bit bus at 31.25 MHz peaks at 62.5 MB/s, shared by the FIFO's writes and reads, so under 31 MB/s (0.25 Gbps) each way. The DMA does ~225 MB/s: the SDRAM caps this example.
- **Size:** no L2 cache (`l2_cache_size` 0: it serves a CPU, and there is none) and 2-word buffers around the SDRAM FIFO. GateMate has no LUT RAM, so small FIFOs become flip-flops and muxes. The LiteX side alone, our core a black box, after Yosys:

  | LiteX side | LUTs | MX2 + MX4 | Flip-flops | 20K / 40K RAMs |
  |---|---|---|---|---|
  | 8 KB L2 cache, 16-word buffers | 3,025 | 5,752 | 16,661 | 17 / 3 |
  | no L2 cache, 16-word buffers | 2,190 | 2,078 | 6,146 | 1 / 3 |
  | no L2 cache, 2-word buffers | 2,083 | 1,564 | 4,336 | 1 / 3 |
  | the same, 2 bank machines (now) | 1,830 | 1,443 | 3,893 | 1 / 3 |

  With the cache and the 16-word buffers, the whole design took 47,938 `CPE_LT`, 117% of the CCGM1A1.
- **Timing:** `sys` and PCLK both need 31.25 MHz. The build stops when one misses it (`--timing-allow-fail` writes the bitstream anyway). It uses the static placer, as `run-pnr.sh`; `--seed` tries another placement.

  LiteDRAM has 2 bank machines for the SDRAM's 4 banks (`--bank-machines`): a shorter command arbitration, but fewer rows open at once, which may cost some rate (not measured). After routing, on the ULX5-PCIe-1x, `speed` mode:

  | Bank machines | `sys`, seeds 1 / 2 / 3 | PCLK, seeds 1 / 2 / 3 |
  |---|---|---|
  | 4 | 34.62 / 31.08 (fails) / 34.23 MHz | 32.51 / 37.75 / 36.00 MHz |
  | 2 (default) | 40.97 / 42.41 / 44.07 MHz | 33.07 / 33.60 / 35.93 MHz |

- **Core voltage:** `--speed-mode speed` (default) is for VDD 1.1 V, `economy` 1.0 V, `lowpower` 0.9 V. It sets both nextpnr's delays and the PLL's mode, and must match the board ([4.build](../4.build/README.md#core-voltage)).

Run from the repo root (LiteX master, with LiteDRAM; the firmware built once in `4.build/sw_build`):

```bash
python3 7.litex/pcie_dma_sdram.py build/m2            # Verilog only
python3 7.litex/pcie_dma_sdram.py build/m2 --build    # + Yosys, nextpnr, bitstream
python3 7.litex/pcie_dma_sdram.py build/m2 --load     # load it (openFPGALoader, --cable, default dirtyJtag)
python3 7.litex/pcie_dma_sdram.py build/pcie --board pcie --build   # the ULX5-PCIe-1x slot card
```

`build/m2/software/litepcie` gets `csr.h` and `soc.h` for LitePCIe's driver and `litepcie_util`. On the host, with the card in its slot:

```bash
./litepcie_util info              # BAR0: the core's identifier
./litepcie_util -t 10 dma_test    # the DMA's own loopback: PCIe and the DMA, not the SDRAM
./litepcie_util -t 10 dma_rate rw # both ways through the SDRAM's FIFO: its rate, data not checked
```

`dma_rate r` alone stops once the 8 MB ring is full, and `dma_rate w` alone gets only what the ring holds: use `rw`.

**Not done yet: the SDRAM's setup.** With no CPU, the host must run LiteDRAM's init sequence over BAR0 first, before any DMA through the SDRAM. Until then the SDRAM does not keep the data, so `./litepcie_util -e dma_test`, which checks it, fails. `dma_rate rw` does not need it: LiteDRAM's DFII starts under the controller's control, not software's, so the FIFO moves words from reset on. The IS42VM16320E is a mobile SDRAM: its init must also load the extended mode register, which LiteDRAM's SDR sequence does not.

#### References:
- [Gowin AroraV integration (tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/gw5apciephy.py)
- [Lattice CertusNX-Pro integration (NOT tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/lfcpnxpciephy.py)

--------------------
#### End of Document
