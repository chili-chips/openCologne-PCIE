<!--
SPDX-FileCopyrightText: 2026 Chili.CHIPS

SPDX-License-Identifier: BSD-3-Clause
-->

# Models for checkrtl

[checkrtl](https://github.com/chipsalliance/uhdm2rtlil/tree/main/src/plugins/checkrtl) checks clock and reset domain crossings on RTL. To it, a hard macro is a black box: a clock made inside has no known source, and crossings at its pins go unseen. So each such primitive gets a small plain-RTL model here. The checker reads it like the rest of the design, with no change. Method and scripts come from wireguard-fpga and eduBOS5.

The `checkrtl` phase of [`run-lint.sh`](../run-lint.sh) swaps them in with the plugin's own pass ([`checkrtl_models`](https://github.com/chipsalliance/uhdm2rtlil/blob/main/src/plugins/checkrtl/docs/models.md)), after `read_slang` and before `hierarchy`:

```
checkrtl_models -dir checkrtl_models -one-clock-file checkrtl_models/one-clock.txt
```

For each black box it loads `<module>.sv` from `-dir`. Each block listed in `one-clock.txt` (none yet) gets a clocked shell instead. The stubs (ports, parameters) come from the Yosys GateMate library (`gatemate_bb` in [`sources.sh`](../sources.sh)). The models serve lint only, never synthesis or simulation.

## Models

| Block | Model | What it makes visible |
|---|---|---|
| `CC_SERDES` | [`CC_SERDES.sv`](CC_SERDES.sv) | `PLL_CLK_O` (PCLK) as the SerDes PLL clock, plus the reference and recovered clocks inside. `TX_CLK_I` samples the TX pins. `RX_EI_EN_O` comes from the reference clock. The RX control pins (polarity, comma alignment, decoder, PRBS) are sampled on `RX_CLK_I`, then reach the recovered clock through 2 flops each. RX outputs and receiver detection come out on `RX_CLK_I`. Each reset pin asserts a synchronizer of the clock it resets. `TX_RESET_DONE_O` and `RX_RESET_DONE_O` are `TX_CLK_I` and `RX_CLK_I` flops that fall at once with `PLL_RESET_I` (DS1001 2.5.3). `RX_POWER_DOWN_N_I` goes to the analog part, no flop |
| `CC_FIFO_40K` (`PLUS_DMA`) | [`CC_FIFO_40K.sv`](CC_FIFO_40K.sv) | push and pop on their clocks (`SYNC`: both on `A_CLK`), `F_RST_N` synchronized into each, `ASYNC` pointers Gray coded through 2 flops |

The pin clocks of `CC_SERDES` follow DS1001 where it names one. It names few: none for `RX_EI_EN_O` or the RX control pins. Two primitives stay black boxes on purpose: `CC_BUFG` (a clock buffer, which the plugin follows) and `CC_USR_RSTN` (a reset from the configuration, no clock).

Why not Yosys' own simulation models? `cells_sim.v` has no `CC_SERDES`. Its `CC_FIFO_40K` keeps the RAM in one 40960-bit register written bit by bit in loops, resets the pointers straight from `F_RST_N`, and has `$display`/`$finish` checks.

## With and without

Findings before waivers, 2026-12-09 (`NO_CHECKRTL_MODELS=1` runs without the models):

| | Without | With |
|---|---|---|
| Reset domains | `phy_rdy` (`TX_RESET_DONE_O`) a reset of its own: 19 `rdc` findings between pipe_top and the MAC | one domain: `TX_RESET_DONE_O` falls with the PLL reset, which is `rst_pipe_n` |
| Clocks | board clock and PCLK | also the SerDes reference and recovered clocks (2 `sdc`, waived: inside `CC_SERDES`) |
| `RX_EI_EN_O` | not checked | a crossing from the reference clock into PCLK with no synchronizer; now 2 PCLK flops in pipe_top: clean |
| RX aligner and polarity pins | not checked | sampled on `RX_CLK_I` (PCLK), synchronized inside `CC_SERDES`, where the comma aligner combines them: 2 `cdcbus` (waived: inside `CC_SERDES`) |
| Receiver detection | not checked | DONE and PRESENT, synchronized apart: 1 `reconv` (waived) |
| DMA FIFOs (full build) | not checked | checked: clean |

## Add a model

- **One clock:** add a line `<module> <clock port>` to `one-clock.txt`. The plugin builds a shell from the black-box stub's ports, with a flop on every input and output.
- **Anything else:** write `<module>.sv` with the same ports and parameters. It replaces the black box of that name; nothing to register or rebuild. The plugin reads it with Yosys' own Verilog frontend (`read_verilog -sv`).
- Add a case to `tests/`, with the findings expected without and with the model in its header.

A good model:

- samples every pin with the clock that samples it in the real block, and only then uses it;
- adds no synchronizer the block lacks: a crossing at its pins must stay a finding;
- crosses between its own clocks only where the block does (`CC_SERDES`: the elastic buffer, receiver detection, the RX control pins, the resets);
- leaves out whatever changes no clock and no reset, and says so in its header.

## Tests

```bash
bash run-tests.sh    # a few seconds: yosys with the checkrtl plugin
```

It runs each case of `tests/` without and with the models. "With" uses only this folder's models (`-no-builtin`), so a model built into the plugin cannot pass a test meant for ours. CI runs it too.
