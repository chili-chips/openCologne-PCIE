# TRN Bridge

`trn_bridge` connects the TL to the SOC. It turns the TL's TLP interfaces (`trn_tx_if`, `trn_rx_if`) into two 64-bit AXI-Stream streams (`axis_if`), as the AXI wrapper of AMD's `PCIE_2_1` does. It comes from [openPCIE](https://github.com/chili-chips/openPCIE), where it sits on `PCIE_2_1`. Here it is cut to what this core uses:
- The clock port is `clk`, our PCLK (`clk62m5` in openPCIE).
- `m_axis_rx` carries `tdata`, `tvalid` and `tlast`. `tkeep` is all ones, even on a last beat with one DW, and `tuser` is 0. The SOC reads neither: it takes the length from the header. This departs from AXI-Stream and UG477.
- No `rsof`, `rem`, BAR hit, error forward or `link_up`. The throttle counts beats (`free_words`), not TLPs (`tbuf_av`).
- No padding of a TLP that DL_Down cuts short, and no drop of the SOC's TLP on DL_Down. `pcie_core` resets the bridge and the SOC with the link instead.
- The throttle has no ECRC gap and no PM L1 pause, as there is no ECRC and no power management. It drives `s_axis_tx.tready` itself.

| File | What it is |
|---|---|
| [`trn_top.sv`](trn_top.sv) | the top: `trn_rx`, `trn_tx` and `trn_tx_throttle` |
| [`trn_rx.sv`](trn_rx.sv) | TRN RX to `m_axis_rx`: DW order; `tkeep` all ones, `tuser` 0 |
| [`trn_tx.sv`](trn_tx.sv) | `s_axis_tx` to TRN TX |
| [`trn_tx_throttle.sv`](trn_tx_throttle.sv) | holds the SOC back between TLPs while the TL's TX buffer lacks room for a largest TLP (`free_words`) |
| [`axis_if.sv`](axis_if.sv) | the AXI-Stream interface to the SOC |

`trn_tx_if`, `trn_rx_if` and `cfg_if` live in [5.tlp](../5.tlp), on the TL's user side. Byte and DW order: [5.tlp](../5.tlp/README.md#byte-order).

Here are the same TLPs on both sides of `trn_bridge`:

<div align="center"><img alt="TLPs on TRN: MWr32, MRd32 and CplD in 64-bit beats, header DW0 in [63:32], eof on the last beat" src="../5.tlp/0.doc/trn_format.drawio.png" width="70%"></div>
<div align="center"><img alt="The same TLPs on axis_if: header DW0 in [31:0], tlast and tkeep on the last beat" src="./0.doc/axis_if_format.drawio.png" width="70%"></div>

The TL bench tests it: [`5.tlp/sim/run-tl.sh`](../5.tlp/sim/run-tl.sh) ([Simulation](../5.tlp/README.md#simulation)).

--------------------
#### End of Document
