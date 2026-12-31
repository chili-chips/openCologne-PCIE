# PHY

Everything below the PIPE interface: [`phy_top.sv`](phy_top.sv), which is our PIPE ([2.pipe](../2.pipe/README.md)) over one GateMate SerDes.

| Here | What |
|---|---|
| [`phy_top.sv`](phy_top.sv) | the PHY: `pipe_top` + one `ccfpga_serdes` |
| [`1.serdes-test.STANDALONE`](1.serdes-test.STANDALONE/README.md) | SerDes PRBS loopback on the GateMate EVB, tested on the board |
| `2.openSERDES_BFM` | git submodule: [openSERDES_BFM](https://github.com/chili-chips/openSERDES_BFM), the SerDes BFM (simulation) and `ccfpga_serdes.SYNTH.sv` (chip), in `1.gatemate/1.model` |

#### References:
- [gatemate-pipe](https://github.com/colognechip/gatemate-pipe) (`dll_test`), a repo Cologne Chip hosts: where our PIPE and MAC started. We rewrote both in December 2026.
- [GateMate datasheet, DS1001](https://colognechip.com/docs/ds1001-gatemate1-datasheet-latest.pdf) (copy: [November 2026](../../0.doc/0.Cologne-Chip/ds1001-GateMate-datasheet.Nov2026.pdf))
- Cologne Chip: [PHY/PIPE overview](0.doc/PIPE_overview.pdf), [PHY block diagram](0.doc/Physical_layer_block_diagram.pdf), [MAC overview](0.doc/MAC_Overview.pdf)
- [Unified PIPE Spec, Sept.2025, v7.1](0.doc/Intel.643108_PIPE_Arch_Spec_Rev_7_1.pdf)
- [Optimizing PCIE PIPE Power Management](https://www.synopsys.com/blogs/chip-design/optimizing-pcie-pipe-power-management.html)
- [TUSB1310A USB SuperSpeed PHY with PIPE](https://www.ti.com/product/TUSB1310A)
- [Mithro on SerDes](https://docs.google.com/presentation/d/e/2PACX-1vSgIGVCZtNt8RdifZXOLOJDDCj7g05zxr9WS2NjmQtM_E0GfZKCBYhASCto4eURL-86uNwJaXfo1qMC/pub?start=false&loop=false&delayms=3000#slide=id.g151286a907e_0_230)
- [Yumewatari (whitequark) PHY segments with rudimentary LTSSM](https://github.com/whitequark/Yumewatari/tree/master/yumewatari/gateware)

<div align="center">
  <img alt="PCIe physical layer sub-blocks" width="90%" src="0.doc/PHY-Layers.drawio.png">
</div>

<div align="center">
  <img alt="PCIe physical layer mapped onto GateMate" width="60%" src="0.doc/PHY-Layers-GateMate.drawio.png">
</div>

## phy_top

- **PCLK** is the SerDes PLL clock, `PLL_CLK_O`: 31.25 MHz at 2.5 Gb/s with the 64-bit PIPE. It also clocks the SerDes TX and RX cores.
- **Set up by parameters**, as on the chip. The fabric writes no registers. The SerDes and PLL run from reset (`SERDES_ENABLE`, `PLL_EN_ADPLL_CTRL`, `PLL_CONFIG_SEL`), the PLL at 2.5 Gb/s (`PLL_FCNTRL` 0x3A), the datapath 64 bits wide. COM may land in any byte of the word (`ALIGN_COMMA_WORD` 0), and `mac_rx` takes it there. The RX electrical-idle detector is on (`RX_EI_BIAS` 4).
- **The register file** runs on the board clock (`clk_reg` = `clk_aon`, 25 MHz on the ULX5M). So its own engines, such as the eye measurement, have a clock when JTAG drives them.
- **`pipe_top`** runs the SerDes resets and comma alignment, receiver detection, the power states (P1 in Detect, P0 otherwise), PhyStatus and RxStatus ([2.pipe](../2.pipe/README.md)).
- **`phy_rdy`** is the SerDes `TX_RESET_DONE_O`.

<div align="center">
  <img alt="GateMate SerDes block diagram" width="60%" src="0.doc/SerDes-BlockDiagram.png">
</div>

### Where it departs from PCIe 2.1

| What | Spec | Note |
|---|---|---|
| TX de-emphasis level not measured | 4.3.3 (-3.5 dB at 2.5 GT/s) | `phy_top` sets Goran Mahovlic's board-proven recipe (`TX_SEL_POST` 5, `TX_BRANCH_EN_POST` 12, `TX_AMP` 12); its dB is not measured. In electrical idle and receiver detection the swing is full (`TX_AMP_EI`, `TX_AMP_RXDET` 15): at 12 a Raspberry Pi CM5 host fails Detect |
| No clock tolerance compensation: `RX_CLKCOR_USE` stays 0, so the RX buffer adds or removes no SKP | 4.2.7 | not needed with the common REFCLK ([why](../2.pipe/README.md#clock-tolerance-compensation)). Two separate oscillators would over- or underflow the RX buffer: at +300 ppm every 0.1 ms ([what then](../2.pipe/README.md#when-the-serdes-does-not-do-its-part)) |
| RxStatus only 000, 011 (receiver detected), 100 (decode error), 111 (disparity error) | PIPE | the RX buffer error restarts the buffer in `pipe_top` instead |
| Power states P0 and P1 only | 4.2.6 | no L0s, L1, L2 |
| 2.5 GT/s, x1 | 4.2.6.4.2 | no speed change |

**SerDes settings and TX_NEG** ([#35](https://github.com/chili-chips/openCologne-PCIE/issues/35)). The analog setup is Goran Mahovlic's recipe (PLL, RX equalizer and AFE, CDR, TX driver), proven on the ULX5M-M2 with a Raspberry Pi CM5 at 2.5 GT/s.

Two settings came from the boards. The first depends on the card: the floor of the PLL calibration's charge pump (`PHY_BISC_CP_MIN` in [`top_pkg`](../top_pkg.sv), x8). On the ulx5-PCIe-1x card in a CM5, Goran saw the bad loads settle low, at 32 to 57 (5 of 27 loads clean). A floor of 64 (8) gave 35 of 35 clean loads, and a BER below 9.8e-14 under DMA on one 4.2 h load. So 8 is the default, and the ceiling too: the charge pump is pinned at 64. JTAG can set both at run time, then restart the PLL. The ULX5M-M2 was proven with 4 on a CM5, and ran clean with 8 against openPCIE's Artix-7 RC. A GateMate-to-GateMate pair did better with 4.

The second depends on the host: the integral gain of the PLL's loop filter (`PHY_PLL_CI`). On openPCIE's backplane, whose REFCLK has a -0.5 % spread, the link had bit errors both ways with 1. With 4, the default now, it ran 34 minutes without one ([the sweep](../../6.test/2.a7rc-tests/README.md#phy-settings)).

nextpnr does not time the `CC_SERDES` ports. So the TX inputs (data, K flags, disparity mode, `tx_elec_idle`, `tx_detect_rx`) come from falling-edge flops. They settle half a clock before the SerDes samples, wherever they are placed. Without them, L0 on the board depended on placement (5 of 10 loads); with them, every load came up. Both fixes are Goran's.

**The CC_SERDES clock correction cannot do PCIe.** It adds or drops whole datapath words, removes only when two correction words come in a row, and inserts by repeating the word before. PCIe sends one SKP ordered set every 1180-1538 symbols, at any offset in the word, and needs single SKP symbols added or dropped. So turning `RX_CLKCOR_USE` on would not help, at 16, 32 or 64 bits. Separate reference clocks would need a soft FIFO in the fabric, on the recovered clock (`RX_CLK_O`). We don't need one: the clocks are synchronous ([#26](https://github.com/chili-chips/openCologne-PCIE/issues/26), closed).

**Board requirement:** the SerDes reference is the connector's 100 MHz REFCLK (slot, M.2, OCuLink), not a local oscillator. Still to check on the board: its HCSL level and coupling into `CC_SERDES`. Spread spectrum (up to -5000 ppm at 30-33 kHz): clean with `PHY_PLL_CI` 4 on the A7RC backplane ([#82](https://github.com/chili-chips/openCologne-PCIE/issues/82), [6.test](../../6.test/2.a7rc-tests/README.md#phy-settings)). Still to confirm: both settings with SSC off, and 4 on the CM5 and PC hosts.

--------------------
## Lane polarity: the P and N swaps

A lane is a differential pair, P and N. Keeping P on P from pin to pin often means crossing the pair on the board: two vias and their stubs on a 2.5 or 5 Gb/s line. On the openPCIE backplane we routed every P to P anyway, at the cost of crossings like 1 to 5 below ([openPCIE 1.pcb](https://github.com/chili-chips/openPCIE/tree/main/1.pcb#the-p-and-n-swaps)).

<div align="center">
  <img alt="P and N crossings on a PCB" width="50%" src="0.doc/PCIE-P-and-N-swaps.png">
</div>

The GateMate SerDes makes these crossings unnecessary:

- **RX:** every PCIe receiver must take a swapped pair (Base 2.1, 4.2.4.4). Our MAC finds inverted TS1/TS2 in Polling and drives PIPE `RxPolarity`. `phy_top` passes it to `rx_polarity_i`, and the SerDes inverts the incoming bits (DS1001 Table 2.49). No fabric logic, no board change.
- **TX:** PCIe never inverts on transmit, but `tx_polarity_i` (DS1001 Table 2.35) can undo a pair swapped on the board, one static setting per board. `phy_top` ties it to 0 today.

So a GateMate board can route each pair the short way.

--------------------
## Open-source SerDes simulation model

The submodule `2.openSERDES_BFM` is the open-source **SerDes BFM**, at the level of Cologne Chip's `ccfpga_serdes`, with `ccfpga_serdes.SYNTH.sv` for the chip. `phy_top` has one SerDes instance; the file list picks the file. What it models, its settings and its own tests: [openSERDES_BFM, Target 1: GateMate](https://github.com/chili-chips/openSERDES_BFM/blob/main/1.gatemate/README.md).

| flow | result |
|---|---|
| PIPE alone (`2.pipe/sim/run-pipe.sh`) | PASSED |
| DLL, MAC, PIPE and SerDes, two link partners (`4.dll/sim/run-dll-phy.sh`) | PASSED, also with `--inject=stp` or `end` ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3) fixed); see [4.dll/sim](../4.dll/sim/README.md) |

--------------------
## ccfpga_serdes I/O

All 84 ports of `ccfpga_serdes`, by function, with their `CC_SERDES` pins: [openSERDES_BFM, ports](https://github.com/chili-chips/openSERDES_BFM/blob/main/1.gatemate/1.model/README.md#ports).

## ccfpga_serdes parameters

All 117 parameters, their defaults and what the BFM models: [openSERDES_BFM, parameters](https://github.com/chili-chips/openSERDES_BFM/blob/main/1.gatemate/1.model/README.md#parameters).

### DS1001, vendor model, BFM and SYNTH wrapper

Where the datasheet, the vendor model, our BFM and the SYNTH wrapper differ (ports, parameters, defaults) is listed with the model, in [openSERDES_BFM](https://github.com/chili-chips/openSERDES_BFM/blob/main/1.gatemate/README.md#ds1001-vendor-model-bfm-and-synth-where-they-differ).

What matters here: `phy_top` sets `RX_EI_BIAS = 4` and `PLL_SET_OP_LOCK = 0`. Left unset, simulation and chip would differ. The BFM's RX electrical-idle detector would run (4, as DS1001), while the chip gets the Yosys default (0, detector off). And `rx_ei_en_o` is the PIPE's `RxElecIdle`.

--------------------
#### End of Document
