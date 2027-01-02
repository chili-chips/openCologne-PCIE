# _openCologne-PCIE_ Build

Three steps, in order, each with its own `Makefile` or scripts:
1. **CSR:** `csr.rdl` → the CSR RTL and the C header (HAL).
2. **Firmware:** C → `firmware.hex`, using that header.
3. **Hardware:** RTL + `firmware.hex` → bitstream.

The tools are Yosys and nextpnr-himbaechel, as with [openXC7](https://github.com/openXC7) on openPCIE. Yosys synthesizes, with `read_slang` for SystemVerilog. nextpnr-himbaechel places and routes, taking pins from a `.ccf` file and timing from an `.sdc` file. `gmpack` writes the bitstream. Unlike openPCIE, there is one CPU (eduBOS5) and one tool flow, with no Vivado option.

## Build environment

Everything runs on Linux or WSL. WaveCrux, a GUI, runs best on Windows.

| Step | Makefile / Directory | Produces |
|---|---|---|
| 1. CSR | [`MakefileCSR`](./MakefileCSR) | `csr_build/generated-files/` - `csr.sv`, `csr_pkg.sv`, `csr.h`, `csr_top.h`, `opencologne_pcie.md`, `html/` |
| 2. SW | [`sw_build`](./sw_build) | `firmware.elf`, `firmware.bin`, `firmware.hex` |
| 3. HW | [`hw_build`](./hw_build):<br>`run-lint.sh`<br>[`lintcrux_build`](./lintcrux_build): `run-lintcrux.sh`<br>`run-format.sh`<br>`run-leq.sh`<br>`run-synth.sh`<br>`run-pnr.sh` | lint, format and equivalence reports, the GateMate netlist (`top.json`); the placed and routed design and the bitstream (`top.bit`), on the ULX5M-M2 card's pins (`top.M2.ccf`, the default; `BOARD=pcie`: the ULX5-PCIe-1x slot card, `top.PCIE.ccf`; `BOARD=gs`: the ULX5M-GS CM4 module, `top.GS.ccf`; `BOARD=evb`: mock pins on the GateMate A1 EVB, `top.EVB.ccf`) |

eduBOS5 is a copy from the [eduBOS5 repo](https://github.com/chili-chips/eduBOS5), in [`2.rtl/7.soc/CPU.eduBOS5`](../2.rtl/7.soc/CPU.eduBOS5).

**Which build.** [`top_pkg`](../2.rtl/top_pkg.sv)'s options pick it. The default is the smallest: no CPU, no BAR2, no DMA (`PLUS_EDUBOS5`, `PLUS_BAR2_BURSTPIO`, `PLUS_DMA` all 0). Set any to 1 for more; `PLUS_DMA_ADDR64` gives the DMA 64-bit addresses. Size and speed: [README](../README.md#build-options-size-and-utilization).

**One source list.** Every HW step, the co-simulation and the block benches read the design from [`2.rtl/top.filelist`](../2.rtl/top.filelist) and its per-layer sub-lists. [`hw_build/filelist.sh`](hw_build/filelist.sh) renders them; [`sources.sh`](hw_build/sources.sh) is the API the scripts call. `SYNTH_LIST=1 bash run-synth.sh` prints what Yosys reads.

**Firmware CI.** [`firmware.yml`](../.github/workflows/firmware.yml) builds the EP firmware with xPack GCC 15.2.0-1 and fails if it differs from the tracked `sw_build/firmware.hex`. So rebuild and commit it with every firmware change. It also builds at `-O0` and `-O2`, and runs the SOC tests ([`run-soc.sh`](../2.rtl/7.soc/sim/run-soc.sh) `tx`, `rx`, `cpl`) at the default `OPT`, `-O2` and `-O0`; each must pass at every level. At `-O0` the firmware does not fit the 8 KB RAM, so it links with a larger one and skips `cpl`.

**CDC lint.** `run-lint.sh checkrtl` runs [checkrtl](https://github.com/chipsalliance/uhdm2rtlil/tree/main/src/plugins/checkrtl), a Yosys plugin, on the chip view of top. It checks clock and reset domain crossings, reset synchronizers, logic on asynchronous resets, gated clocks, unreset registers that steer control (`xctrl`), and the clocks of `top.M2.sdc` (rule `sdc`). Small RTL models of `CC_SERDES` and `CC_FIFO_40K` let it see inside the hard macros; they found one real crossing ([`checkrtl_models`](hw_build/checkrtl_models/README.md)). A data register with no reset that the plugin takes for control carries `(* checkrtl_data *)`.

CI builds the plugin at `CHECKRTL_SHA` ([`lint.yml`](../.github/workflows/lint.yml)). Locally, build it the same way for the Yosys you run, and set `CHECKRTL=<checkrtl.so>` (default: `checkrtl` in Yosys' plugins directory). With no plugin, the phase is skipped. A plugin built for another Yosys crashes it, so rebuild after every Yosys update.

```sh
# checkrtl for the Yosys on PATH, as lint.yml builds it (CHECKRTL_SHA there)
git clone -q --filter=blob:none --no-checkout https://github.com/chipsalliance/uhdm2rtlil.git checkrtl-src
git -C checkrtl-src checkout -q 80c03eb8 -- src/plugins/checkrtl
cd checkrtl-src/src/plugins/checkrtl && mkdir -p obj ~/checkrtl
cmake -DSRC="$PWD/models" -DOUT="$PWD/obj/models_builtin.inc" -P models_embed.cmake
cmake -DYOSYS="$(command -v yosys)" -DOUT="$PWD/obj/yosys_built_for.inc" -P version_guard.cmake
cp -r models ~/checkrtl/checkrtl_models
for f in *.cc checks/*.cc; do g++ $(yosys-config --cxxflags) -O2 -I"$PWD/obj" -c "$f" -o "obj/$(basename "$f" .cc).o"; done
g++ -shared -o ~/checkrtl/checkrtl.so obj/*.o
# then, in 4.build/hw_build: CHECKRTL=~/checkrtl/checkrtl.so bash run-lint.sh checkrtl
```

### Build Structure

<div align="center"><img src="../0.doc/4.build/build-flow2.drawio.png" width="100%" alt="Build flow, step by step: 1 CSR and 2 firmware (only with PLUS_EDUBOS5); 3 checks: lint, CDC, format, LEQ, LintCrux; 4 simulation with openPCIE_BFM, openSERDES_BFM and openPCIE, 4b QEMU with a Linux guest and real drivers; 5 build: Yosys, nextpnr, gmpack; 6 lab: interoperability and performance tests of the ULX5M-M2, ULX5-PCIe-1x and ULX5M-GS cards with an RPi5/CM5, a Linux PC and an Artix-7 Root Complex, direct and through an ASM1184e switch"></div>

## Tool versions

The versions this repo has run with; the other READMEs point here. "Runs" means the step completes here.

| Tool | Version | Used for | Status |
|---|---|---|---|
| PeakRDL | 1.5.0 | CSR RTL, headers, docs (`MakefileCSR`) | generates |
| xPack RISC-V GCC | 15.2.0-1 | firmware (`sw_build`), `-Os -flto` | builds |
| GCC | 15.2 | co-sim C/C++: VProc, pcieVHost, the RC model; `-O0`/`-O2`, UBSan, ASan | builds |
| Yosys | 0.72+25 (main `6655329b`, OSS CAD Suite 2026-12-17; the only Yosys, here and in CI), with `read_slang` | 8b/10b proofs, standalone SerDes test synthesis, `run-synth.sh`, `run-lint.sh`, `run-leq.sh` | runs |
| Verible | v0.0-4302-gc6b29d62 | `run-lint.sh`, `run-format.sh` | runs |
| checkrtl | chipsalliance/uhdm2rtlil `80c03eb8`, built for the OSS CAD Suite 2026-12-17 Yosys | `run-lint.sh checkrtl` (CDC, RDC, resets, clocks) | runs |
| Icarus Verilog | 14.0 (devel, master `02654c759`, 2026-12-26) | DLL-over-PHY simulation, co-sim (`make SIM=icarus run`, also `EP=rtl`). A devel build, because 13 rejects the interface ports of the PIPE, MAC and DLL | runs |
| sv2v | v0.0.13 | Icarus co-sim with `EP=rtl`: turns eduBOS5 into Verilog for Icarus (`run-sanity.sh` rtl-icarus) | runs |
| Verilator | 5.055 (devel, master `v5.054-659-g929d7281`; CI builds the same) | co-sim (`make run`, default), SOC lint; its FST writer needs `liblz4-dev` | runs, checks |
| JanusHDL | 0.40.0 | co-sim (`make SIM=janushdl run`): `EP=model` and `EP=rtl` ([#59](https://github.com/chili-chips/openCologne-PCIE/issues/59)); free, closed source | both pass |
| nextpnr-himbaechel (GateMate) | OSS CAD Suite 2026-12-17 (`nextpnr-0.11.1-186-g276a2f50`) | `run-pnr.sh`. **Needs `55126b2` (2026-11-30) or later** ([why](#nextpnr-built-from-master)) | full build: 36.2 MHz, mean of seeds 1-5 (target 31.25). With the DMA test as well, some seeds stall in "Strict legalising" ([nextpnr#2015](https://github.com/YosysHQ/nextpnr/issues/2015)): take another seed |
| gmpack | OSS CAD Suite 2026-12-17 (or Project Peppercorn `2531c15`, with the nextpnr build) | bitstream (`run-pnr.sh`, after a P&R that meets timing) | runs |
| OSS CAD Suite | 2026-12-17 | Cologne Chip's toolchain package ([UG1002](../0.doc/0.Cologne-Chip/ug1002-GateMate-toolchain.May2026.pdf)): Yosys, nextpnr-himbaechel and gmpack, all the build needs. Its Yosys runs the CI lint (`yosys -m slang`) | runs |
| openFPGALoader | 1.2.0 (the lab: 1.1.1) | loading the bitstream over JTAG ([below](#load-the-bitstream)) | |
| WaveCrux Pro | 2.0.0 | waveforms; PIPE, DLL and serial-line decoding (wcx-pcie 0.3.0), TLP decoding (Pro, and [our plugin](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie-tlp), pcie-tlp 0.1.1), RISC-V (Windows) | runs |
| Python | 3.14 | build scripts, `run-format.sh` | runs |

## nextpnr, built from master

Optional. Our timing needs a nextpnr of 2026-11-30 or later: its router2 rework ([nextpnr#1956](https://github.com/YosysHQ/nextpnr/pull/1956), commit `55126b2`) is worth 3 MHz on the same netlist. OSS CAD Suite 2026-12-17 has it, so you need no build; suites of 2026-11-26 and before do not. To build it yourself:

```sh
# needs cmake, a C++ compiler, Boost, Eigen 3 and Python 3 (Ubuntu: libboost-all-dev libeigen3-dev python3-dev)
D=$PWD/gatemate-pnr                                # the install prefix; then put $D/bin first on PATH
git clone https://github.com/YosysHQ/prjpeppercorn && git -C prjpeppercorn checkout 2531c15
git clone https://github.com/YosysHQ/nextpnr       && git -C nextpnr checkout 2b23279
git -C prjpeppercorn submodule update --init --recursive
git -C nextpnr submodule update --init --recursive

cmake -S nextpnr -B nextpnr/build -DARCH=himbaechel -DHIMBAECHEL_UARCH=gatemate \
  -DHIMBAECHEL_GATEMATE_DEVICES=CCGM1A1 -DHIMBAECHEL_PEPPERCORN_PATH=$PWD/prjpeppercorn \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$D
make -C nextpnr/build -j$(nproc) install
cmake -S prjpeppercorn/libgm -B prjpeppercorn/libgm/build -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$D
make -C prjpeppercorn/libgm/build -j$(nproc) install    # gmpack
```

`run-pnr.sh` takes nextpnr-himbaechel and gmpack from PATH and prints the version it runs. Others: `NEXTPNR=... GMPACK=... bash run-pnr.sh`.

## Core voltage

> [!CAUTION]
> **Set the board's core voltage to match the build.** The GateMate has three performance modes, one per core supply (VDD). nextpnr times the design for the mode that `run-pnr.sh` passes in `SPEED_MODE` (default `speed`, 1.1 V). A board whose core runs lower than the build assumes is slower than the timing report says, so a build that passes timing can still fail on the board. **Measure the board's VDD before you load a bitstream.** This design needs the `speed` build and 1.1 V on the board.

| `SPEED_MODE` | VDD, VDD_PLL | CC_PLL DCO |
|---|---|---|
| `lowpower` | 0.9 V ± 50 mV | 500-1000 MHz |
| `economy` | 1.0 V ± 50 mV | 1000-2000 MHz |
| `speed` (default) | 1.1 V ± 50 mV | 1250-2500 MHz |

Voltages and DCO ranges: DS1001, Nov 2026. In `speed` mode the full build (CPU, Burst PIO and DMA) routes at 36.2 MHz, the mean of seeds 1-5 (32.7 to 38.0); PCLK target 31.25 MHz ([Utilization](#utilization)). nextpnr stops with an error when timing fails; `--timing-allow-fail` in `PNR_OPTS` writes the bitstream anyway.

```bash
SPEED_MODE=economy bash run-pnr.sh     # lowpower | economy | speed
```

**What the mode changes.** Only the timing data: nextpnr's `--vopt fpga_mode` picks the delay tables. No mode setting goes into the bitstream. We checked nextpnr's source, and the global configuration and every SerDes and PLL setting matched in all three. The bitstreams still differ, because placement and routing follow the timing. A `CC_PLL` carries its own `PERF_MD`, and nextpnr warns when it differs from the mode; this design has none.

**The SerDes needs 1.0 V or more in every mode.** VDD_SER and VDD_SER_PLL range from 1.0 to 1.15 V (DS1001, Table 4.3); only VDD and VDD_PLL follow the mode. A board that feeds the SerDes from the core supply runs it below its minimum in `lowpower`, and at its edge in `economy`. Goran Mahovlic's cards are built that way, per their KiCad files: VDD_SER_PLL comes from VDD_CORE through 1 Ω, and jumper J3 sets VDD_CORE. Ours is set to 1.1 V (checked on the ULX5M-GS), so the core matches the `speed` build and the SerDes is within its range ([6.test](../6.test/README.md#bit-error-rate)).

### The SerDes PLL

The SerDes has its own all-digital PLL (ADPLL). Its heart is a **DCO, a digitally controlled oscillator**. A classic PLL tunes a voltage-controlled oscillator (VCO) with an analog voltage. The ADPLL instead measures the phase error digitally, filters it in a digital loop filter, and sets the DCO's frequency with a digital word. The loop filter has two coefficients, integral (CI) and proportional (CP). The DCO's range depends on its supply; the SerDes PLL's is 1250-2500 MHz (DS1001, Table 4.3). At 2.5 GT/s with a 100 MHz reference it runs the 1.25 GHz bit-rate clock (DS1001, eq. 2.4), at the bottom of that range.

**BISC**, the PLL's built-in self calibration, picks CP for the least jitter. It starts at `PLL_BISC_CP_START` and stays between a floor (`PLL_BISC_CP_MIN`) and a ceiling (`PLL_BISC_CP_MAX`). DS1001 lists these fields (Tables 2.20, 2.21) but does not describe them. `phy_top` runs BISC in mode B (`PLL_BISC_MODE` 5).

What the lab found (Goran Mahovlic, ULX5-PCIe-1x card in a Raspberry Pi CM5, 2.5 GT/s; [phy README](../2.rtl/1.phy/README.md)):

| `PLL_BISC_CP_MIN` | CP floor | Where BISC settled | Clean loads |
|---|---|---|---|
| 4 | 32 | 32 to 57 on the bad loads (4 of 11 at exactly 32 after link-up); 66 to 73 on the clean ones | 5 of 27 |
| 8 (default) | 64 | 64 on most loads, 64 to 75 on the rest | 35 of 35; per load under DMA, BER < 9.8e-14 on one 4.2 h load |

The ULX5M-M2 was proven with 4 on a CM5, and ran clean with 8 against openPCIE's Artix-7 RC. There, on a REFCLK with spread spectrum, the link was clean only with a higher integral gain of the PLL: `PHY_PLL_CI` 4, the default now ([measured](../6.test/2.a7rc-tests/README.md#phy-settings)). The floor depends on the board (`PHY_BISC_CP_MIN` in [`top_pkg`](../2.rtl/top_pkg.sv)). The supply is not the cause on this card: every load with floor 8 ran at 5.11 to 5.13 V, with no under-voltage flag on the CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

## Load the bitstream

`run-pnr.sh` writes `~/.cache/opencologne-pcie/synth/top.bit` (`SYNTH_WORK`), for the ULX5M-M2's pins. The lab loads it over JTAG for every run ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)); its routine is in [6.test](../6.test/README.md#how-the-lab-loads-and-qualifies-a-bitstream).

| Step | What we know | To be confirmed |
|---|---|---|
| Probe | a Raspberry Pi Pico running DirtyJTAG, built onto the ULX5-PCIe-1x card; its USB goes to a lab Raspberry Pi, not to the CM5 ([1.pcb](../1.pcb/README.md#ver2-)) | the card's jumper and mode-pin settings |
| Load | [openFPGALoader](https://github.com/trabucayre/openFPGALoader) (the lab: 1.1.1) over JTAG, into the FPGA's configuration RAM (lost at power-off): `openFPGALoader -c dirtyJtag --freq 250000 top.bit`; `--busdev-num` picks one probe of several. The bitstream is packed with `gmpack --reset`. openFPGALoader's GateMate board names (`gatemate_evb_jtag`, `gatemate_pgm_spi`) mean Cologne Chip's EVB and programmer, not this card, so name the cable with `-c` | writing the card's flash |
| Host | Raspberry Pi CM5 (kernel 6.18.65+rpt-rpi-2712; `config.txt`: `dtparam=pciex1`, `dtparam=pciex1_gen=1`, plus `dtoverlay=pcie-32bit-dma-pi5` for a 32-bit DMA build). After a load, unbind and bind its PCIe controller (`brcm-pcie`) in sysfs, `/sys/bus/platform/drivers/brcm-pcie/`, up to 3 times until the EP shows. The link retrains and the EP is enumerated again, with no reboot | the controller's device name on the CM5 |
| Check | `lspci -d 1397:cc00` lists the EP. LED0 is `link_up`, LED1 `fw_pass` (firmware PASS with the CPU; in the default build, `msi_doorbell` has taken a read), [`top.M2.ccf`](hw_build/top.M2.ccf) | the LED polarity (taken as active high) |
| Card | `run-pnr.sh` has pins for the ULX5M-M2 (default), the ULX5-PCIe-1x slot card (`BOARD=pcie`, [#36](https://github.com/chili-chips/openCologne-PCIE/issues/36)), the ULX5M-GS CM4 module (`BOARD=gs`, [1.pcb](../1.pcb/README.md#cm4-module-ulx5m-gs)) and the GateMate EVB | #58's loads ran on the slot card |
| Clock | confirmed: on the CM5 with the ULX5-PCIe-1x, REFCLK comes from the host, a common clock. The core needs one: it does no SKP clock correction ([#26](https://github.com/chili-chips/openCologne-PCIE/issues/26), closed: not needed with a common REFCLK) | |

Then the host tests: [6.test](../6.test/README.md).

## Utilization

`run-synth.sh`, then `run-pnr.sh`, on the CCGM1A1 (40,960 `CPE_LT` and `CPE_FF`, 64 `RAM_HALF`); PCLK target 31.25 MHz. The full build (CPU, BAR2, DMA with 32-bit addresses), `speed` mode: 20,461 `CPE_LT` (50%), 6,103 `CPE_FF`, 28 `RAM_HALF`; PCLK 38.01, 37.86, 32.70, 35.69 and 36.76 MHz on seeds 1-5, mean 36.2, all pass. Yosys 0.72+25 (`6655329b`), nextpnr-himbaechel 0.11.1-186 (`276a2f50`), 2026-12-24. The build options: [README](../README.md#build-options-size-and-utilization).

### Core budget

**What each part costs.** A camera build needs the link, the TL and the DMA; the rest is optional. The base is that build: `PLUS_DMA` only, no CPU (`hw_pio` and `msi_doorbell` answer BAR0), MPS 256. It takes **17,128 `CPE_LT` (42%)**, **4,973 `CPE_FF`** and **18 of 64 `RAM_HALF`**, and runs PCLK at 38.1 MHz (median of seeds 1-5). The block rows come from an older build: with AER, the config space and link counters now take about 1,000 `CPE_LT` and 300 `CPE_FF` less. The option rows are current.

<table>
<tr><th><sub>Block</sub></th><th><sub><code>CPE_LT</code></sub></th><th><sub><code>CPE_FF</code></sub></th><th><sub><code>RAM_HALF</code></sub></th><th><sub>What holds the RAM</sub></th></tr>
<tr><td><sub>PIPE</sub></td><td align="right"><sub>310</sub></td><td align="right"><sub>230</sub></td><td align="right"><sub>0</sub></td><td></td></tr>
<tr><td><sub>MAC, LTSSM</sub></td><td align="right"><sub>1,890</sub></td><td align="right"><sub>430</sub></td><td align="right"><sub>0</sub></td><td></td></tr>
<tr><td><sub>DLL</sub></td><td align="right"><sub>3,470</sub></td><td align="right"><sub>970</sub></td><td align="right"><sub>2</sub></td><td><sub>retry buffer: 66 bits wide, so one 40K block at any <code>RETRY_ADDR_WIDTH</code> up to 9</sub></td></tr>
<tr><td><sub>TL</sub></td><td align="right"><sub>4,210</sub></td><td align="right"><sub>1,430</sub></td><td align="right"><sub>6</sub></td><td><sub>P, NP and TX queues, 64 bits wide, one 40K block each</sub></td></tr>
<tr><td><sub>&nbsp;&nbsp;of it <code>config_space</code></sub></td><td align="right"><sub>850</sub></td><td align="right"><sub>180</sub></td><td align="right"><sub>0</sub></td><td><sub>with AER and the counters: about −1,000 together</sub></td></tr>
<tr><td><sub>link counters</sub></td><td align="right"><sub>1,220</sub></td><td align="right"><sub>390</sub></td><td align="right"><sub>0</sub></td><td><sub>five 16-bit counters with AER</sub></td></tr>
<tr><td><sub><code>hw_pio</code> BAR0, <code>msi_doorbell</code></sub></td><td align="right"><sub>1,180</sub></td><td align="right"><sub>370</sub></td><td align="right"><sub>2</sub></td><td><sub>BAR0's 4 KB RAM (two 20K, 64 bits wide)</sub></td></tr>
<tr><td><sub>trn_bridge</sub></td><td align="right"><sub>100</sub></td><td align="right"><sub>190</sub></td><td align="right"><sub>0</sub></td><td></td></tr>
<tr><td><sub>DMA</sub></td><td align="right"><sub>4,510</sub></td><td align="right"><sub>1,050</sub></td><td align="right"><sub>8</sub></td><td><sub>tags 2, Reader table 2, Writer table 2, Writer FIFO 2</sub></td></tr>
<tr><td><sub>&nbsp;&nbsp;of it tags, CSR, TX</sub></td><td align="right"><sub>1,630, 1,160, 540</sub></td><td align="right"><sub>240, 340, 100</sub></td><td></td><td></td></tr>
</table>

<table>
<tr><th><sub>Option</sub></th><th><sub><code>CPE_LT</code></sub></th><th><sub><code>CPE_FF</code></sub></th><th><sub><code>RAM_HALF</code></sub></th><th><sub>Note</sub></th></tr>
<tr><td><sub><code>PLUS_DMA</code> (vs. the default)</sub></td><td align="right"><sub>+4,567</sub></td><td align="right"><sub>+1,130</sub></td><td align="right"><sub>+8</sub></td><td><sub>the default: 11,757 / 3,638 / 10</sub></td></tr>
<tr><td><sub><code>PLUS_EDUBOS5</code></sub></td><td align="right"><sub>+1,883</sub></td><td align="right"><sub>+768</sub></td><td align="right"><sub>+8</sub></td><td><sub>CPU and SOC 10, less BAR0's <code>hw_pio</code> 2</sub></td></tr>
<tr><td><sub>&nbsp;&nbsp;+ <code>SOC_CPU_2STAGE</code></sub></td><td align="right"><sub>+2,147</sub></td><td align="right"><sub>+994</sub></td><td align="right"><sub>−2</sub></td><td><sub>register file in flops</sub></td></tr>
<tr><td><sub><code>PLUS_BAR2_BURSTPIO</code></sub></td><td align="right"><sub>+1,337</sub></td><td align="right"><sub>+361</sub></td><td align="right"><sub>+2</sub></td><td><sub>4 KB RAM (<code>BAR2_RAM_KB</code>), aliased over the 64 KB BAR</sub></td></tr>
<tr><td><sub><code>PLUS_BAR1_PIO</code></sub></td><td align="right"><sub>+1,233</sub></td><td align="right"><sub>+333</sub></td><td align="right"><sub>+2</sub></td><td></td></tr>
<tr><td><sub><code>PLUS_DMA_ADDR64</code></sub></td><td align="right"><sub>+200</sub></td><td align="right"><sub>+233</sub></td><td align="right"><sub>0</sub></td><td><sub>80-bit descriptors: one block a table</sub></td></tr>
<tr><td><sub><code>PLUS_DMA_TEST</code></sub></td><td align="right"><sub><b>+15,055</b></sub></td><td align="right"><sub>+3,105</sub></td><td align="right"><sub>+4</sub></td><td><sub>generator and checker; the logos ROM is the 4</sub></td></tr>
<tr><td><sub>&nbsp;&nbsp;with <code>DMA_TEST_LOGOS</code> 0</sub></td><td align="right"><sub>+11,702</sub></td><td align="right"><sub>+2,825</sub></td><td align="right"><sub>0</sub></td><td></td></tr>
<tr><td><sub><code>PLUS_DMA_SPI</code></sub></td><td align="right"><sub>+1,873</sub></td><td align="right"><sub>+372</sub></td><td align="right"><sub>+16</sub></td><td><sub>on top of <code>PLUS_DMA_TEST</code>; a 32 KB FIFO is the 16. It takes the JTAG pins</sub></td></tr>
<tr><td><sub><code>PLUS_ERR_INJ</code></sub></td><td align="right"><sub>+172</sub></td><td align="right"><sub>+89</sub></td><td align="right"><sub>0</sub></td><td></td></tr>
<tr><td><sub><code>PLUS_MPS512B</code></sub></td><td align="right"><sub>+138</sub></td><td align="right"><sub>−19</sub></td><td align="right"><sub>+2</sub></td><td><sub>Max_Payload_Size 512; the retry buffer doubles (<code>RETRY_ADDR_WIDTH</code> 10), reads of 256 at most. Measured with <code>PLUS_DMA_TEST</code>; PCLK 31.7 to 34.3 MHz, seeds 1-3</sub></td></tr>
<tr><td><sub><code>PLUS_CC_FIFO_HM</code> 0</sub></td><td align="right"><sub>+564</sub></td><td align="right"><sub>+393</sub></td><td align="right"><sub>0</sub></td><td><sub>FIFO logic in the fabric</sub></td></tr>
<tr><td><sub><code>DMA_TAGS</code> 4</sub></td><td align="right"><sub>−973</sub></td><td align="right"><sub>−163</sub></td><td align="right"><sub>0</sub></td><td><sub>4 read slots: at MRRS 256, both ways at once, host → EP 165 MB/s instead of 218 (<code>cm5_rpi</code>)</sub></td></tr>
<tr><td><sub><code>BAR0_RAM_KB</code> 0, <code>BAR0_SOC_IF</code> 1</sub></td><td align="right"><sub>−364</sub></td><td align="right"><sub>−104</sub></td><td align="right"><sub>−2</sub></td><td><sub>all of BAR0 to the user's logic; the doorbell stays</sub></td></tr>
<tr><td><sub><code>RETRY_ADDR_WIDTH</code> 8 / 10</sub></td><td align="right"><sub>−193 / −9</sub></td><td align="right"><sub>−7 / +7</sub></td><td align="right"><sub>0 / +2</sub></td><td><sub>8: 7 slots at MPS 256, same block</sub></td></tr>
<tr><td><sub><code>DMA_FIFO_DEPTH</code> 64 to 512, <code>DMA_TABLE_DEPTH</code> 64 to 511, <code>DMA_MAX_DW</code> 64, <code>PCIE_MPS_BYTES</code> 128, <code>DMA_TO_W</code> 12</sub></td><td colspan="3" align="center"><sub>−11 to −256 <code>CPE_LT</code> (MPS 128 the most), no <code>RAM_HALF</code></sub></td><td><sub>one <code>CC_FIFO_40K</code> at any depth up to 512</sub></td></tr>
</table>

- **RAM goes by width, not depth.** A 64-bit queue takes a 40K block (2 `RAM_HALF`) whatever its depth, so smaller FIFOs, tables or retry buffers free no RAM.
- **±100 `CPE_LT` is noise:** synthesis varies that much between near-equal netlists.

Blocks: hierarchical synthesis (`read_slang --best-effort-hierarchy`, `synth_gatemate -noflatten`), scaled to the flat total (within 5%). Options: the base with one setting changed, flat synthesis, packed by nextpnr; one P&R of the base gave the same counts. 2026-12-21, HEAD `bd0b841`, [`run-synth.sh`, `run-pnr.sh`](#utilization), Yosys 0.72+25 (`6655329b`), nextpnr-himbaechel 0.11.1-186 (`276a2f50`), `speed` mode, ULX5M-M2 pins.

### GateMate has no LUT RAM

**Small memories cost more here.** On AMD and Gowin parts a LUT can also be a tiny RAM: up to 64 words on a LUT4 part (Gowin), up to 256 on a LUT6 part (Artix-7). A GateMate CPE cannot. So every memory is either block RAM (a 20K half, `RAM_HALF`, or a 40K block) or flip-flops with read muxes.

- **In block RAM** a memory takes at least one 20K half, however few words it holds. The CCGM1A1 has 64.
- **In flip-flops** it takes one per bit, and a mux tree per read port. All of it must be routed, and routing is what limits our clock ([below](#routing-not-logic)).
- **Block RAM reads on a clock edge.** A memory read in the same clock as its address (asynchronous read) can only be flip-flops.

**Example: eduBOS5's register file.** 32 words of 32 bits, 2 read ports, 1 write port ([`edubos5_rf.sv`](../2.rtl/7.soc/CPU.eduBOS5/edubos5_rf.sv)). The file alone, through Yosys 0.72+25 for each FPGA:

| FPGA, read | The memory | Logic besides |
|---|---|---|
| **GateMate, on a clock** (`USE_BRAMRF`, our build) | 2 `CC_BRAM_20K`, a full copy per read port | 1 LUT |
| GateMate, asynchronous | 1,024 `CC_DFF` | 640 `CC_MX4`, 64 `CC_MX2`, 36 `CC_L2T4` |
| Gowin (LUT4), asynchronous | 32 `RAM16SDP4`, 16x4 each | 64 LUT3 |
| Artix-7 (LUT6), asynchronous | 12 `RAM32M`, 48 LUTs | none |

**Why block RAM wins on GateMate.** Each 1,024-bit copy fills only 5 % of its 20K half, yet the flip-flop form costs far more: on the base build with the CPU, +2,147 `CPE_LT` and +994 `CPE_FF` for 2 `RAM_HALF` saved (`SOC_CPU_2STAGE`, [Core budget](#core-budget)). The price is the registered read: eduBOS5 runs as its 3-state core, 1 clock more an instruction and 2 more a jump ([CPU.eduBOS5](../2.rtl/7.soc/CPU.eduBOS5/README.md)).

**How we size memories.** RAM goes by width, not depth ([Core budget](#core-budget)), so a memory may as well fill its block. The DMA's descriptor tables hold 511 entries and the Writer's FIFO 512 words (`DMA_TABLE_DEPTH`, `DMA_FIFO_DEPTH` in [`top_pkg`](../2.rtl/top_pkg.sv)): one `CC_FIFO_40K` each. LiteX keeps its FIFOs small, in LUT RAM ([8.dma](../2.rtl/8.dma/README.md)). [`run-lint.sh ram`](#block-ram-without-read-first) checks how each block RAM maps.

## Timing closure difficulties

> **At a glance**
> - **Routing-bound at half full.** Ours and Goran's pci_eerie port both use about 50% of CPE_LT, yet routing takes 75 to 87% of every worst path.
> - **It meets timing with the DMA in:** 36.2 MHz on the full build, every seed above the 31.25 MHz target ([Utilization](#utilization)). Now and then a seed does not route: take another.
> - **Register cuts and fan-out copies** on each worst path in turn got it there, many of them Goran Mahovlic's proposals.
> - **The seed decides which path is critical.** The worst paths sit in several blocks, within a few levels of each other, so one netlist spans up to 5 MHz between seeds. Data posted on [prjpeppercorn#42](https://github.com/YosysHQ/prjpeppercorn/issues/42#issuecomment-7302621581).
> - **nextpnr fixed router2 for us** ([our reports](#router-issues-we-reported)): it converges in 7 min; the chart below shows the divergence we reported.
> - **We asked upstream for placement help:** nextpnr's `timing_opt` pass on GateMate ([prjpeppercorn#42](https://github.com/YosysHQ/prjpeppercorn/issues/42)), a post-route pass ([nextpnr#1954](https://github.com/YosysHQ/nextpnr/issues/1954)), and register and logic replication by fanout ([yosys#6587](https://github.com/YosysHQ/yosys/issues/6587), [nextpnr#1968](https://github.com/YosysHQ/nextpnr/issues/1968)). A local nextpnr patch stays our last resort.
> - **A true Gen2 is hardly possible on the A1.** A "fake Gen2", with only the PIPE at 128 bits, can still test CC_SERDES training at 5 GT/s ([details](#gen2-on-the-a1)).

<div align="center"><img src="../0.doc/4.build/router2-divergence-heatmap.png" width="100%" alt="router2 overused wires per iteration for seeds 2 and 3: both fall to a minimum, then rise again. Below, seed 2 congestion maps at iterations 133 and 220: the overuse spreads over the left 60% of the chip"></div>

### Routing, not logic

[Goran's GateMate port of eerie](https://github.com/goran-mahovlic/pci_eerie/tree/gatemate-w16) hits the same limit as ours.

**One net shows it.** A CRC register's net took **14.3 ns** to route between tiles only **5 rows apart**: a routing detour, not logic depth.

**One seed is not a measurement.** Check a timing change on 2 or 3 seeds before trusting it; at about 5 min a seed, that is cheap.

**nextpnr shows one critical path per clock**, and `--detailed-timing-report` gives net delays, not paths. We asked for N paths ([nextpnr#1953](https://github.com/YosysHQ/nextpnr/issues/1953)). Meanwhile we rank endpoints by LUT levels in the mapped netlist, as a proxy. GateMate nextpnr has no multicycle constraint ([nextpnr#1910](https://github.com/YosysHQ/nextpnr/issues/1910)).

### What helps

1. **An up-to-date nextpnr, the static placer and router2** (`--placer static --router router2`: Goran Mahovlic's flow, and `run-pnr.sh`'s default). The router2 of 2026-11-30 alone gives +3 MHz ([details](#nextpnr-built-from-master)).
2. **No asynchronous-read memories.** GateMate has no LUT RAM ([what that means](#gatemate-has-no-lut-ram)), so such a memory becomes flip-flops and wide muxes, all of which must be routed: eduBOS5's register file alone would take 1,024 flip-flops and 704 muxes.
3. **Fewer logic levels and lower fan-out.** Goran duplicates high-fan-out registers, decodes K symbols a clock early, and uses prefix ANDs, popcount trees, flat matrices and a CRC precomputed from the RAM output. He measures each change on its own, in a shift-register harness.
4. **Register cuts on the worst paths**, such as a credit verdict registered in `tlp_tx`. Safe there: a limit only grows, and our own consume drops that clock's verdict.

### Block RAM without read-first

**GateMate block RAM has no read-first mode.** `WR_MODE` is `NO_CHANGE` or `WRITE_THROUGH`, and SDP mode, the one a register file needs, has no `WRITE_THROUGH`. A memory that reads and writes in the same clock simulates read-first, so Yosys rebuilds that behaviour in fabric. It says so only in its debug log ("emulate read-first behavior"; [yosys#6566](https://github.com/YosysHQ/yosys/issues/6566)).

For eduBOS5's 32x32 register file, with two read ports, `synth_gatemate` gives:

| RTL | Besides 2 CC_BRAM_20K |
|---|---|
| `if (we) m[wa] <= d;`<br>`if (re) q <= m[ra];` | 72 DFF, 76 LUT |
| `(* no_rw_check *)` on `m` | none |
| `if (we) m[wa] <= d;`<br>`else if (re) q <= m[ra];` | 1 LUT |

**Use `else if`.** A write excludes the read in the same clock, so there is nothing to emulate, and simulation matches the hardware. `edubos5_rf.sv` does this; its core never reads while writing anyway.

**`(* no_rw_check *)` is only a band-aid.** It tells Yosys to ignore collisions, so on a collision the RTL simulates read-first while the hardware returns undefined data. We don't use it.

**A FIFO must read and write in one clock**, so `else` does not fit. There, read X on a collision. That is what the RAM does, so Yosys builds no logic and simulation matches the hardware (Yosys's own [pattern](https://yosyshq.readthedocs.io/projects/yosys/en/latest/using_yosys/synthesis/memory.html#synchronous-sdp-with-undefined-collision-behavior)):

```systemverilog
if (we) m[wa] <= d;
if (re) q <= (we & (wa == ra)) ? 'x : m[ra];
```

| 128x64 FIFO RAM, read and write every clock | Besides 1 CC_BRAM_40K |
|---|---|
| read-first, as written | 137 DFF, 74 LUT/MX |
| collision reads X | none |

**With byte enables, X per byte.** Yosys matches the collision condition by structure, lane by lane, so each byte lane must use the very enable its write uses. One condition for the whole word, such as "any byte written", is not recognised, and the read-first logic silently comes back:

```systemverilog
for (int b = 0; b < 4; b++)
  q[8*b+:8] <= (wstrb[b] & (wa == ra)) ? 'x : m[ra][8*b+:8];
```

Here, the TL queues, the DLL's retry buffer and the SOC RAM (per byte) read X on a collision. A check proves it never happens where the read is used (`a_buffer_rw`, `a_ram_rw`); in the TL queues such a word is not valid yet. Verilator turns X into a constant, so the checks catch what X would show. The SOC RX window uses `else`.

**`run-lint.sh ram` checks it.** It flags every memory that Yosys maps to block RAM with read-first or transparency logic ([`run-lint-ram.py`](../qa-kit/lint/run-lint-ram.py)). It also holds the size rule our other repos share: LUT RAM up to 64 words on LUT4 parts, 256 on AMD, block RAM deeper. GateMate has no LUT RAM, so block RAM is fine here ([no LUT RAM](#gatemate-has-no-lut-ram)).

### Gen2 on the A1

**A true Gen2 is hardly possible on the CCGM1A1.** Gen2 carries 4 Gb/s, which is 64 bits at 62.5 MHz or 128 bits at 31.25 MHz, end to end.

- **Routing is the main limit.** 62.5 MHz leaves about 6 to 8 logic levels per clock, at about 1.8 ns each, mostly wire. No PHY block reaches that even alone: Goran's best is 52.8 MHz.
- **Logic is the second limit.** A 128-bit datapath at 31.25 MHz does not fit. Goran's 128-bit PHY alone takes 81% of the CPEs, leaving no room for a 128-bit DLL and TL.

**A "fake Gen2" is possible.** Widen only the PIPE to 128 bits, and keep the DLL and TL at 64 bits behind a FIFO. That is Goran's `EERIE_W16`. The link trains at 5 GT/s but carries Gen1 throughput, 250 MB/s.

Its use is to test CC_SERDES training at 5 GT/s, not yet proven in silicon. On the ULX5M, the PLL path that 5 GT/s needs was already far worse than the current one when measured at 2.4 Gb/s.

### Router issues we reported

| Issue | What happens |
|---|---|
| [nextpnr#1732](https://github.com/YosysHQ/nextpnr/issues/1732) (our comment) | **Oscillation:** router2 never clears one overused wire, because two nets take it in turns |
| [nextpnr#1942](https://github.com/YosysHQ/nextpnr/issues/1942) | **Divergence:** overuse falls, then rises. Seed 2 bottoms at 1,770 (iteration 133) and climbs to 5,555. **Fixed for us** by [nextpnr#1943](https://github.com/YosysHQ/nextpnr/pull/1943) (OSS CAD Suite 2026-11-26): 65 iterations |
| [#28](https://github.com/chili-chips/openCologne-PCIE/issues/28) | our tracker for the divergence |

## Porting to other FPGAs

Everything above `pipe_if` is generic RTL: only `2.rtl/1.phy` and `2.rtl/2.pipe` are GateMate-specific. On another FPGA, put that vendor's SerDes behind a PIPE shim (receiver detection, PhyStatus, RxValid, electrical idle, reset sequencing). Feed the core 8 symbols per clock at 31.25 MHz (Gen1). A SerDes that gives 2 symbols at 125 MHz needs a 2-to-8 gearbox, with asynchronous FIFOs both ways, outside the core.

On Lattice ECP5 with the OSS CAD Suite (Yosys `read_slang`, nextpnr-ecp5), the build script needs two netlist fixes, for values nextpnr-ecp5 cannot parse:

- memories without an initial value get `INITVAL = x`: run `setundef -zero -params` on `TRELLIS_DPR16X4`;
- the DCU's default parameters come out as `"DONTCARE"`: remove them from the netlist.

#### References:
- [GateMate FPGA Toolchain Installation, UG1002](../0.doc/0.Cologne-Chip/ug1002-GateMate-toolchain.May2026.pdf) by Cologne Chip, May 2026
- GateMate pin lists, from the DS1001 attachment, September 2026: [CCGM1A1](../0.doc/0.Cologne-Chip/gatemate-ccgm1a1-pinlist.csv), [CCGM1A2](../0.doc/0.Cologne-Chip/gatemate-ccgm1a2-pinlist.csv)
- nextpnr constraints: [general](https://github.com/YosysHQ/nextpnr/blob/master/docs/constraints.md), and the GateMate `.ccf` reader in nextpnr-himbaechel, [`ccf.cc`](https://github.com/YosysHQ/nextpnr/blob/master/himbaechel/uarch/gatemate/ccf.cc)
- [prjpeppercorn-test-cases](https://github.com/YosysHQ/prjpeppercorn-test-cases): open-flow GateMate test designs
- [Yosys](https://github.com/YosysHQ/yosys) with [slang](https://github.com/MikePopoloski/slang), and [nextpnr](https://github.com/YosysHQ/nextpnr) (himbaechel, GateMate): the tool flow; prebuilt in the [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build/releases), as UG1002 recommends
- [PeakRDL](https://github.com/SystemRDL): `MakefileCSR`, CSR RTL, headers and docs from `csr_build/csr.rdl`
- [openFPGALoader](https://github.com/trabucayre/openFPGALoader): loads the bitstream over JTAG, GateMate included
- [fpgacapZero](https://github.com/lcapossio/fpgacapZero) (fcapz): open-source, vendor-agnostic FPGA debug cores; embedded logic analyzer, embedded I/O, JTAG-to-AXI and JTAG-to-UART bridges

-----------
#### End of Document
