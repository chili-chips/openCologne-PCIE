# PIPE

## Sources
One module, [`pipe_top`](pipe_top.sv), with its types in [`pipe_pkg`](pipe_pkg.sv) and its interface to the MAC in [`pipe_if`](pipe_if.sv). Like [`3.mac`](../3.mac), it started in [gatemate-pipe](https://github.com/colognechip/gatemate-pipe) (`dll_test`). We wrote it anew in December 2026.

## Description
The **PHY Interface for the PCI Express Architecture (PIPE)** sits inside the physical layer, between the Media Access Control (MAC) and the Physical Coding Sublayer (PCS). It keeps the soft-core RTL apart from the FPGA's SerDes, so a port to another FPGA touches only what is below it.

<div align="center">
  <img alt="Position of the PIPE layer in the PCIe stack" width="50%" src="../1.phy/0.doc/PHY-Layers-GateMate.drawio.png">
</div>

## The Interface
The datapath is 64 bits, 8 symbols a PCLK. PCLK is the SerDes PLL's clock at the word rate, 31.25 MHz at 2.5 GT/s. The data go straight through: the SerDes does the 8b/10b coding and the search for COM.

<div align="center"><img alt="PIPE as built, 64 bits: the MAC-side pipe_if signals; pipe_top with the power states and receiver detection, RxValid, and the TX and RX paths; CC_SERDES with its PLL, PLL_CLK_O as PCLK through a CC_BUFG, and its dedicated serial and REFCLK pins" src="./0.doc/PIPE_Interface.drawio.png" width="90%"></div>

`pipe_top` takes these as the members of `pipe_if.phy pipe`; `clk` is a plain port.

- `pclk`: the clock of MAC and PHY.
- `tx.data[63:0]`, `tx.kcode[7:0]` (`pipe_sym_t`, PIPE TxData/TxDataK): the symbols to send, and per symbol whether it is a control (K) symbol.
- `rx.data[63:0]`, `rx.kcode[7:0]` (`pipe_sym_t`, PIPE RxData/RxDataK): the symbols received, and their K flags.
- Command:
    - `reset_n`: PIPE Reset#, asynchronous, for the SerDes.
    - `power_down[1:0]`: the power state. **00 = P0, 01 = P0s, 10 = P1, 11 = P2**.
    - `tx_elec_idle`: puts the transmitter in electrical idle.
    - `tx_detect_rx`: receiver detection, in P1. No loopback in P0.
    - `rx_polarity`: inverts the received bits.
- Status:
    - `phy_status`: a power state change or a receiver detection is done.
    - `rx_elec_idle`: the line from the host is electrically idle.
    - `rx_valid`: symbol lock for 8 clocks, and an RX buffer that is all right. A word with it low reaches the DLL as a Receiver Error.
    - `rx_status[2:0]`: the receiver's status. This PHY reports only 000, 011, 100 and 111 ([code by code](#clock-tolerance-compensation)).

## Power states in PIPE Interface and their relation to power states in LTSSM
We use two of the four: **P0**, the line in use, and **P1**, the PHY powered off. P1 in Detect, P0 in every other state. The full LTSSM, with all four PIPE power states, against ours: [LTSSM](../3.mac/README.md#ltssm).

## When the SerDes does not do its part
`pipe_top` covers for the SerDes when it lets the MAC down:

| What | Then |
|---|---|
| Receiver detection: the SerDes never says it is done | after 33 µs the answer is "detected" ([#53](https://github.com/chili-chips/openCologne-PCIE/issues/53)). If nobody is there, Polling times out after 24 ms and the LTSSM asks again |
| The SerDes' own RX elastic buffer over- or underflows | its data is undefined until its reset, so it gets one, as often as it takes ([#52](https://github.com/chili-chips/openCologne-PCIE/issues/52)). `rx_valid` is low for 1.8 µs; those words reach the DLL as Receiver Errors (`mac_rx` `rx_err`), and the DLL replays what was lost, and the link counters count it. It should not happen on a common REFCLK |
| The equalizer adapted to a line nobody drove (from reset, or after 2 µs of electrical idle) | 8 µs after the signal comes, the EQA reset: it adapts again, then the CDR, PCS and buffer resets follow. Not with symbol lock by then: the reset would drop a good lock, and a Recovery caught in Recovery.Idle waits out its 2 ms timeout (4.2.6.4.4) |
| Symbol lock on a wrong boundary (a false COM from a bit error, while COM alignment was on) | 4 words with errors within 16 clocks, with symbol lock: it looks for COM again, for 1024 clocks. A COM on the right boundary changes nothing |
| No symbol lock with a signal on the line | after 131 µs the CDR reset, and again every 131 µs, so the receiver is not deaf until the LTSSM gives up |
| The SerDes idles its pins at once (`TX_ELEC_IDLE_I`), while a word takes 4.5 clocks through its TX buffer and serializer | in P0, `tx_elec_idle` waits: 5 clocks to idle, 4 back; on the way to P1 too, PhyStatus once the line is idle. Every word the MAC gave before it goes out, the EIOS last (PIPE 7.1 Table 6-5, 8.19; PCIe 2.1 4.2.4.2), and the line wakes with the first new word. Without the wait, the last 36 symbols were lost: the EIOS (Hot Reset, Disabled, L1) and the END of the DLLP before it |

Test: [`sim/tb_pipe.sv`](sim/tb_pipe.sv), `bash run-pipe.sh`. On the serial line, with a REFCLK of its own for the endpoint: `make EP=rtl IFACE=serial PPM=300` in [5.sim](../../5.sim/README.md).

## Clock tolerance compensation
**Not needed: our clocks are synchronous.** Both ends run on the slot's common REFCLK, so their bit clocks have the same frequency and differ only in phase (Base 2.1, 4.3.7.2). The `CC_SERDES` RX buffer absorbs the phase. So no elastic buffer, and no SKP added or removed ([#26](https://github.com/chili-chips/openCologne-PCIE/issues/26), closed).

**Not supported:** separate REFCLKs (up to 600 ppm apart, 4.3.7, 4.2.7) and spread spectrum without a shared clock (4.3.7.1). A board must route the host's REFCLK to the SerDes ([#36](https://github.com/chili-chips/openCologne-PCIE/issues/36)). The `CC_SERDES` clock correction [cannot do PCIe](../1.phy/README.md#where-it-departs-from-pcie-21) anyway.

**SKP all the same.** The sender schedules a SKP Ordered Set (COM and three SKP) every 1180 to 1538 symbol times (4.2.7.1); a receiver must take one to five SKP (4.2.7.2). We do both, for the host's sake:

| Part | Today |
|---|---|
| TX: SKP Ordered Sets | ✅ [`mac_tx`](../3.mac/mac_tx.sv): one due every 148 words (1184 symbol times), sent in the first word without a packet; the DLL leaves a word free after a TLP for it ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)). In L0: one SKP Ordered Set and four Idle data symbols; outside L0: two SKP Ordered Sets ([#7](https://github.com/chili-chips/openCologne-PCIE/issues/7)). So the host's elastic buffer has what it needs |
| RX: one to five SKP | ✅ [`mac_rx`](../3.mac/mac_rx.sv) finds COM + SKP at any symbol of a word, and the descrambler holds on every SKP; [`tb_mac`](../3.mac/sim/tb_mac.sv) sends one to five at random places |
| RX: SKP watchdog | ✅ no SKP for 128 µs in L0: Recovery ([3.mac](../3.mac/README.md#a-receiver-gone-deaf-in-l0)) |
| RX: elastic buffer | not needed with a common REFCLK: the `CC_SERDES` RX buffer aligns the phase, clock correction off (`RX_CLKCOR_USE` 0). With `PPM=+300` in [5.sim](../../5.sim/README.md#make-options) the link holds: the RX buffer slips and is reset each time ([#52](https://github.com/chili-chips/openCologne-PCIE/issues/52)) |

**RxStatus, code by code** (PIPE 7.1, Table 6-8):

| Code | Means | Our PHY | The MAC / DLL | With an elastic buffer |
|---|---|---|---|---|
| 000 | data OK (P0); no receiver (P1) | ✅ | | |
| 001 | one SKP added | never | ignored: harmless, the MAC takes any SKP count | the same; a link counter could count it |
| 010 | one SKP removed | never | ignored | the same |
| 011 | receiver detected (P1) | ✅ | Detect.Active to Polling | |
| 100 | 8b/10b decode error (and maybe a disparity error) | ✅, and the symbol becomes EDB, a K symbol | `mac_rx` `rx_err`: a Receiver Error in the DLL ([`rx_framer`](../4.dll/rx_framer.sv)); link counters | |
| 101 | elastic buffer overflow | never: the SerDes flag goes to `rx_buf_err` instead; the buffer is reset and `rx_valid` is low for 1.8 µs ([above](#when-the-serdes-does-not-do-its-part), [#52](https://github.com/chili-chips/openCologne-PCIE/issues/52)) | words with `rx_valid` low: Receiver Errors in the DLL (`mac_rx` `rx_err`); link counters; the DLL replays what was lost | into RxStatus. A Link Error (Base 2.1, 4.2.4.6); making it a Receiver Error is optional |
| 110 | elastic buffer underflow | never: as 101 | as 101 | as 101 |
| 111 | disparity error, unless reported with 100 | ✅ | as 100 | |

## Where it departs from PCIe 2.1

| What | Base 2.1 | Issue |
|---|---|---|
| Common REFCLK only, by design: no [clock tolerance compensation](#clock-tolerance-compensation) for separate reference clocks | 4.2.7 | [#26](https://github.com/chili-chips/openCologne-PCIE/issues/26) |
| P0 and P1 only: no P0s or P2 (so no L0s or L2); the MAC has no L1 either | 4.2.6 | |
| One lane, 2.5 GT/s | 4.2.6.3, 4.2.6.4 | |

The MAC's own list: [3.mac](../3.mac/README.md#where-it-departs-from-pcie-21).

## References
- [PIPE Specs, Sept. 2025, v7.1](https://cdrdv2-public.intel.com/643108/643108_PIPE_Arch_Spec_Rev_7_1.pdf)
- [Philipp Ledüc's Masterthesis](https://opus.bsz-bw.de/fhdo/frontdoor/index/index/year/2021/docId/3076)
- [Optimizing PCIe PIPE Interface Power Management](https://www.synopsys.com/blogs/chip-design/optimizing-pcie-pipe-power-management.html)

--------------------
#### End of Document
