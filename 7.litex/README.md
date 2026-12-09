# LiteX Integration

openCologne-PCIE as a **LitePCIe PHY** ([#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)): LiteX gets a PCIe Gen1 x1 EndPoint on GateMate, and LitePCIe's endpoint, DMA, MSI and Linux driver run on top of our soft MAC/DLL/TL.

```
 host ── M.2 ── CC_SERDES ── phy_top ── pcie_core (MAC, DLL, TL) ──┐  pcie_litex_top.sv (SV, flat ports)
                                                                   │  64-bit AXI-Stream + cfg, PCLK 31.25 MHz
                                    GateMatePCIEPHY (Python) ◄─────┘  CDC to sys
                                    LitePCIe endpoint + 1 DMA + MSI + BAR0 -> LiteX CSRs (sys, 30 MHz)
```

| File | What it is |
|---|---|
| [`../2.rtl/pcie_litex_top.sv`](../2.rtl/pcie_litex_top.sv) | `phy_top` + `clk_rst_gen` + `pcie_core`, no SOC, flat ports for Migen's `Instance` |
| [`../2.rtl/pcie_litex_top.filelist`](../2.rtl/pcie_litex_top.filelist) | its sources, in compile order |
| `../2.rtl/top_pkg.sv` | with `-D PCIE_LITEX`: `PLUS_DMA = 0`, `PLUS_BAR2_BURSTPIO = 0` (LitePCIe brings its own DMA) |
| [`gatemate_pciephy.py`](gatemate_pciephy.py) | `GateMatePCIEPHY`, modeled on LitePCIe's 64-bit `S7PCIEPHY`; adds the SV sources itself |
| [`ulx5m_m2_pcie.py`](ulx5m_m2_pcie.py) | platform (pins from `top.M2.ccf`) and SoC: no CPU, the host drives it over PCIe |

**Status:** builds and meets timing (2026-12-07: `pcie_clk` 37.6 MHz against 31.25, `sys_clk` 31.3 MHz, run at 30). Not yet run on hardware.

## Tools

| Tool | Version | Notes |
|---|---|---|
| LiteX, LitePCIe, Migen | master, via `litex_setup.py` | |
| OSS CAD Suite | 2026-11-26 or later | Yosys with the slang plugin; its nextpnr must be `0.11.1-144` (`2b23279`) or later |
| `gmpack` | prjpeppercorn `libgm` | if not in your OSS CAD Suite: [4.build](../4.build/README.md#nextpnr-built-from-master) |
| RISC-V GCC, Meson, Ninja | any | LiteX checks for them even without a CPU |

```sh
# LiteX (once). Run builds from outside ~/litex: its repo folder shadows the Python package.
mkdir -p ~/litex && cd ~/litex
wget https://raw.githubusercontent.com/enjoy-digital/litex/master/litex_setup.py
python3 litex_setup.py --init --install --user --config=standard
sudo apt install gcc-riscv64-unknown-elf
pip3 install --user meson ninja

# OSS CAD Suite: unpack to ~/opt/oss-cad-suite, then in ~/.bashrc (do not source its 'environment'):
export PATH=$HOME/opt/oss-cad-suite/bin:$HOME/.local/bin:$PATH

which yosys nextpnr-himbaechel gmpack    # all three found
nextpnr-himbaechel --version             # 0.11.1-144 or later
```

## Build

```sh
git clone https://github.com/chili-chips/openCologne-PCIE && cd openCologne-PCIE
git submodule update --init 2.rtl/1.phy/2.openSERDES_BFM     # the CC_SERDES wrapper
cd 7.litex
python3 ulx5m_m2_pcie.py --build --driver 2>&1 | tee build.log
grep 'Max frequency' build.log           # both PASS: pcie_clk >= 31.25, sys_clk >= 30 MHz
```

Out: `build/ulx5m_m2_pcie/gateware/ulx5m_m2_pcie.bit`, and the driver with this SoC's `csr.h` in `build/ulx5m_m2_pcie/driver`.

- LiteX passes `--timing-allow-fail` to nextpnr: a bitstream comes out even if timing fails. Always check `Max frequency`.
- A seed can miss timing or fail to route: rebuild with `--nextpnr-seed 2` (3, ...).
- Options: `--sys-clk-freq`, `--pcie-ndmas`, `--dma-buffering-depth`, `--max-pending-requests`, `--rtl-dir` (default `../2.rtl`).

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
./litepcie_util dma_test
```

## GateMate notes

- **One `CC_USR_RSTN`** on the chip, used by `clk_rst_gen`: LiteX's CRG must not instantiate another (nextpnr aborts in packing, `entry == nullptr`).
- **No LUT RAM:** a LiteX FIFO with an asynchronous read becomes flip-flops. `dma_table_buffered=True` moves LitePCIe's descriptor tables to block RAM; without it the design was 180% of CPE_LT. `max_pending_requests=4`: each one has a 64 x 191-bit completion buffer (~5 RAM_HALF).
- **Static placer:** nextpnr's default placer (HeAP) does not converge here; the script adds `--placer static`, as `run-pnr.sh`.
- **LTSSM** is not exported yet: the `ltssm` field of `pcie_phy_link_status` reads 0.

#### References:
- [LitePCIe S7PCIEPHY](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/s7pciephy.py): the template for `GateMatePCIEPHY`
- [Gowin AroraV integration (tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/gw5apciephy.py)
- [Lattice CertusNX-Pro integration (NOT tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/lfcpnxpciephy.py)

--------------------
#### End of Document

