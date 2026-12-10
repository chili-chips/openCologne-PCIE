# Contributing to openCologne-PCIE

## Found something?

Open an [Issue](https://github.com/chili-chips/openCologne-PCIE/issues). For bugs, include how to reproduce it: a modified [co-sim](5.sim), a waveform, or logs.

## Want to change something?

1. Bigger change? Open an Issue first, so we agree on the approach
2. Fork, branch off `main`, make the change
3. QA process:
   - **[run-lint](4.build/hw_build/run-lint.sh)** shows no errors. Fix lint findings at the root. Waive only as the last resort, following steps in [run-lint-waivers.txt](4.build/hw_build/run-lint-waivers.txt).
   - **[run-format --check](4.build/hw_build/run-format.sh)** passes.
   - **[co-sim](5.sim)** passes: `bash run-sanity.sh` after every change, `bash run-regression.sh` before a push ([how](5.sim/README.md#sanity-and-regression)).
   - The block-level flows you touched pass ([layer by layer](2.rtl/README.md#simulation-layer-by-layer)). The SerDes model has its own flow, in [openSERDES_BFM](https://github.com/chili-chips/openSERDES_BFM).
   - The **[GateMate build](4.build)** completes.
   - For a mere cleanup: **[run-leq](4.build/hw_build/run-leq.sh)** to prove that there are no functional changes.

4. Open a Pull Request against `main`.

RTL changes go to [2.rtl](2.rtl). That includes the PIPE, MAC and DLL (`2.rtl/2.pipe`, `2.rtl/3.mac`, `2.rtl/4.dll`): they started as Cologne Chip's gatemate-pipe, and we forked them and maintain them here. Observe our [RTL coding guidelines](2.rtl/README.md#rtl-coding-guidelines).

## License

Soft code is BSD-3-Clause. PCB hardware is CC-BY-SA-4.0 ([REUSE.toml](REUSE.toml)). Your contribution takes the license of the files it goes into. New files need an SPDX header; `reuse lint` must pass.

## GenAI

For contributions, GenAI may be used read-only, following [NLnet's GenAI policy v2.0](https://nlnet.nl/foundation/policies/generativeAI/2.0/):

- **Allowed:** reviews, a second pair of eyes for QA, suggestions. You write the code, design, docs and fixes yourself.
- **Not allowed:** code, design or docs produced by GenAI.
- You understand and take responsibility for every line, and can explain it.
- No third-party copyrighted content gets in.
- Say in the Pull Request which tool and model (with version) you used, and for what. Best also in the commit message, as a `GenAI:` line.

**Maintainers.** The maintainers may have changes written by an AI agent, under their supervision. Each such commit has a `GenAI:` line naming the tool and model. A maintainer reviews it before it is merged, and takes responsibility for it.

-----------
#### End of Document
