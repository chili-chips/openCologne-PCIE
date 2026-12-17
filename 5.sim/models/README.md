# Simulation Models

Our own bench models live here:

* `soc_cpu.VPROC.sv`: a _VProc_ virtual processor in the `soc_cpu` socket (below).
* `phy_vproc_rc.sv`: `IFACE=pipe`, the host in the `phy_top` socket, at the PIPE; a wrapper of openPCIE_BFM's `pipe_phy_core.sv`.
* `ep_model_phy.sv`: `IFACE=phy`, `phy_top` with the EP model on its PIPE, through openPCIE_BFM's `pipe_mac_adapter.sv`.
* `tl_shadow.sv`: `TL=1`, our Transaction Layer beside the EP model, bound into `tb`. The EP model's Data Link taps drive its `dll_if`, and its completions are checked against the EP model's.
* `ep_sva.sv`: `EP=rtl`, assertions inside our EP, bound into `pcie_core` ([list](../README.md#sanity-and-regression)).
* `soc_user_model.sv`: a memory on `soc_if` with random latency, the user's logic behind a `hw_pio` in the 3-BAR test.
* `tb_glue_*.sv`: per-mode dotted references and dumps, bound into `tb` only by the mode that compiles them ([why](../README.md#build-defines)).
* `ep_wavecrux_view.sv`: our EP's layer boundaries, for the WaveCrux decoders (`EP=rtl DUMP=1`).
* `tlp_dw_if.sv`, `tlp_dw_monitor.sv`, `tlp_wavecrux_view.sv`: the SOC's AXI-Stream TLPs, one DW per clock, for the TLP decoder.
* `gatemate_cells_sim.sv`: models of the GateMate primitives `clk_rst_gen` uses, `CC_USR_RSTN` and `CC_BUFG`.
* `bfm_uart.sv`: a minimal UART BFM, 115.2 kb/s, 8N1.

Two sub-directories:

* [`cosim`](cosim/README.md): how this bench builds and uses the _VProc_ and _mem_model_ VIP.
* [`rv32`](rv32/README.md): the integration of the _rv32_ RISC-V instruction set simulator (RV32GC with Zba, Zbb, Zbs and Zbc).

The PCIE models (the pcieVHost wrappers, the PIPE adapters, the Artix-7 RC host) belong to [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM#file-structure), in the submodule [`../vip/openPCIE_BFM`](../vip/README.md).

## soc_cpu.VPROC

`soc_cpu.VPROC` is pin compatible with the RTL softcores in the `soc_cpu` socket, such as eduBOS5. In place of the softcore sits a [_VProc_](https://github.com/wyvernSemi/vproc) virtual processor. It runs natively compiled code and drives the memory-mapped bus in the logic simulation ([VProc software](../README.md#vproc-software)). Its module, `soc_cpu_vproc`, has one port, the SOC bus `soc_if` as master (`vld`, `rdy`, `addr`, `we`, `wdat`, `rdat`, with the clock `clk` and the active-low reset `arst_n`), just like the softcores.

<div align="center"><img alt="soc_cpu.VPROC block diagram" width="600" src="../../0.doc/5.sim/soc_cpu_vproc.drawio.png"></div>

--------------------
#### End of Document
