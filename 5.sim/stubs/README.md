# _openCologne-PCIE_ EP model: `EPPIPEx1__pcieVHost_DUT`

[`EPPIPEx1__pcieVHost_DUT.sv`](EPPIPEx1__pcieVHost_DUT.sv) stands in for the DUT (EP RTL + firmware), so the bench and the host can be brought up and checked on their own. `make EP=model` runs it; `make EP=rtl` runs our EP RTL + firmware.

Its name mirrors the host's, `RCPIPEx1__pcieVHost`: the same model in the other role. It is our pcieVHost wrapper `PIPEx1__pcieVHost` ([openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM#file-structure)), instance `bfm_pcie`, set up as an EP at VProc node 1. It runs [`../usercode/VUserMain1.cpp`](../usercode/VUserMain1.cpp) against the host, openPCIE's Artix-7 RC model at node 2. Its ports are those the real EP shows the bench:

- PIPE data out and in, 64 bits wide with one K flag per byte, as our `pipe_top`;
- `pclk`, the PIPE clock: 31.25 MHz for 64 bits, from which the model makes its 250 MHz symbol clock;
- an active-low reset.

Electrical idle is `NOSIG` on the PIPE data, on every simulator, with no side-band ([From XSIM to Verilator, via Icarus](../README.md#from-xsim-to-verilator-via-icarus)).

Why keep a model-against-model run? It proves the bench and the host on their own, before and alongside the RTL. When the real EP fails to train, `EP=model` shows at once whether the fault is on our side.

-----------
#### End of Document
