# LiteX Integration

openCologne-PCIE as a **LitePCIe PHY** ([#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)): LiteX gets a PCIe Gen1 x1 EndPoint on GateMate. LitePCIe's endpoint, DMA, MSI and Linux driver run on top of our soft MAC, DLL and TL.

```
 host ── M.2 ── CC_SERDES ── phy_top ── pcie_core (MAC, DLL, TL) ──┬── hw_pio, BAR2 (Burst PIO)
                                                                   └── trn_bridge ──┐  pcie_litex_top.sv: flat ports
                                                                                    │  64-bit AXI-Stream + cfg, pcie_clk
                                    GateMatePCIEPHY (Python) ◄──────────────────────┘  CDC to sys
                                    LitePCIe endpoint + DMA + MSI, BAR0 -> LiteX CSRs (sys)
```

| File | What it is |
|---|---|
| [`../2.rtl/pcie_litex_top.sv`](../2.rtl/pcie_litex_top.sv) | `phy_top` + `clk_rst_gen` + `pcie_core`, no SOC, flat ports for Migen's `Instance` |
| [`../2.rtl/pcie_litex_top.filelist`](../2.rtl/pcie_litex_top.filelist) | its sources, in compile order |
| `../2.rtl/top_pkg.sv` | with `-D PCIE_LITEX`: `PLUS_EDUBOS5 = 1` (BAR0 and the Completions go to `trn_bridge`, no `soc_top`), `PLUS_BAR2_BURSTPIO = 1` |
| [`gatemate_pciephy.py`](gatemate_pciephy.py) | `GateMatePCIEPHY`, modeled on LitePCIe's 64-bit `S7PCIEPHY`; adds the SV sources itself |
| [`ulx5m_m2_pcie.py`](ulx5m_m2_pcie.py) | the ULX5M-M2 platform (pins from `top.M2.ccf`) and the SoC: no CPU, the host drives it over PCIe |

## Results

`python3 ulx5m_m2_pcie.py --build --driver --seed 1 --sys-clk-freq 30e6`.

| nextpnr | Used | Of | |
|---|---:|---:|---:|
| CPE_LT | 24575 | 40960 | 59% |
| CPE_FF | 7517 | 40960 | 18% |
| RAM_HALF | 60 | 64 | 93% |
| SERDES | 1 | 1 | 100% |

| Clock | Fmax | Target |
|---|---:|---:|
| PCLK (`gatematepciephy_pcie_clk`) | 32.34 MHz | 31.25 MHz |
| `sys_clk` | 30.55 MHz | 30 MHz |
| `clk_aon` | 608.64 MHz | 25 MHz |

## The three levels (#39)

| Level | Here | Host sees |
|---|---|---|
| 1. RISC-V facilitated Singular PIO | not in this build: `soc_top` (eduBOS5) is not instantiated, so BAR0 goes to LitePCIe | BAR0: the LiteX CSRs |
| 2. Hardware Burst PIO | `hw_pio` in `pcie_core`, `PLUS_BAR2_BURSTPIO = 1` under `PCIE_LITEX` | BAR2: 64 KB block RAM, 64-bit prefetchable; served in the core, never reaches LitePCIe |
| 3. DMA | LitePCIe's `LitePCIeDMA` (`add_pcie(ndmas=1)`); the core's own `PLUS_DMA` stays 0 | its registers in BAR0, `litepcie_util dma_test` |

## Clocks and resets

| Domain | Source | Frequency | Reset |
|---|---|---|---|
| `clk_aon` | the board's `clk_brd`, IO_SB_A8 | 25 MHz | none: always on |
| `pcie` (PCLK) | the CC_SERDES PLL, out of `pcie_litex_top` | 31.25 MHz at Gen1 | `pcie_rst_n` = `core_rst_n`: low while the data link is down, released one PCLK after `dll_up` |
| `sys` | `GateMatePLL` from `clk_brd` | `--sys-clk-freq`, 30 MHz | held while the PLL is not locked |

- `clk_brd` feeds both the core's `clk_rst_gen` (`clk_aon`) and the LiteX PLL.
- PERST# goes to `clk_rst_gen`, which uses the chip's only `CC_USR_RSTN`: the LiteX CRG must not instantiate another (nextpnr aborts in packing, `entry == nullptr`).
- `GateMatePCIEPHY` crosses `pcie` and `sys` with LitePCIe's `PHYTXDatapath` and `PHYRXDatapath` (async FIFOs) and a stream CDC for MSI. The cfg values are quasi-static and are resynced with `MultiReg`. `add_pcie` sets the false paths between the two domains.

## Using GateMatePCIEPHY in another SoC

```python
import sys; sys.path.insert(0, "<openCologne-PCIE>/7.litex")
from gatemate_pciephy import GateMatePCIEPHY

self.pcie_phy = GateMatePCIEPHY(platform, platform.request("pcie_x1"),  # rst_n (PERST#), clkreq_n
    rtl_dir = "<openCologne-PCIE>/2.rtl",
    clk_aon = clk_25mhz,    # an always-on board clock, no PLL in front: the core's clk_rst_gen runs on it
)
self.add_pcie(phy=self.pcie_phy, ndmas=1, address_width=32,
    dma_table_buffered   = True,  # GateMate has no LUT RAM: descriptor tables in block RAM
    max_pending_requests = 4)
```

- The platform must be a `CologneChipPlatform` with the `peppercorn` toolchain. The PHY sets `yosys_use_slang` and the defines `SYNTHESIS` and `PCIE_LITEX` itself.
- The SerDes pins and REFCLK are dedicated pins: they need no constraint. `pcie_x1` needs only `rst_n` and `clkreq_n`.
- Do not instantiate `CC_USR_RSTN` in the CRG.
- `data_width` is 64 only, `endianness = "big"`, `qword_aligned = False`, one lane.
- `dll_up` is a signal of the PHY, for an LED or a status CSR.

## Build

```sh
git clone --recursive https://github.com/chili-chips/openCologne-PCIE && cd openCologne-PCIE/7.litex
python3 ulx5m_m2_pcie.py --build --driver 2>&1 | tee build.log
grep -A12 'Device utilisation' build.log
grep 'Max frequency' build.log
```

Out: `build/ulx5m_m2_pcie/gateware/ulx5m_m2_pcie.bit`, and the driver with this SoC's `csr.h` in `build/ulx5m_m2_pcie/driver`.

- A seed can miss timing or fail to route: rebuild with `--seed 2` (3, ...). LiteX's own `--nextpnr-seed` is not offered by the GateMate toolchain.
- Options: `--sys-clk-freq` (default 30e6), `--seed` (nextpnr seed, default 1), `--pcie-ndmas`, `--dma-buffering-depth`, `--max-pending-requests`, `--rtl-dir` (default `../2.rtl`).
- CI lints `pcie_litex_top` with `-D PCIE_LITEX`: `VIEW=litex bash 4.build/hw_build/run-lint.sh tags verilator yosys ram slang`.

## Load and test

```sh
openFPGALoader -c <your cable> build/ulx5m_m2_pcie/gateware/ulx5m_m2_pcie.bit   # or --load (dirtyJtag)
```
LED0 is the data link (DL_Active), LED1 blinks while `sys` runs. Then, on the host (reboot or rescan the bus after loading):

```sh
lspci -d 1397: -vv
cd build/ulx5m_m2_pcie/driver/kernel && make && sudo ./init.sh
echo 1397 cc00 | sudo tee /sys/bus/pci/drivers/litepcie/new_id   # our IDs are not in the driver's table
cd ../user && make
./litepcie_util info
./litepcie_util scratch_test
./litepcie_util -t 10 dma_test
```

#### References:
- [LitePCIe S7PCIEPHY](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/s7pciephy.py): the template for `GateMatePCIEPHY`
- [Gowin AroraV integration (tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/gw5apciephy.py)
- [Lattice CertusNX-Pro integration (NOT tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/lfcpnxpciephy.py)

--------------------
#### End of Document
