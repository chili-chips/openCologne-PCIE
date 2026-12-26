# LiteX Integration

The plan: our core as LitePCIe for GateMate, so LiteX gets PCIE on GateMate ([#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)). The core already holds LitePCIe's DMA, so LiteX gets no LitePCIe endpoint or DMA of its own: a thin gasket connects the core's DMA streams and BAR0 to the SoC. Part 1, by Hai Luong, is merged ([PR #73](https://github.com/chili-chips/openCologne-PCIE/pull/73)).

- **Done:** LitePCIe's DMA lives in the core (`PLUS_DMA`, [8.dma](../2.rtl/8.dma/README.md)), with its register map. Its Linux driver and tools work unchanged. It has run on a Raspberry Pi CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).
- **Done:** the DMA's data leaves the core: with the driver's loopback 0, the Reader's words go out and the Writer takes its words from outside ([8.dma](../2.rtl/8.dma/README.md#the-users-streams)), as LitePCIe's DMA source and sink.
- **Done:** every `top_pkg` setting is a LiteX option ([`top_pkg_gen.py`](top_pkg_gen.py)), and [`litepcie_gatemate`](../2.rtl/litepcie_gatemate.sv) gives the EP flat ports for Migen's `Instance`.
- **Done:** the gasket, [`litepcie_gatemate.py`](litepcie_gatemate.py): `litepcie_gatemate` in a LiteX SoC, the DMA's streams crossed to `sys`, and the driver's headers.
- **Next** ([#80](https://github.com/chili-chips/openCologne-PCIE/pull/80)): BAR0 to LiteX's bus, then two example SoCs on the ULX5M-M2: host-driven DMA to SDRAM, and eduBOS5 in charge (`PLUS_EDUBOS5 = 1`). The first PHY wrapper ([#60](https://github.com/chili-chips/openCologne-PCIE/pull/60), closed) stacked LitePCIe's endpoint and DMA on the core; this replaces it. We offered it upstream ([litepcie#271](https://github.com/enjoy-digital/litepcie/issues/271)).

## Files

| File | What it is |
|---|---|
| [`litepcie_gatemate.py`](litepcie_gatemate.py) | `LitePCIeGateMate`, the gasket: `litepcie_gatemate` as an `Instance`, its sources and the build's `top_pkg.sv`; the DMA's streams as `source` (host to card) and `sink` (card to host) in `sys`, through clock-crossing FIFOs in block RAM; `cd_pcie`; a `link_status` CSR; `generate_software()`, the driver's `csr.h` and `soc.h` |
| [`top_pkg_gen.py`](top_pkg_gen.py) | each literal `localparam` of [`top_pkg`](../2.rtl/top_pkg.sv) as a `--pcie-<name>` option; writes the build's own `top_pkg.sv` with the values given. `--list` shows them |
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

The SOC is in it, as `pcie_top` has it: with `PLUS_EDUBOS5 = 1`, eduBOS5 and its firmware answer BAR0 below `0x8000`; with 0, `soc_top` is off and `hw_pio` and `msi_doorbell` answer BAR0 in hardware. BAR0's `soc_if` is still tied off here.

#### References:
- [Gowin AroraV integration (tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/gw5apciephy.py)
- [Lattice CertusNX-Pro integration (NOT tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/lfcpnxpciephy.py)

--------------------
#### End of Document