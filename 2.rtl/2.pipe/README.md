# PIPE

## Sources
One module, [`pipe_top`](pipe_top.sv), with its types in [`pipe_pkg`](pipe_pkg.sv) and its interface to the MAC in [`pipe_if`](pipe_if.sv). It started as [Cologne Chip's gatemate-pipe](https://github.com/colognechip/gatemate-pipe) (`dll_test`), as [`3.mac`](../3.mac) and [`4.dll`](../4.dll) did, and was written anew in December 2026.

## Description
The **PHY Interface for the PCI Express Architecture (PIPE)** is part of the physical layer, between the Media Access Control (MAC) Layer and the Physical Coding Sublayer (PCS). It separates the soft-core RTL from the FPGA-specific SerDes, which reduces effort and eases porting to other FPGA vendors and platforms.

<div align="center">
  <img alt="Position of the PIPE layer in the PCIe stack" width="50%" src="../1.phy/0.doc/PHY-Layers-GateMate.drawio.png">
</div>

## The Interface
The datapath is 64 bits, 8 symbols a PCLK. PCLK is the SerDes PLL's clock at the word rate, 31.25 MHz at 2.5 GT/s. The data go straight through: the SerDes does the 8b/10b coding and the search for COM.

<div align="center"><img alt="PIPE as built, 64 bits: the MAC-side pipe_if signals; pipe_top with the power states and receiver detection, RxValid, and the TX and RX paths; CC_SERDES with its PLL, PLL_CLK_O as PCLK through a CC_BUFG, and its dedicated serial and REFCLK pins" src="./0.doc/PIPE_Interface.drawio.png" width="90%"></div>

`pipe_top` takes these as the members of `pipe_if.phy pipe`; `clk` is a plain port.

- `pclk`: Parallel Interface clock to synchronize MAC and PHY layer.
- `tx.data[63:0]`, `tx.kcode[7:0]` (`pipe_sym_t`, PIPE TxData/TxDataK): transmitted symbols and, per symbol, whether it is a control (K) symbol.
- `rx.data[63:0]`, `rx.kcode[7:0]` (`pipe_sym_t`, PIPE RxData/RxDataK): received symbols and their K flags.
- Command:
    - `reset_n`: PIPE Reset#, asynchronous, for the SerDes.
    - `power_down[1:0]`: Power states. **00 = P0, 01 = P0s, 10 = P1, 11 = P2**.
    - `tx_elec_idle`: Set the SerDes in Electrical Idle state.
    - `tx_detect_rx`: receiver detection, in P1. No loopback in P0.
    - `rx_polarity`: Invert the polarity of the received data if set.
- Status:
    - `phy_status`: Indicate successful Power State change or finished Receiver Detection.
    - `rx_elec_idle`: Detection of Electrical Idle on receiving lines.
    - `rx_valid`: symbol lock for 8 clocks, and an elastic buffer that is all right.
    - `rx_status[2:0]`: Status of the receiver (Description in Table below).

| RxStatus        | Description           |
| --------------- |:---------------------|
| 000             | Received Data OK (P0), <br>Receiver not detected (P1)         |
| 001             | SKP added              |
| 010             | SKP removed              |
| 011             | Receiver detected (P1)              |
| 100             | 8b/10b Error and optionally <br>Disparity Error              |
| 101             | Elastic Buffer Overflow              |
| 110             | Elastic Buffer Underflow              |
| 111             | Disparity Error. Unused if <br>reported together with <br>8b/10b Error (100)              |

This PHY reports only 000, 011, 100 and 111. SerDes clock correction is off (`RX_CLKCOR_USE` left at 0 in `phy_top.sv`, as in Cologne Chip's wrapper): the RX elastic buffer only aligns phase, never adds or removes SKP, so 001 and 010 never occur; its overflow/underflow flag goes to the link counters (`pipe.rx_buf_err`), not into RxStatus, so neither do 101 and 110.

## Power states in PIPE Interface and their relation to power states in LTSSM
Only two power states are supported: **P0**, normal operation on the line, and **P1**, the PHY powered off. Their relation to the LTSSM states:

P1 in Detect, P0 in every other state. The full LTSSM, with all four PIPE power states, against ours: [LTSSM](../3.mac/README.md#ltssm).

## When the SerDes does not do its part
| What | Then |
|---|---|
| Receiver detection: the SerDes never says it is done | after 33 µs the answer is "detected" ([#53](https://github.com/chili-chips/openCologne-PCIE/issues/53)). If nobody is there, Polling times out after 24 ms and the LTSSM asks again |
| The SerDes' own RX elastic buffer over- or underflows | its data is undefined until its reset, so it gets one, as often as it takes ([#52](https://github.com/chili-chips/openCologne-PCIE/issues/52)). `rx_valid` is low for 1.8 µs, what was lost meanwhile is replayed, and the link counters count it. It should not happen on a common REFCLK |
| The equalizer adapted to a line nobody drove (from reset, or after 2 µs of electrical idle) | 8 µs after the signal comes, the EQA reset: it adapts again, then the CDR, PCS and buffer resets follow |
| Symbol lock on a wrong boundary (a false COM from a bit error, while COM alignment was on) | 4 words with errors within 16 clocks, with symbol lock: it looks for COM again, for 1024 clocks. A COM on the right boundary changes nothing |
| No symbol lock with a signal on the line | after 131 µs the CDR reset, and again every 131 µs, so the receiver is not deaf until the LTSSM gives up |
| The SerDes idles its pins at once (`TX_ELEC_IDLE_I`), while a word takes 4.5 clocks through its TX buffer and serializer | in P0, `tx_elec_idle` waits: 5 clocks to idle, 4 back; on the way to P1 too, PhyStatus once the line is idle. The words the MAC gave before it, the EIOS last, all go out (PIPE 7.1 8.16, 8.19; PCIe 2.1 4.2.4.2), and the line wakes with the first new word. Without it, the last 36 symbols were lost: the EIOS (Hot Reset, Disabled, L1), and the END of the DLLP before it |

Test: [`sim/tb_pipe.sv`](sim/tb_pipe.sv), `bash run-pipe.sh`; on the serial line, with a REFCLK of its own for the endpoint, `make EP=rtl IFACE=serial PPM=300` in [5.sim](../../5.sim/README.md).

## Where it departs from PCIe 2.1

| What | Base 2.1 | Issue |
|---|---|---|
| No clock tolerance compensation: no SKP added or removed on RX, so the ±300 ppm of separate reference clocks is not absorbed; both ends need the common REFCLK of the slot | 4.2.7 | |
| P0 and P1 only: no P0s or P2 (so no L0s or L2); the MAC has no L1 either | 4.2.6 | |
| One lane, 2.5 GT/s | 4.2.6.3, 4.2.6.4 | |

The MAC's own list: [3.mac](../3.mac/README.md#where-it-departs-from-pcie-21).

## References
- [PIPE Specs, Sept. 2025, v7.1](https://cdrdv2-public.intel.com/643108/643108_PIPE_Arch_Spec_Rev_7_1.pdf)
- [Philipp Ledüc's Masterthesis](https://opus.bsz-bw.de/fhdo/frontdoor/index/index/year/2021/docId/3076)
- [Optimizing PCIe PIPE Interface Power Management](https://www.synopsys.com/blogs/chip-design/optimizing-pcie-pipe-power-management.html)

--------------------
#### End of Document
