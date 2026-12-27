# LiteX Integration

The plan: our core as LitePCIe for GateMate, so LiteX gets PCIE on GateMate ([#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)). The core already holds LitePCIe's DMA, so LiteX gets no LitePCIe endpoint or DMA of its own: a thin gasket connects the core's DMA streams and BAR0 to the SoC.

- **Done:** LitePCIe's DMA lives in the core (`PLUS_DMA`, [8.dma](../2.rtl/8.dma/README.md)), with its register map. Its Linux driver and tools work unchanged. It has run on a Raspberry Pi CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).
- **Done:** the DMA's data leaves the core: with the driver's loopback 0, the Reader's words go out and the Writer takes its words from outside ([8.dma](../2.rtl/8.dma/README.md#the-users-streams)), as LitePCIe's DMA source and sink.
- **Done:** every `top_pkg` setting is a LiteX option ([`top_pkg_gen.py`](top_pkg_gen.py)), and [`litepcie_gatemate`](../2.rtl/litepcie_gatemate.sv) gives the EP flat ports for Migen's `Instance`.
- **Done:** the gasket, [`litepcie_gatemate.py`](litepcie_gatemate.py): `litepcie_gatemate` in a LiteX SoC, the DMA's streams crossed to `sys`, and the driver's headers.
- **Done:** BAR0 to LiteX's bus ([below](#bar0-to-litexs-bus)): the host's BAR0 requests past BAR0's RAM as a Wishbone master.
- **In progress:** Example 1, host DMA to SDRAM on the ULX5M-M2 and ULX5-PCIe-1x ([below](#example-1-host-dma-to-sdram-on-the-ulx5m-m2)).
- **Next:** the SDRAM's setup by the host over BAR0, then Example 2, eduBOS5 in charge (`PLUS_EDUBOS5 = 1`). The first PHY wrapper ([#60](https://github.com/chili-chips/openCologne-PCIE/pull/60), closed) stacked LitePCIe's endpoint and DMA on the core; this replaces it. We offered it upstream ([litepcie#271](https://github.com/enjoy-digital/litepcie/issues/271)).

## Files

| File | What it is |
|---|---|
| [`litepcie_gatemate.py`](litepcie_gatemate.py) | `LitePCIeGateMate`, the gasket: `litepcie_gatemate` as an `Instance`, its sources and the build's `top_pkg.sv`; the DMA's streams as `source` (host to card) and `sink` (card to host) in `sys`, through clock-crossing FIFOs in block RAM; BAR0 as a Wishbone master, `bar0_bus` (`SocIfToWishbone`); `cd_pcie`; a `link_status` CSR; `generate_software()`, the driver's `csr.h` and `soc.h` |
| [`top_pkg_gen.py`](top_pkg_gen.py) | each literal `localparam` of [`top_pkg`](../2.rtl/top_pkg.sv) as a `--pcie-<name>` option; writes the build's own `top_pkg.sv` with the values given. `--list` shows them |
| [`ulx5m_m2_dma_sdram.py`](ulx5m_m2_dma_sdram.py) | Example 1: a LiteX SoC on the ULX5M-M2 or the ULX5-PCIe-1x, no CPU: the DMA's data through the SDRAM (`LiteDRAMFIFO`), BAR0 to the CSRs |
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

[`ulx5m_m2_dma_sdram.py`](ulx5m_m2_dma_sdram.py): a LiteX SoC with no CPU. The DMA Reader's words go into the card's SDRAM and come back out to the DMA Writer, so LitePCIe's external-loopback test runs through it. BAR0 reaches LiteX's CSRs (`with_bar0_bus`, `bar0_base` the CSR region), so the host can set the SDRAM up.

```
host → DMA Reader → pcie.source → LiteDRAMFIFO (SDRAM, 8 MB ring) → pcie.sink → DMA Writer → host
```

- **CRG** as litex-boards' `intergalaktik_ulx5m_gs.py`: `sys` (30 MHz) and `sys_ps` (90° later) from the 25 MHz board clock, the SDRAM's clock from `sys_ps` through a `DDROutput`. Without its `CC_USR_RSTN`: the gasket has the chip's one.
- **SDRAM:** 64 MB, 16 bits wide: IS42S16320D on the ULX5M-M2, IS42VM16320E on the ULX5-PCIe-1x; `GENSDRPHY`, LiteDRAM's `IS42S16320`. The pins are the same on both cards, from their KiCad boards ([ulx5m-m2](https://github.com/intergalaktik/ulx5m-m2), [ulx5-PCIe-1x](https://github.com/intergalaktik/ulx5-PCIe-1x)). The ULX5M-GS has others.
- **Boards:** `--board m2` (default) or `--board pcie`, the ULX5-PCIe-1x slot card. Only PERST# and CLKREQ# differ: `IO_SA_A1` and `IO_SA_B3` ([`top.M2.ccf`](../4.build/hw_build/top.M2.ccf)), or `IO_SB_A1` and `IO_SB_B3` ([`top.PCIE.ccf`](../4.build/hw_build/top.PCIE.ccf)). LED0 (`IO_EB_A7`) is the data link up, LED1 (`IO_EB_B6`) PASS.
- **The SDRAM FIFO** has no bypass: every word goes through the SDRAM. Its ports are 64-bit; the crossbar converts to the SDRAM's 16 bits. A full FIFO holds the Reader: nothing is lost.
- **Rate:** the SDRAM's one 16-bit bus at 30 MHz peaks at 60 MB/s, shared by the FIFO's writes and reads, so under 30 MB/s (0.24 Gbps) each way. The DMA does ~225 MB/s: the SDRAM caps this example.

Run from the repo root (LiteX master, with LiteDRAM; the firmware built once in `4.build/sw_build`):

```bash
python3 7.litex/ulx5m_m2_dma_sdram.py build/m2            # Verilog only
python3 7.litex/ulx5m_m2_dma_sdram.py build/m2 --build    # + Yosys, nextpnr, bitstream
python3 7.litex/ulx5m_m2_dma_sdram.py build/m2 --load     # load it (openFPGALoader, --cable, default dirtyJtag)
python3 7.litex/ulx5m_m2_dma_sdram.py build/pcie --board pcie --build   # the ULX5-PCIe-1x slot card
```

`build/m2/software/litepcie` gets `csr.h` and `soc.h` for LitePCIe's driver and `litepcie_util`. On the host, with the card in its slot:

```bash
./litepcie_util info              # BAR0: the core's identifier
./litepcie_util -t 10 dma_test    # the DMA's own loopback: PCIe and the DMA, not the SDRAM
./litepcie_util -t 10 dma_rate rw # both ways through the SDRAM's FIFO: its rate, data not checked
```

`dma_rate r` alone stops once the 8 MB ring is full, and `dma_rate w` alone gets only what the ring holds: use `rw`.

**Not done yet: the SDRAM's setup.** With no CPU, the host must run LiteDRAM's init sequence over BAR0 first. Until then the SDRAM does not keep the data, so `./litepcie_util -e dma_test`, which checks it, fails.

#### References:
- [Gowin AroraV integration (tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/gw5apciephy.py)
- [Lattice CertusNX-Pro integration (NOT tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/lfcpnxpciephy.py)

--------------------
#### End of Document