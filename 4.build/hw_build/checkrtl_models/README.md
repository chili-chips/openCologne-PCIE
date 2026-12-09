<!--
SPDX-FileCopyrightText: 2026 Chili.CHIPS

SPDX-License-Identifier: BSD-3-Clause
-->

# Models for checkrtl

[checkrtl](https://github.com/chipsalliance/uhdm2rtlil/tree/main/src/plugins/checkrtl) checks clock and reset domain crossings on RTL. A hard macro is a black box to it: a clock it makes has no known source, and a crossing into or out of it is not seen. Here such a primitive gets a small plain-RTL model. The checker needs no change: it reads the model as it reads the rest of the design. The method and the scripts are those of wireguard-fpga and eduBOS5.

The `checkrtl` phase of [`run-lint.sh`](../run-lint.sh) puts these models in place of the black boxes, with the plugin's own pass ([`checkrtl_models`](https://github.com/chipsalliance/uhdm2rtlil/blob/main/src/plugins/checkrtl/docs/models.md)), after `read_slang` and before `hierarchy`:

```
checkrtl_models -dir checkrtl_models -one-clock-file checkrtl_models/one-clock.txt
```

It loads `<module>.sv` from `-dir` for each black box of that name, and makes a clocked shell of each block in `one-clock.txt` (none yet). The models are for lint only, never for synthesis or simulation. The stubs (ports, parameters) come from the Yosys GateMate library (`gatemate_bb` in [`sources.sh`](../sources.sh)).

## Models

| Block | Model | What it makes visible |
|---|---|---|
| `CC_SERDES` | [`CC_SERDES.sv`](CC_SERDES.sv) | `PLL_CLK_O` (PCLK) as the SerDes PLL clock; the reference and recovered clocks inside; `TX_CLK_I` samples the TX pins; `RX_EI_EN_O` comes from the reference clock; the RX control pins (polarity, comma alignment, decoder, PRBS) are sampled on `RX_CLK_I`, then synchronized into the recovered clock, 2 flops each; the RX outputs and receiver detection come out on `RX_CLK_I`; each reset pin asserts a synchronizer of the clock it resets; `TX_RESET_DONE_O` and `RX_RESET_DONE_O` are `TX_CLK_I` and `RX_CLK_I` flops that fall at once with `PLL_RESET_I` (DS1001 2.5.3); `RX_POWER_DOWN_N_I` goes to the analog part, no flop |
| `CC_FIFO_40K` (`PLUS_DMA`) | [`CC_FIFO_40K.sv`](CC_FIFO_40K.sv) | push and pop on their clocks (`SYNC`: both on `A_CLK`), `F_RST_N` synchronized into each, `ASYNC` pointers Gray coded through 2 flops |

The pin clocks of `CC_SERDES` follow DS1001 where it gives one. DS1001 gives a clock for few pins: none for `RX_EI_EN_O` or the RX control pins. Black boxes on purpose: `CC_BUFG` (a clock buffer: the plugin follows it), `CC_USR_RSTN` (a reset from the configuration, no clock).

The Yosys simulation models do not serve: `cells_sim.v` has none of `CC_SERDES`, and its `CC_FIFO_40K` keeps the RAM in one 40960-bit register written bit by bit in loops, resets the pointers straight from `F_RST_N`, and has `$display`/`$finish` checks.

## With and without

2026-12-09, findings before waivers (`NO_CHECKRTL_MODELS=1` runs without the models):

| | Without | With |
|---|---|---|
| Reset domains | `phy_rdy` (`TX_RESET_DONE_O`) a reset of its own: 19 `rdc` findings between pipe_top and the MAC | one domain: `TX_RESET_DONE_O` falls with the PLL reset, which is `rst_pipe_n` |
| Clocks | board clock and PCLK | also the SerDes reference and recovered clocks (2 `sdc`, waived: inside `CC_SERDES`) |
| `RX_EI_EN_O` | not checked | a crossing from the reference clock into PCLK: it was used with no synchronizer; now 2 PCLK flops in pipe_top: clean |
| RX aligner and polarity pins | not checked | sampled on `RX_CLK_I` (PCLK), synchronized inside `CC_SERDES`; inside, the comma aligner combines them: 2 `cdcbus` (waived: inside `CC_SERDES`) |
| Receiver detection | not checked | DONE and PRESENT, synchronized apart: 1 `reconv` (waived) |
| DMA FIFOs (full build) | not checked | checked: clean |

## Add a model

- **One clock:** add a line `<module> <clock port>` to `one-clock.txt`. The plugin makes a shell from the ports of the black-box stub: a flop on every input and every output.
- **Anything else:** write `<module>.sv` with the same ports and parameters. It replaces the black box of that name; nothing to register or rebuild. The plugin reads it with Yosys' own Verilog frontend (`read_verilog -sv`).
- Add a case to `tests/`, with the findings expected without and with the model in its header.

A good model:

- samples every pin with the clock that samples it in the real block, and only then uses it;
- adds no synchronizer the block does not have: a crossing at its pins must stay a finding;
- crosses between its own clocks only where the block does (`CC_SERDES`: the elastic buffer, receiver detection, the RX control pins, the resets);
- leaves out everything that changes no clock and no reset, and says so in its header.

## Tests

```bash
bash run-tests.sh    # a few seconds: yosys with the checkrtl plugin
```

It runs each case of `tests/` without and with the models. "With" uses only the models of this folder (`-no-builtin`), so a model of the plugin cannot pass a test for ours. CI runs it too.
