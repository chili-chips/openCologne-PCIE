# _openCologne-PCIE_ Build

Three steps, in order:
1. **CSR:** `csr.rdl` → the CSR RTL and the C header (HAL).
2. **Firmware:** C → `firmware.hex`, using that header.
3. **Hardware:** RTL + `firmware.hex` → bitstream.

Each step has its own `Makefile` or scripts.

The flow is Yosys + nextpnr-himbaechel, the same as [openXC7](https://github.com/openXC7) on openPCIE: Yosys synthesizes (`read_slang` for SystemVerilog), nextpnr-himbaechel places and routes with the pins from a `.ccf` file and the timing from an `.sdc` file, and `gmpack` writes the bitstream. The build is simpler than on openPCIE: one CPU core (eduBOS5) and one tool flow, with no Vivado option.

## Build environment

Everything runs on Linux or WSL. WaveCrux, a GUI, runs best on Windows.

| Step | Makefile / Directory | Produces |
|---|---|---|
| 1. CSR | [`MakefileCSR`](./MakefileCSR) | `csr_build/generated-files/` - `csr.sv`, `csr_pkg.sv`, `csr.h`, `csr_top.h`, `opencologne_pcie.md`, `html/` |
| 2. SW | [`sw_build`](./sw_build) | `firmware.elf`, `firmware.bin`, `firmware.hex` |
| 3. HW | [`hw_build`](./hw_build):<br>`run-lint.sh`<br>[`lintcrux_build`](./lintcrux_build): `run-lintcrux.sh`<br>`run-format.sh`<br>`run-leq.sh`<br>`run-synth.sh`<br>`run-pnr.sh` | lint, format and equivalence reports, the GateMate netlist (`top.json`); the placed and routed design and the bitstream (`top.bit`), on the ULX5M-M2 card's pins (`top.M2.ccf`, the default; `BOARD=evb`: mock pins on the GateMate A1 EVB, `top.EVB.ccf`) |

eduBOS5 is a copy from the [eduBOS5 repo](https://github.com/chili-chips/eduBOS5), in [`2.rtl/7.soc/CPU.eduBOS5`](../2.rtl/7.soc/CPU.eduBOS5).

**Which build.** [`top_pkg`](../2.rtl/top_pkg.sv)'s options pick it. The default has no CPU, no BAR2 and no DMA (`PLUS_EDUBOS5`, `PLUS_BAR2_BURSTPIO`, `PLUS_DMA` all 0): the smallest. Set any to 1 for more; `PLUS_DMA_ADDR64` gives the DMA 64-bit addresses. Size and speed of all 12 builds: [README](../README.md#build-options-size-and-utilization).

**One source list.** Every HW step reads the design from [`2.rtl/top.filelist`](../2.rtl/top.filelist) and its per-layer sub-lists, rendered by [`hw_build/filelist.sh`](hw_build/filelist.sh) ([`sources.sh`](hw_build/sources.sh) is the API the scripts call); so do the co-simulation and the block benches. `SYNTH_LIST=1 bash run-synth.sh` prints what Yosys reads.

**Firmware CI.** [`firmware.yml`](../.github/workflows/firmware.yml) builds the EP firmware with xPack GCC 15.2.0-1 and fails if it differs from the tracked `sw_build/firmware.hex`: rebuild and commit it with every firmware change. It also builds at `-O0` and `-O2`, and runs the SOC tests ([`run-soc.sh`](../2.rtl/7.soc/sim/run-soc.sh) `tx`, `rx`, `cpl`) at the default `OPT`, `-O2` and `-O0`: each must pass at every level. At `-O0` the EP firmware does not fit the 8 KB RAM, so it links with a larger one and `cpl` is skipped.

**CDC lint.** `run-lint.sh checkrtl` runs [checkrtl](https://github.com/chipsalliance/uhdm2rtlil/tree/main/src/plugins/checkrtl), a Yosys plugin, on the chip view of top: clock and reset domain crossings, reset synchronizers, logic on asynchronous resets, gated clocks, unreset registers that steer control (`xctrl`), and the clocks of `top.M2.sdc` (rule `sdc`). The hard macros `CC_SERDES` and `CC_FIFO_40K` are small plain-RTL models there ([`checkrtl_models`](hw_build/checkrtl_models/README.md)), so the SerDes clocks and the pins they sample are checked. A data register with no reset that the plugin takes for control carries `(* checkrtl_data *)`. It found one real crossing: `RX_EI_EN_O`, a flop of the SerDes reference clock, was used on PCLK with no synchronizer; pipe_top now takes it through 2 PCLK flops. CI builds the plugin at `CHECKRTL_SHA` ([`lint.yml`](../.github/workflows/lint.yml)). Locally, build it the same way, for the Yosys you run, and set `CHECKRTL=<checkrtl.so>` (default: `checkrtl` in Yosys' plugins directory). Without a plugin, the phase is skipped. A plugin built for another Yosys crashes the phase: rebuild it after every Yosys update.

```sh
# checkrtl for the Yosys on PATH, as lint.yml builds it (CHECKRTL_SHA there)
git clone -q --filter=blob:none --no-checkout https://github.com/chipsalliance/uhdm2rtlil.git checkrtl-src
git -C checkrtl-src checkout -q 805c2dcf -- src/plugins/checkrtl
cd checkrtl-src/src/plugins/checkrtl && mkdir -p obj ~/checkrtl
cmake -DSRC="$PWD/models" -DOUT="$PWD/obj/models_builtin.inc" -P models_embed.cmake
cmake -DYOSYS="$(command -v yosys)" -DOUT="$PWD/obj/yosys_built_for.inc" -P version_guard.cmake
cp -r models ~/checkrtl/checkrtl_models
for f in *.cc checks/*.cc; do g++ $(yosys-config --cxxflags) -O2 -I"$PWD/obj" -c "$f" -o "obj/$(basename "$f" .cc).o"; done
g++ -shared -o ~/checkrtl/checkrtl.so obj/*.o
# then, in 4.build/hw_build: CHECKRTL=~/checkrtl/checkrtl.so bash run-lint.sh checkrtl
```

### Build Structure

<div align="center"><img src="../0.doc/4.build/build-flow.drawio.png" width="100%" alt="Build flow: csr.rdl through PeakRDL into the register RTL and the firmware HAL, firmware build, Yosys + nextpnr-himbaechel to the bitstream, co-simulation, lint and logic equivalence"></div>

## Tool versions

The versions this repo has been run with so far, the one list the other READMEs point to. "Runs" means the step completes here.

| Tool | Version | Used for | Status |
|---|---|---|---|
| PeakRDL | 1.5.0 | CSR RTL, headers, docs (`MakefileCSR`) | generates |
| xPack RISC-V GCC | 15.2.0-1 | firmware (`sw_build`), `-Os -flto`: 1,800 bytes of code (with the MSI doorbell and the unrolled PIO copies), 4,120 at `-O0` (measured before both) | builds |
| GCC | 15.2 | co-sim C/C++: VProc, pcieVHost, the RC model; `-O0`/`-O2`, UBSan, ASan | builds |
| Yosys | 0.71+220 (main `0717fcba`, OSS CAD Suite 2026-12-09; the only Yosys, here and in CI), with `read_slang` | 8b/10b proofs, standalone SerDes test synthesis, `run-synth.sh`, `run-lint.sh`, `run-leq.sh` | runs |
| Verible | v0.0-4302-gc6b29d62 | `run-lint.sh`, `run-format.sh` | runs |
| checkrtl | chipsalliance/uhdm2rtlil `805c2dcf`, built for the OSS CAD Suite 2026-12-09 Yosys | `run-lint.sh checkrtl` (CDC, RDC, resets, clocks) | runs |
| Icarus Verilog | 14.0 (devel, master `837b0c0e5`, 2026-11-30) | DLL-over-PHY simulation, co-sim (`make SIM=icarus run`, also `EP=rtl`); a 14.0 devel build, not a release: 13 rejects the interface ports of the PIPE, MAC and DLL | runs |
| Verilator | 5.055 (devel, master `v5.054-519-gaf83d9f1`, 2026-12-04; CI builds the same) | co-sim (`make run`, default), SOC lint; its FST writer needs `liblz4-dev` | runs, checks |
| JanusHDL | 0.34.0 | co-sim (`make SIM=janushdl run`): `EP=model` and `EP=rtl` run (`EP=rtl` since 0.34.0, [#59](https://github.com/chili-chips/openCologne-PCIE/issues/59)); free, closed source | both pass |
| nextpnr-himbaechel (GateMate) | OSS CAD Suite 2026-12-09 (`nextpnr-0.11.1-147-g4a262a28`). The timing numbers here: master `2b23279` (`-144`, 2026-12-01), built from source; the 3 commits between do not touch GateMate | `run-pnr.sh`. **Needs `55126b2` (2026-11-30) or later** ([why](#nextpnr-built-from-master)) | meets 31.25 MHz on every seed tried, the DMA in |
| gmpack | OSS CAD Suite 2026-12-09 (or Project Peppercorn `2531c15`, with the nextpnr build) | bitstream (`run-pnr.sh`, after a P&R that meets timing) | runs |
| OSS CAD Suite | 2026-12-09 | Cologne Chip's toolchain package ([UG1002](../0.doc/0.Cologne-Chip/ug1002-GateMate-toolchain.May2026.pdf)): Yosys, nextpnr-himbaechel and gmpack, all the build needs. Its Yosys runs the CI lint (`yosys -m slang`) | runs |
| openFPGALoader | 1.2.0 (the lab: 1.1.1) | loading the bitstream over JTAG ([below](#load-the-bitstream)) | |
| WaveCrux Pro | 1.2.0 | waveforms; PIPE, DLL and serial-line decoding (wcx-pcie 0.3.0), TLP decoding (Pro, and [our plugin](https://github.com/Ferrite-Engineering/wavecrux-decoders/tree/main/decoders/pcie-tlp), pcie-tlp 0.1.1), RISC-V (Windows) | runs |
| Python | 3.14 | build scripts, `run-format.sh` | runs |

## nextpnr, built from master

Optional. Our timing needs a nextpnr of 2026-11-30 or later: its router2 rework ([nextpnr#1956](https://github.com/YosysHQ/nextpnr/pull/1956), commit `55126b2`) is worth 3 MHz on the same netlist. OSS CAD Suite 2026-12-09 has it, so you need no build. Older suites (2026-11-26 and before) do not.

Our timing numbers come from master of 2026-12-01, `2b23279`, built as below; it gives the same results as `55126b2`, seed by seed. To build it:

```sh
# needs cmake, a C++ compiler, Boost, Eigen 3 and Python 3 (Ubuntu: libboost-all-dev libeigen3-dev python3-dev)
D=$HOME/opt/nextpnr-gatemate                       # run-pnr.sh looks here first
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

`run-pnr.sh` takes nextpnr and gmpack from `~/opt/nextpnr-gatemate` if they are there, else from PATH, and prints the version it runs. Elsewhere: `NEXTPNR=... GMPACK=... bash run-pnr.sh`.

## Core voltage

> [!CAUTION]
> **Set the board's core voltage to match the build.** The GateMate has three performance modes, one per core supply (VDD). nextpnr times the design for the mode you give it, and `run-pnr.sh` gives it `SPEED_MODE` (default `speed`, 1.1 V). A board that runs its core lower than the build assumes runs slower than the timing report says, so a build that passes timing can still fail on the board. **Before you load a bitstream, measure the board's VDD and check that it matches `SPEED_MODE`.** This design is high-performance: build it for `speed` and run the board at 1.1 V.

| `SPEED_MODE` | VDD, VDD_PLL | CC_PLL DCO | PCLK, default build | PCLK, full build |
|---|---|---|---|---|
| `lowpower` | 0.9 V ± 50 mV | 500-1000 MHz | 21.75 MHz ❌ | 20.42 MHz ❌ |
| `economy` | 1.0 V ± 50 mV | 1000-2000 MHz | 28.61 MHz ❌ (seeds 2-5: 32.78-35.31 ✅) | 30.30 MHz ❌ |
| `speed` (default) | 1.1 V ± 50 mV | 1250-2500 MHz | 37.88 MHz ✅ | 32.52 MHz ✅ |

PCLK target 31.25 MHz, seed 1 unless noted, after routing, nextpnr 0.11.1-144 (`2b232794`), 2026-12-12. Full build: CPU, Burst PIO and DMA. Voltages and DCO ranges: DS1001, Nov 2026. nextpnr stops with an error when timing fails; `--timing-allow-fail` in `PNR_OPTS` writes the bitstream anyway.

```bash
SPEED_MODE=economy bash run-pnr.sh     # lowpower | economy | speed
```

**What the mode changes.** Only the timing data: nextpnr's `--vopt fpga_mode` picks the delay tables. It writes no mode setting into the bitstream (checked in nextpnr's source; the global configuration and every SerDes and PLL setting were the same in all three). The bitstreams still differ, because placement and routing follow the timing. A `CC_PLL` carries its own `PERF_MD`, and nextpnr warns when it differs from the mode; this design has none.

**The SerDes needs 1.0 V or more in every mode.** VDD_SER and VDD_SER_PLL range from 1.0 to 1.15 V (DS1001, Table 4.3); only VDD and VDD_PLL follow the mode. A board that feeds the SerDes from the core supply runs it under its minimum in `lowpower`, and at its edge in `economy`. The KiCad files of Goran Mahovlic's cards show that layout: VDD_SER_PLL comes from VDD_CORE through 1 Ω, with VDD_CORE set by J3 to 0.9 V on the ULX5M-M2 and 1.0 V on the ULX5-PCIe-1x (to be measured, [#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

### The SerDes PLL

The SerDes has its own PLL, an all-digital one (ADPLL). Its heart is a **DCO, a digitally controlled oscillator**: where a classic PLL tunes a voltage-controlled oscillator (VCO) with an analog voltage, the ADPLL measures the phase error digitally, filters it in a digital loop filter, and sets the DCO's frequency with a digital word. The loop filter has two coefficients, integral (CI) and proportional (CP). The DCO's range depends on its supply; the SerDes PLL's is 1250-2500 MHz (DS1001, Table 4.3). At 2.5 GT/s with a 100 MHz reference it runs the 1.25 GHz bit-rate clock (DS1001, eq. 2.4), at the bottom of that range.

**BISC**, the PLL's built-in self calibration, sets CP for the least jitter, within a floor (`PLL_BISC_CP_MIN`) and a ceiling (`PLL_BISC_CP_MAX`), from a start value (`PLL_BISC_CP_START`). DS1001 lists the three fields (Tables 2.20, 2.21) but does not describe them. `phy_top` runs BISC in mode B (`PLL_BISC_MODE` 5).

What the lab found (Goran Mahovlic, ULX5-PCIe-1x card in a Raspberry Pi CM5, 2.5 GT/s; [phy README](../2.rtl/1.phy/README.md)):

| `PLL_BISC_CP_MIN` | CP floor | Where BISC settled | Clean loads |
|---|---|---|---|
| 4 | 32 | 32 to 57 on the bad loads (4 of 11 at exactly 32 after link-up); 66 to 73 on the clean ones | 5 of 27 |
| 8 (default) | 64 | 64 on most loads, 64 to 75 on the rest | 35 of 35; per load under DMA, BER < 9.8e-14 on one 4.2 h load |

The ULX5M-M2 was proven with 4; 8 is untested there. The floor is a board-dependent setting (`PHY_BISC_CP_MIN` in [`top_pkg`](../2.rtl/top_pkg.sv)). The supply is not the cause on this card: every load with floor 8 ran at 5.11 to 5.13 V, with no under-voltage flag on the CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).

## Load the bitstream

`run-pnr.sh` writes `~/.cache/opencologne-pcie/synth/top.bit` (`SYNTH_WORK`), for the ULX5M-M2's pins. The lab loads it over JTAG for every run ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)); the lab's routine: [6.test](../6.test/README.md#how-the-lab-loads-and-qualifies-a-bitstream).

| Step | What we know | To be confirmed |
|---|---|---|
| Probe | a Raspberry Pi Pico running DirtyJTAG, built onto the ULX5-PCIe-1x card; its USB goes to a lab Raspberry Pi, not to the CM5 ([1.pcb](../1.pcb/README.md#ver2-wip-)) | the card's jumper and mode-pin settings |
| Load | [openFPGALoader](https://github.com/trabucayre/openFPGALoader) (the lab: 1.1.1), over JTAG, into the FPGA's configuration RAM (gone at power-off): `openFPGALoader -c dirtyJtag --freq 250000 top.bit`, with `--busdev-num` to pick one probe of several; the bitstream packed with `gmpack --reset`. Its GateMate board names (`gatemate_evb_jtag`, `gatemate_pgm_spi`) are Cologne Chip's EVB and programmer, not this card, so the cable is named with `-c` | writing the card's flash |
| Host | Raspberry Pi CM5 (kernel 6.18.65+rpt-rpi-2712; `config.txt`: `dtparam=pciex1`, `dtparam=pciex1_gen=1`, and `dtoverlay=pcie-32bit-dma-pi5` for a 32-bit DMA build): after a load, unbind and bind its PCIe controller (`brcm-pcie`) in sysfs, `/sys/bus/platform/drivers/brcm-pcie/`, up to 3 times until the EP shows. The link retrains and the EP is enumerated again; no reboot | the controller's device name on the CM5 |
| Check | `lspci -d 1397:cc00` lists the EP; LED0 is `link_up`, LED1 `fw_pass` (firmware PASS with the CPU; in the default build, `msi_doorbell` has taken a read), [`top.M2.ccf`](hw_build/top.M2.ccf) | the LED polarity (taken as active high) |
| Card | `run-pnr.sh` has pins for the ULX5M-M2 (default) and the GateMate EVB | #58's loads ran on the ULX5-PCIe-1x slot card: its pins ([#36](https://github.com/chili-chips/openCologne-PCIE/issues/36)) differ, PERST# at least |
| Clock | confirmed: on the CM5 with the ULX5-PCIe-1x, REFCLK comes from the CM5 host, a common clock. The core needs one: it does no SKP clock correction ([#26](https://github.com/chili-chips/openCologne-PCIE/issues/26)) | |

Then the host tests: [6.test](../6.test/README.md).

## Utilization

**Today's numbers, all 12 builds** (`PLUS_EDUBOS5`, `PLUS_BAR2_BURSTPIO`, `PLUS_DMA`, `PLUS_DMA_ADDR64`), with their speed: [README](../README.md#build-options-size-and-utilization). The table below is the history: one build over time, with the CPU and Burst PIO, the DMA from 12-02.

`run-synth.sh`, then `run-pnr.sh`, on the CCGM1A1, PCLK target 31.25 MHz; RAM in RAM_HALF. One row per change that moves the numbers. MHz: from 11-30 the mean over the seeds, Pass the seeds that meet 31.25 MHz; before that, one seed. EVB pins until 11-30, then the ULX5M-M2 card's. A seed missing from 12 did not route, except at #48: it fails setup in the DMA's writer.

| 2026 | Change | CPE_LT | CPE_FF | RAM | MHz | Pass |
|---|---|---|---|---|---|---|
| 11-02 | retry buffer in flip-flops | 80,093 (195%) | 39,808 | 20 | no place |  |
| 11-02 | retry buffer in block RAM ([#15](https://github.com/chili-chips/openCologne-PCIE/issues/15)) | 22,076 (53%) | 7,261 | 22 | 12.2 | fails |
| 11-02 | no latch in the MAC scrambler | 22,181 (54%) | 7,147 | 22 | 12.75 | fails |
| 11-13 | newer Yosys and nextpnr | 21,536 (52%) | 7,076 | 22 | 13.07 | fails |
| 11-25 | register file in block RAM | 19,608 (47%) | 6,199 | 24 | 22.28 | fails |
| 11-26 | newer nextpnr, static placer | 19,608 (47%) | 6,199 | 24 | 24.54 | fails |
| 11-27 | TL taken over | 17,240 (42%) | 5,050 | 20 | 19.46 | fails |
| 11-27 | SOC RX ring, DLL fixes; router2 | 17,555 (42%) | 5,199 | 20 | 22.67 | fails |
| 11-30 | MAC fixes; ULX5M-M2 pins | 19,692 (48%) | 6,105 | 20 | 28.10 | fails |
| 11-30 | TL, MAC and DLL path cuts | 20,511 (50%) | 6,277 | 20 | 29.88 | fails |
| 11-30 | LCRC difference registered | 20,815 (50%) | 6,307 | 20 | 31.00 | 3 of 6 |
| 11-30 | TL credit check registered | 20,807 (50%) | 6,308 | 20 | 32.42 | 5 of 6 |
| 12-02 | Burst PIO and MSI | 23,599 (57%) | 6,890 | 46 | 31.34 | 4 of 6 |
| 12-03 | the RTL below, without the DMA | 23,825 (58%) | 7,226 | 46 | 38.29 | 6 of 6 |
| 12-05 | the RTL of 12-05, without the DMA | 14,741 (35%) | 4,225 | 44 | 39.15 | 1 seed |
| | **With the DMA** (`PLUS_DMA = 1`) | | | | | |
| 12-02 | the DMA | 28,509 (69%) | 8,205 | 54 | 28.27 | 0 of 5 |
| 12-02 | timing cuts; nextpnr `2b23279` | 27,952 (68%) | 8,632 | 54 | 35.01 | 12 of 12 |
| 12-03 | retry buffer for 14 TLPs ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)) | 28,492 (69%) | 8,866 | 54 | 37.05 | 11 of 12 |
| 12-03 | Max_Payload_Size 256 | 28,416 (69%) | 8,881 | 54 | 36.91 | 12 of 12 |
| 12-03 | Nak (#44), InitFC (#5) | 28,081 (68%) | 8,868 | 54 | 37.06 | 12 of 12 |
| 12-03 | Completion Timeout (#45) | 28,804 (70%) | 9,025 | 54 | 35.96 | 12 of 12 |
| 12-03 | link counters (#27) | 29,290 (71%) | 9,130 | 54 | 35.65 | 12 of 12 |
| 12-04 | RcvrLock timeout (#46) | 29,112 (71%) | 9,161 | 54 | 34.95 | 11 of 12 |
| 12-04 | deaf receiver: Recovery (#48) | 29,247 (71%) | 9,183 | 54 | 35.18 | 11 of 12 |
| 12-04 | DLL rewritten | 24,819 (61%) | 8,198 | 54 | 36.70 | 12 of 12 |
| 12-04 | LTSSM waits for PhyStatus (#12) | 24,598 (60%) | 8,206 | 54 | 34.28 | 12 of 12 |
| 12-04 | MAC rewritten | 21,299 (51%) | 6,960 | 54 | 37.90 | 11 of 12 |
| 12-05 | PIPE rewritten (#52) | 21,405 (52%) | 6,958 | 54 | 37.72 | 12 of 12 |
| 12-05 | TL receive side rewritten | 19,907 (48%) | 6,050 | 52 | 36.90 | 12 of 12 |
| 12-05 | TL transmit side in one block | 19,677 (48%) | 6,022 | 52 | 37.14 | 12 of 12 |
| 12-05 | DMA on `CC_FIFO_40K` | 18,999 (46%) | 5,618 | 52 | 38.16 | 12 of 12 |
| 12-05 | TL flags instead of `dma_rx_split` | 18,955 (46%) | 5,417 | 52 | 36.28 | 12 of 12 |
| 12-06 | `dma_tags`: no output buffer | 18,838 (46%) | 5,281 | 52 | 35.65 | 12 of 12 |
| 12-06 | the splitter in `dma_table` | 18,638 (46%) | 5,262 | 52 | 34.65 | 11 of 12 |
| 12-06 | `dma_csr` reads into the output beat | 18,720 (46%) | 5,198 | 52 | 36.75 | 11 of 12 |
| 12-06 | the TL's user RX from flip-flops | 18,752 (46%) | 5,267 | 52 | 37.92 | 12 of 12 |
| 12-07 | Length checked to the DW (TL.MALFORMED); the full build (`842cb44`) | **18,758 (46%)** | **5,314** | **52** | **35.26** | **seed 1** |

Out of 40,960 CPE_LT and CPE_FF, and 64 RAM_HALF. The last row is seed 1 alone; the 35.26 MHz of 2026-12-08 in [Progress](#progress) is another build (64-bit DMA, 12 seeds). Every build of 2026-12-08: [README](../README.md#build-options-size-and-utilization).

**Per block** (2026-11-03):

| Block | CPE_LT | CPE_FF | RAM_HALF |
|---|---|---|---|
| SOC (`soc_top`: eduBOS5, RAM, CSR) | 5,999 (27%) | 2,091 (30%) | 12 |
| TL (`tl_top`) | 4,588 (20%) | 1,789 (26%) | 6 |
| DLL (`dll_top`) | 7,286 (32%) | 1,695 (24%) | 4 |
| Other (MAC, PHY, `trn_bridge`, clocks and resets) | 4,597 (20%) | 1,365 (20%) | 0 |
| Total | 22,470 | 6,940 | 22 |

Neither Yosys nor nextpnr reports a flat build per block. These numbers come from a second build that keeps the three blocks (`read_slang --best-effort-hierarchy`, `keep_hierarchy`), packed by nextpnr and counted by cell name. Nothing is optimised across the block boundaries there, so it is 1.2% larger in CPE_LT (9% in Yosys LUTs), and its routing did not converge; a second build per change is not sustainable, so this table is a snapshot.

## Timing closure difficulties

> **At a glance**
> - **Routing-bound at half full.** Ours and Goran's pci_eerie port both use about 50% of CPE_LT, yet routing takes most of each clock period.
> - **It meets timing, DMA in.** 2026-12-08 (`8b8ff2e`), 12 seeds: default build 38.57 MHz, full build with 64-bit DMA 35.98 MHz; all 24 pass (target 31.25). Now and then a seed does not route: take another.
> - **We went from 12.2 to 32.42 MHz in November** (2026-11-30, a 6-seed mean on the ULX5M-M2 pins; 5 of 6 seeds pass, best 34.79): register cuts and fan-out copies on each worst path in turn, many from Goran Mahovlic's proposals ([progress](#progress)).
> - **Routing is 75 to 87% of every worst path.** They sit in all three blocks, within a few levels of each other, so the seed decides which one is critical: one netlist spans up to 5 MHz between seeds. Data posted upstream on [prjpeppercorn#42](https://github.com/YosysHQ/prjpeppercorn/issues/42#issuecomment-7302621581).
> - **nextpnr fixed router2 for us.** Since OSS CAD Suite 2026-11-26 it converges in 65 iterations (7 min), where it diverged before (the chart below).
> - **Asked upstream for placement help:** nextpnr's `timing_opt` pass on GateMate ([prjpeppercorn#42](https://github.com/YosysHQ/prjpeppercorn/issues/42)) a post-route pass ([nextpnr#1954](https://github.com/YosysHQ/nextpnr/issues/1954)), and register and logic replication by fanout ([yosys#6587](https://github.com/YosysHQ/yosys/issues/6587), [nextpnr#1968](https://github.com/YosysHQ/nextpnr/issues/1968)). A local nextpnr patch stays our last resort.
> - **A true Gen2 is hardly possible on the A1.** A "fake Gen2", with only the PIPE at 128 bits, can still test CC_SERDES training at 5 GT/s ([details](#gen2-on-the-a1)).

<div align="center"><img src="../0.doc/4.build/router2-divergence-heatmap.png" width="100%" alt="router2 overused wires per iteration for seeds 2 and 3: both fall to a minimum, then rise again. Below, seed 2 congestion maps at iterations 133 and 220: the overuse spreads over the left 60% of the chip"></div>

### Ours and Goran's, side by side

[Goran's GateMate port of eerie](https://github.com/goran-mahovlic/pci_eerie/tree/gatemate-w16) hits the same limit as ours.

| | Ours (2026-11-26) | Goran's (EERIE_W8, 64-bit) |
|---|---|---|
| CPE_LT | 19,608 (47%) | 20,662 (50%) |
| Routed PCLK | **24.54 MHz** (static placer, router1, `--tmg-ripup`, 44 min)<br>24.22 MHz (HeAP placer, router1, `--tmg-ripup`, 49 min)<br>23.08 MHz (HeAP placer, router2, 7 min) | **31.35 to 34.65 MHz** |
| Placer estimate | 16.06 MHz; it was 37.31 MHz before nextpnr#1943 fixed GateMate's delay estimate | |
| Worst path | 2026-11-26: TL TX arbiter credit check, 40.8 ns, **70% routing**<br>2026-11-27: DLL `tlp_rx_buffer` LCRC `crc_ok` to `write_ptr`, 44.1 ns, **81% routing** (router2) | closed |

### Routing, not logic

**One net shows it.** In a router2 run with OSS CAD Suite 2026-11-12, `u_tlp_rx_buffer.u_lcrc.crc_q[2]` takes **14.3 ns** to route from tile (40,118) to (41,113). Its ends are only **5 rows apart**, so the delay is a routing detour, not logic depth.

**One seed is not a measurement.** Until OSS CAD Suite 2026-11-26, router2 got close, then fell apart (the chart above), and the default router took **84 min** to converge. Check a timing change on 2 or 3 seeds before trusting it; router2's 7 min now makes that cheap.

### Progress

| Date | Change | Routed PCLK | Gain | Of the 31.25 MHz target |
|---|---|---|---|---|
| 2026-11-02 | retry buffer in block RAM | 12.2 MHz | | `████░░░░░░` 39% |
| 2026-11-02 | no latch in the MAC scrambler | 12.75 MHz | +0.55 | `████░░░░░░` 41% |
| 2026-11-13 | OSS CAD Suite 2026-11-12 | 13.07 MHz | +0.32 | `████░░░░░░` 42% |
| 2026-11-25 | register file in block RAM, `packet_handler` rewrite, `--tmg-ripup` | 22.28 MHz | **+9.21** | `███████░░░` 71% |
| 2026-11-26 | OSS CAD Suite 2026-11-26 (nextpnr#1943) | 24.22 MHz | +1.94 | `████████░░` 78% |
| 2026-11-26 | static placer | **24.54 MHz** | +0.32 | `████████░░` 79% |
| 2026-11-27 | TL taken over, before the SOC RX ring (static) | 19.46 MHz | −5.08 | `██████░░░░` 62% |
| 2026-11-27 | SOC RX ring, DLL fixes, four register cuts (router2) | 22.67 MHz | +3.21 | `███████░░░` 73% |
| 2026-11-30 | TX_NEG, RAM writes from flops (P5, P6); static + router2 the default | 24.34 MHz | +1.67 | `███████░░░` 78% |
| 2026-11-30 | COM/SKP decoded a clock early | 26.94 MHz | +2.60 | `████████░░` 86% |
| 2026-11-30 | flat (de)scrambler (P3) | 27.91 MHz | +0.97 | `████████░░` 89% |
| 2026-11-30 | ULX5M-M2 pins; MAC fixes #7, #8, #10 (`9b36212`) | 28.10 MHz | (new pins) | `█████████░` 90% |
| 2026-11-30 | TL P4, P7/P10, scrambler counts a clock early, LCRC check registered (P8), `stp_pos` copies (`8369528`) | 29.88 MHz | +1.78 | `█████████░` 96% |
| 2026-11-30 | LCRC difference registered (P8b), one-hot STP pick (`1cecc60`) | 31.00 MHz | +1.12 | `█████████░` 99%: 3 of 6 seeds pass, best 33.01 |
| 2026-11-30 | TL credit-overflow check registered | **32.42 MHz** | +1.42 | `██████████` 104%: 5 of 6 seeds pass, best 34.79 |
| 2026-12-02 | Burst PIO and MSI in the design | 31.34 MHz | (larger design) | `██████████` 100%: 4 of 6 seeds pass |
| 2026-12-02 | **the DMA too** (`PLUS_DMA = 1`, from here on) | 28.27 MHz | (larger design) | `█████████░` 90%: none passes |
| 2026-12-02 | `dma_csr` one register a clock, `dma_rx_split` from flops | 30.68 MHz | +2.41 | `██████████` 98%: 1 of 6 passes |
| 2026-12-02 | LTSSM flags not behind a state mux, `packet_handler` without an `int` division; nextpnr `2b23279` | 33.74 MHz | **+3.06** | `██████████` 108%: 12 of 12 pass, worst 31.62 |
| 2026-12-02 | LCRC's next step done ahead, TL header decoded into the queue RAM's spare bits, TL credits left in registers, flat scramble bits | **35.01 MHz** | +1.27 | `██████████` 112%: 12 of 12 pass, worst 31.88 |
| 2026-12-03 | the retry buffer for several TLPs ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)) | 33.43 MHz | −1.58 | `██████████` 107%: 11 of 12 pass, worst 31.11 |
| 2026-12-03 | BAR hits decoded into the queue RAM's spare bits, the DMA splitter's remainder in a register | **37.05 MHz** | **+3.62** | `██████████` 119%: 11 of 12 pass, worst 35.61; seed 2 does not route |
| 2026-12-03 | Max_Payload_Size 256 | 36.91 MHz | −0.14 (seed noise) | `██████████` 118%: 12 of 12 pass, worst 34.73 |
| 2026-12-08 | the default build (no CPU, no BAR2, no DMA), main `3471311` | 37.51 MHz | (other build) | `██████████` 120%: 12 of 12 pass, worst 33.34 |
| 2026-12-08 | the full build with 64-bit DMA addresses (`PLUS_DMA_ADDR64`), main `3471311` | 35.26 MHz | (other build) | `██████████` 113%: 11 of 12 pass, worst 25.61 (seed 4) |
| 2026-12-08 | the TX app queue writes without its `full` compare (`tlp_queue` `GUARD_FULL`, `8b8ff2e`), default build | **38.57 MHz** | +1.06 | `██████████` 123%: 12 of 12 pass, worst 35.78 |
| 2026-12-08 | ... the full build with 64-bit DMA addresses | 35.98 MHz | +0.72 | `██████████` 115%: 12 of 12 pass, worst 34.19 (seed 4: 25.61 before) |

From 2026-11-30 the figure is a mean over seeds, the static placer and router2: 3 seeds on the EVB pins, then 6 on the ULX5M-M2's, and 12 from 2026-12-02. One netlist spans up to 5 MHz between seeds, so a single seed says little; the closure criterion is a mean of at least 30.5 MHz over the seeds (met since `1cecc60`). For a bitstream, pick a seed that passes. The 2026-11-26 rows are tool gains on the 2026-11-25 netlist. The 2026-11-27 netlist before the ring is 12% smaller, yet 5 MHz slower; the cause is not isolated yet. Router2 gave 18.07 MHz on it, so the cuts are worth +4.6 MHz on router2.

### What helps

1. **An up-to-date nextpnr, the static placer and router2**: +3 MHz from its router2 of 2026-11-30 alone (in OSS CAD Suite 2026-12-09; [details](#nextpnr-built-from-master)) (`--placer static --router router2`, Goran Mahovlic's flow, `run-pnr.sh`'s default): about 5 min a seed, so 6 seeds take the time of one `--tmg-ripup` run (44 to 84 min). The static placer with `--tmg-ripup` gave +2.26 MHz over HeAP on the 2026-11-25 netlist.
2. **No asynchronous-read memories.** GateMate has no LUT RAM, so such a memory becomes flip-flops and wide muxes, all of which must be routed. Moving eduBOS5's register file to block RAM cut DFF from 1,490 to 466 and MX from 1,101 to 405.
3. **Fewer logic levels and lower fan-out.** Goran duplicates high-fan-out registers, decodes K symbols a clock early, and uses prefix ANDs, popcount trees, flat matrices and a CRC precomputed from the RAM output. He measures each change on its own, in a shift-register harness.
4. **Register cuts on the worst paths.** The `packet_handler` rewrite took the DLL off the worst path. On 2026-11-27, four more cuts ([logic depth](#logic-depth-2026-11-27)).
5. **Aim at the big blocks.** The DLL is 32% of the logic (2026-11-03). The LCRC is only about 6%, and its form hardly matters: 1,113 cells flat, 1,197 chained.

### Logic depth, 2026-11-27

Module names as of that date (`tlp_tx_arbiter` is now `tlp_tx`).

**nextpnr shows one critical path per clock.** Each fix only shows the next path, at 7 to 45 min a run; `--detailed-timing-report` gives net delays, not paths. We asked for N paths ([nextpnr#1953](https://github.com/YosysHQ/nextpnr/issues/1953)). Meanwhile we rank endpoints by LUT levels in the mapped netlist, as a proxy.

| Cut | Where | How |
|---|---|---|
| LCRC check | DLL `tlp_rx_buffer` | sequence and room checks computed for both `crc_ok` outcomes, then muxed |
| Duplicate check | DLL `tlp_rx_buffer` | the same, for the duplicate test |
| TX arbiter | TL `tlp_tx_arbiter` | credit verdict registered. Safe: a limit only grows, and our own consume drops that clock's verdict |
| RX handler | TL `tlp_rx_handler` | one register stage on the word and its header decode |

Depth fell from 24.5 to 17 levels, for 149 more flip-flops. Routed (router2): 18.07 to **22.67 MHz**.

**Still deepest:** the MAC scrambler and descrambler (17 levels), the DLL ring `write_ptr` (16.25, also the worst routed path), the TL `rx_dispatch` (16).

**No multicycle path here.** The RX handler's first-word decode also feeds single-cycle uses. Its deep path only exists when the first word is also the last, which a TLP never is: a false path, not a multicycle one. GateMate nextpnr has no multicycle constraint anyway ([nextpnr#1910](https://github.com/YosysHQ/nextpnr/issues/1910)).

**Faster SOC traffic found two DLL bugs**, both fixed: the retry ring counted the TLP being read against its descriptor limit and lost a clock between TLPs, and an Ack due while an Ack DLLP was going out was lost.

### Block RAM without read-first

**GateMate block RAM has no read-first mode.** `WR_MODE` is `NO_CHANGE` or `WRITE_THROUGH`, and SDP mode, the one a register file needs, has no `WRITE_THROUGH`. A memory that reads and writes in the same clock simulates read-first, so Yosys rebuilds that behaviour in fabric, and says so only in its debug log ("emulate read-first behavior"; [yosys#6566](https://github.com/YosysHQ/yosys/issues/6566)).

For eduBOS5's 32x32 register file, with two read ports, `synth_gatemate` gives:

| RTL | Besides 2 CC_BRAM_20K |
|---|---|
| `if (we) m[wa] <= d;`<br>`if (re) q <= m[ra];` | 72 DFF, 76 LUT |
| `(* no_rw_check *)` on `m` | none |
| `if (we) m[wa] <= d;`<br>`else if (re) q <= m[ra];` | 1 LUT |

**Use `else if`.** A write excludes the read in the same clock, so there is nothing to emulate, and simulation matches the hardware. `edubos5_rf.sv` does this; its core never reads while writing anyway.

**`(* no_rw_check *)` is only a band-aid.** It tells Yosys to ignore collisions, so on a collision the RTL simulates read-first while the hardware returns undefined data. We don't use it.

**A FIFO must read and write in one clock**, so `else` does not fit. There, read X on a collision: that is what the RAM does, so Yosys builds no logic and simulation matches the hardware (Yosys's own [pattern](https://yosyshq.readthedocs.io/projects/yosys/en/latest/using_yosys/synthesis/memory.html#synchronous-sdp-with-undefined-collision-behavior)):

```systemverilog
if (we) m[wa] <= d;
if (re) q <= (we & (wa == ra)) ? 'x : m[ra];
```

| 128x64 FIFO RAM, read and write every clock | Besides 1 CC_BRAM_40K |
|---|---|
| read-first, as written | 137 DFF, 74 LUT/MX |
| collision reads X | none |

**With byte enables, X per byte.** Yosys matches the collision condition by structure, byte lane by byte lane, so each lane must use the very enable its write uses. One condition for the whole word, such as "any byte written", is not recognised, and the read-first logic comes back without a word:

```systemverilog
for (int b = 0; b < 4; b++)
  q[8*b+:8] <= (wstrb[b] & (wa == ra)) ? 'x : m[ra][8*b+:8];
```

Here: the TL queues, the DLL's retry buffer and the SOC RAM read X on a collision, with a check that it never happens where the read is used (`a_buffer_rw`, `a_ram_rw`; in the TL queues such a word is not valid yet; Verilator turns X into a constant, so the checks catch what X would show); the SOC RAM per byte. The SOC RX window uses `else`.

**`run-lint.sh ram` checks it.** It flags every memory that Yosys maps to block RAM with read-first or transparency logic ([`run-lint-ram.py`](hw_build/run-lint-ram.py)).

### Gen2 on the A1

**A true Gen2 is hardly possible on the CCGM1A1.** Gen2 carries 4 Gb/s, which is 64 bits at 62.5 MHz or 128 bits at 31.25 MHz, end to end.

- **Routing is the main limit.** 62.5 MHz leaves about 6 to 8 logic levels per clock, at about 1.8 ns each, mostly wire. No PHY block reaches that even alone: Goran's best is 52.8 MHz.
- **Logic is the second limit.** A 128-bit datapath at 31.25 MHz does not fit. Goran's 128-bit PHY alone takes 81% of the CPEs, so a 128-bit DLL and TL would not fit beside it.

**A "fake Gen2" is possible.** Widen only the PIPE to 128 bits, and keep the DLL and TL at 64 bits behind a FIFO. That is Goran's `EERIE_W16`. The link trains at 5 GT/s but carries Gen1 throughput, 250 MB/s.

Its use is to test CC_SERDES training at 5 GT/s, not yet proven in silicon. On the ULX5M, the PLL path that 5 GT/s needs was already far worse than the current one when measured at 2.4 Gb/s.

### Router issues we reported

| Issue | What happens |
|---|---|
| [nextpnr#1732](https://github.com/YosysHQ/nextpnr/issues/1732) (our comment) | **Oscillation:** router2 never clears one overused wire, because two nets take it in turns |
| [nextpnr#1942](https://github.com/YosysHQ/nextpnr/issues/1942) | **Divergence:** overuse falls, then rises. Seed 2 bottoms at 1,770 (iteration 133) and climbs to 5,555. **Fixed for us** by [nextpnr#1943](https://github.com/YosysHQ/nextpnr/pull/1943) (OSS CAD Suite 2026-11-26): 65 iterations |
| [#28](https://github.com/chili-chips/openCologne-PCIE/issues/28) | our tracker for the divergence |

## Porting to other FPGAs

Everything above `pipe_if` is generic RTL: only `2.rtl/1.phy` and `2.rtl/2.pipe` are GateMate-specific. On another FPGA, put that vendor's SerDes behind a PIPE shim (receiver detection, PhyStatus, RxValid, electrical idle, reset sequencing) and feed the core 8 symbols per clock at 31.25 MHz (Gen1). A SerDes that gives 2 symbols at 125 MHz needs a 2-to-8 gearbox, with asynchronous FIFOs both ways, outside the core.

On Lattice ECP5 with the OSS CAD Suite (Yosys `read_slang`, nextpnr-ecp5), two netlist fixes go into the build script:

- memories without an initial value get `INITVAL = x`, which nextpnr-ecp5 cannot parse: `setundef -zero -params` on `TRELLIS_DPR16X4`;
- the DCU's default parameters come out as `"DONTCARE"`, which nextpnr cannot parse either: remove them from the netlist.

#### References:
- [GateMate FPGA Toolchain Installation, UG1002](../0.doc/0.Cologne-Chip/ug1002-GateMate-toolchain.May2026.pdf) by Cologne Chip, May 2026
- GateMate pin lists, from the DS1001 attachment, September 2026: [CCGM1A1](../0.doc/0.Cologne-Chip/gatemate-ccgm1a1-pinlist.csv), [CCGM1A2](../0.doc/0.Cologne-Chip/gatemate-ccgm1a2-pinlist.csv)
- nextpnr constraints: [general](https://github.com/YosysHQ/nextpnr/blob/master/docs/constraints.md), and the GateMate `.ccf` reader in nextpnr-himbaechel, [`ccf.cc`](https://github.com/YosysHQ/nextpnr/blob/master/himbaechel/uarch/gatemate/ccf.cc)
- [prjpeppercorn-test-cases](https://github.com/YosysHQ/prjpeppercorn-test-cases): open-flow GateMate test designs
- [Yosys](https://github.com/YosysHQ/yosys) with [slang](https://github.com/MikePopoloski/slang), and [nextpnr](https://github.com/YosysHQ/nextpnr) (himbaechel, GateMate): the tool flow; prebuilt in the [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build/releases), as UG1002 recommends
- [PeakRDL](https://github.com/SystemRDL): `MakefileCSR`, CSR RTL, headers and docs from `csr_build/csr.rdl`
- [openFPGALoader](https://github.com/trabucayre/openFPGALoader): loads the bitstream over JTAG, GateMate included
- [fpgacapZero](https://github.com/lcapossio/fpgacapZero) (fcapz) -- open-source, vendor-agnostic FPGA debug cores: embedded logic analyzer, embedded I/O, JTAG-to-AXI and JTAG-to-UART bridges.

-----------
#### End of Document
