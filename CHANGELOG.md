# Changelog

What changed for users, release by release. Issues: `#N` in this repo.

## v0.2 (unreleased; v0.2-rc1 at `1762a03`)

131 commits since v0.1 (2026-11-14).

### New

- **Burst PIO on BAR2**, in hardware: 4 KB block RAM aliased over the 64 KB BAR (2 `RAM_HALF`), full packets ([2.rtl](2.rtl/README.md#burst-pio-bar2-in-hardware)). BAR2 is 64-bit prefetchable when it is only RAM, so Linux user space can map it write-combined.
- **MSI**: one vector, 64-bit.
- **DMA**: LitePCIe's DMA, ported to SystemVerilog, its register map kept: its Linux driver and `dma_test` run unchanged ([8.dma](2.rtl/8.dma/README.md), #14). Completion Timeout (#45), Max_Payload_Size 256, optional 64-bit addresses (`PLUS_DMA_ADDR64`).
- **No CPU by default**: `hw_pio` answers BAR0 in hardware, `msi_doorbell` sends the MSI. The CPU and its firmware are an option (`PLUS_EDUBOS5`). All options in `top_pkg` ([README](README.md#build-options-size-and-utilization)).
- **Link counters** in a Vendor-Specific capability: errors, retrains, replays (#27); five 16-bit counters that wrap (revision 4), and `ep-link-test` fails when one grows and prints a bound of the EP's receive BER (#66).
- **Hot Reset and Disabled** from the host.
- **DLL retry buffer** for several TLPs: EP to host 3 times faster (#42).
- **Artix-7 RC test**: one command loads our EP and openPCIE's Root Complex, runs PIO, Burst PIO and DMA between them, and says PASS or FAIL ([6.test/2.a7rc-tests](6.test/2.a7rc-tests/README.md)).
- **Demos between two PCs**: a picture, a game, or a page to draw on, made on the Root Complex's PC and shown on the endpoint's, with only PCIe between them ([demos](6.test/2.a7rc-tests/README.md#demos)). `PLUS_DMA_SPI` reads the bytes out of the GateMate on its JTAG pins.

### Changed

- **PIPE, MAC, DLL and the TL rewritten**: fewer modules, about half the cells. The full build fell from 29,290 to about 19,000 `CPE_LT`.
- **Timing met** on every build: the full build at 36.2 MHz, the mean of seeds 1-5, all pass (target 31.25; [4.build](4.build/README.md#timing-closure-difficulties), #15).
- **ULX5M-M2** is the default board (`top.M2.ccf`).
- **PHY**: SerDes TX inputs from falling-edge flops (TX_NEG, #35); full TX swing in idle and Detect; electrical idle after the last word (no cut EIOS); an RxElecIdle synchronizer.
- **eduBOS5** `81ff25e`: the 3-state core, register file in block RAM (#41), no multicycle paths; stores wait for their `rdy`; its bus is eduBOS5's `soc_if`.
- **One source list**, `2.rtl/top.filelist`, for every flow.

### Fixed

Link and protocol fixes found by the host model and its checker: replay timer and Receiver Errors (#3), back-to-back TLPs (#4), InitFC (#5), SKP interval (#6), ordered sets in training (#7, #8), Recovery from L0 (#9), Disable Scrambling (#10), PhyStatus (#12), Device Status errors (#13), nullified TLPs (#29), retry buffer flush (#32), Idle data (#33), timeouts in Recovery (#34, #46, #48, #49), lost Ack after Recovery (#37), one Nak until a good TLP (#44), SerDes RX buffer reset (#52), receiver detection limit (#53), DMA only with Bus Master Enable (#55).

### Verification

- **Host model:** openPCIE's Artix-7 RC model with a spec checker, 124 PCIe Base 2.1 rules (106 in the default lite profile); line noise, PERST#, Hot Reset; mutants of the EP model.
- **Simulators:** Verilator and Icarus run our EP RTL with the same results; JanusHDL runs the EP model.
- **Regression:** also cocotbext-pcie's Root Complex on our TL, and our EP behind the Artix-7 hard macro on XSIM ([5.sim](5.sim/README.md#sanity-and-regression)).
- **Lint:** checkrtl (clock and reset domain crossings), LintCrux, svlint, Verible format; `run-leq.sh` for whole-design equivalence.

### On the board

- Raspberry Pi CM5 host, ULX5-PCIe-1x card on the host's REFCLK: PIO, BAR2 write-combined and DMA traffic, 59 loads, no data corruption; its line errors fixed (#58). 64-bit DMA (`PLUS_DMA_ADDR64`) runs without the 32-bit overlay.
- openPCIE's Artix-7 Root Complex, ULX5M-M2 card, Direct, Gen1 x1: PIO, Burst PIO and DMA (219.2 MB/s to the host, 222.3 from it), 34 minutes without a link error, and the three demos ([6.test](6.test/README.md#interoperability-with-artix7-rc)). New in `top_pkg`: `PHY_PLL_CI`, the SerDes PLL's integral gain, 4 by default for a REFCLK with spread spectrum (#82).

## v0.1 (2026-11-14)

First release: the soft EP stack (PIPE, MAC/LTSSM, DLL, TL, SOC with eduBOS5), firmware PIO on BAR0, simulated end to end.

--------------------
#### End of Document
