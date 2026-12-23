# DLL simulation

| testbench | what it exercises | run |
|---|---|---|
| `tb_dll_wavecrux.sv` | the DLL looped back, built on Hai Luong's first bench (`tb_dll_logic`, not kept), with real TLP headers; makes the WaveCrux pictures | see [../README.md](../README.md#viewing-the-dll-in-wavecrux) |
| `tb_dll_phy.sv` | the DLL over a real PHY: two link partners on a serial link | `bash run-dll-phy.sh` |
| `tb_dll_rx.sv` | the receive side (`rx_framer`, `dll_rx`): 100,000 random TLPs and DLLPs at any byte, a few TLPs up to 1029 DWs (Acked whole), back to back or not. Mixed in: bad LCRCs and CRCs, nullified TLPs, Receiver Errors, symbols that do not decode, lost ENDs, duplicates, TLPs out of sequence. A model of 3.5.3.1 says which TLP, Ack, Nak, DLLP and error must come out ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4), [#29](https://github.com/chili-chips/openCologne-PCIE/issues/29), [#44](https://github.com/chili-chips/openCologne-PCIE/issues/44)) | `bash run-dll-rx.sh [--seed N] [--packets N]`, a second |
| `tb_retry.sv` | the transmit side with several TLPs in flight ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)), up to 69 DW (a 4-DW header, 256 bytes and a digest). Line rate first, then a partner that loses and corrupts TLPs, Acks and Naks, merges Acks, sends stale Acks and Acks for TLPs never sent, goes silent (`REPLAY_NUM` rolls over), retrains and drops the link. Each TLP must arrive once, whole and in order; an SKP ordered set must find its word | `bash run-retry.sh [--seed N] [--tlps N]`, a second |

## DLL over the PHY: `run-dll-phy.sh`

Two complete stacks, an Endpoint and a Root Complex, talk over a bit-level serial link:

```
       EP                                                    RC
  TL stimulus           tb_dll_phy.sv                   TL stimulus
       |                                                     |
  dll_top               2.rtl/4.dll                     dll_top
       |                                                     |
  mac_top               2.rtl/3.mac                     mac_top
       |                                                     |
  phy_top               2.rtl/1.phy                     phy_top
  (pipe_top + ccfpga_serdes model)
       |                                                     |
       +--------------- serial link, 2.5 Gb/s ---------------+
```

`pcie_stack.sv` is one side: DLL, MAC and `phy_top` as on the chip, with the open SerDes model in place of `CC_SERDES`.

```sh
bash 2.rtl/4.dll/sim/run-dll-phy.sh           # ~15 s
bash 2.rtl/4.dll/sim/run-dll-phy.sh --dump    # with a waveform
bash 2.rtl/4.dll/sim/run-dll-phy.sh --inject=end   # #3: in place of steps 4 to 7, a TLP with its END (or stp: STP) hit
```

Build products and the waveform go to `$SERDES_BUILD_DIR/dll` (default `~/.cache/opencologne-pcie`). It needs Icarus Verilog 14 or later for interface ports; tested with 14.0 from the OSS CAD Suite.

Both LTSSMs first train from Detect.Quiet to L0, printing every state change. Then:

1. both DLLs go through InitFC1/InitFC2 to DL_Active
2. three TLPs EP to RC, every word checked
3. two TLPs RC to EP, every word checked
4. one TLP EP to RC, sent three times with one byte corrupted at the RC's DLL input: its sequence number, a TLP byte, its LCRC. Each time the RC Naks and the EP replays
5. an UpdateFC-P DLLP EP to RC with a CRC byte corrupted: the RC drops it. Then a clean one
6. TLPs of 3, 5 and 7 DW both ways, the last word marked with `tl_tx_tlp_last_half`. Each goes once, with 12, 20 or 28 TLP bytes on the line
7. step 4 with a 5 DW TLP, its last TLP byte corrupted
8. a TLP EP to RC whose Acks name a TLP the EP never sent. The EP ignores them (a Data Link Protocol Error, 3.5.2.1), replays on `REPLAY_TIMER`, and takes the RC's real Ack
9. a TLP EP to RC answered with a Nak of its own sequence number. That acknowledges it (3.5.2.1), so the EP releases it and sends it once
10. Receiver Errors at the RC, the data good ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3)): a TLP Naked and replayed, a DLLP dropped
11. only with `PLUS_ERR_INJ = 1` in `top_pkg` (`bash 5.sim/top-copy.sh errinj PLUS_ERR_INJ=1`, then `run-dll-phy.sh` in the copy): the EP's error injection on one TLP in 2. First an LCRC bit (mode 1), then an LCRC symbol sent as an invalid 8b/10b code (mode 2). Of 6 TLPs, 3 are corrupted, each Naked once and replayed good (9 sent). The RC counts 3 Bad TLPs or 3 Receiver Errors. The line checker counts the injected LCRCs apart.

**`--inject=stp` and `--inject=end`** ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3)): a TLP with STP or END hit gets no Nak, so only the EP's `REPLAY_TIMER` brings it back. With END hit, the EP sends the TLP 3 times: the timer's replay ends the broken TLP at the RC, whose LCRC check Naks it once more.

On the way out, every TLP's LCRC is checked against a CRC-32 the testbench computes over the sequence number and TLP bytes. Step 6 also checks the length.

```
[   80256.0 ns] LINK : both MACs in L0, LinkUp
=== Step 1: DLL initialisation, InitFC1/InitFC2 across the link ===
[   83164.0 ns]   both DLLs DL_Active
  ...
=== Step 4: TLP with one field corrupted at the RC's receiver, expect NAK and replay ===
[  100740.0 ns]   RC received 6 DW, checked
[  103268.0 ns]   sequence number corrupted: EP sent the TLP 2 times, NAK and replay worked
  ...
=== Step 5: UpdateFC-P DLLPs, EP -> RC: its CRC corrupted, dropped; then clean ===
[  131172.0 ns]   RC dropped the UpdateFC with a bad CRC
[  132516.0 ns]   RC received UpdateFC hdr=10 data=200
  ...
[  164772.0 ns] LINE : 19 TLPs, LCRC checked, 0 wrong
  SUMMARY: 0 errors
  TEST PASSED
```

### The Root Complex side

The MAC implements the upstream port. The Root Complex is a second instance, forced into the downstream port role:

* in Configuration it sends link number 0, and lane number 0 from Config.Linkwidth.Accept on
* in Config.Linkwidth.Accept and Config.Lanenum.Accept it accepts both TS1 and TS2

### Settings

* scrambling is off in both MACs, as with `DISABLE_SCRAMBLING` in the MAC's pcievhost test
* the SerDes is set up and clocked as in `phy_top`: `PLL_FCNTRL = 6'h3A`, the PLL clock at the word rate drives PCLK and the SerDes TX and RX core clocks, all 31.25 MHz
* the PIPE reset releases 256 `clk_aon` cycles after the global reset; MAC and DLL reset release once the SerDes is ready, synchronised to PCLK
* the DLL gets `phy_linkup` when the MAC reports link up and the LTSSM is in L0. Unlike `pcie_core`, `pcie_stack.sv` does not hold it through Recovery
* the errors of steps 4, 5 and 7 are forced on the RC's DLL input (`u_rx.rx`, data and K flags) for one PCLK, at a fixed byte from the frame's STP or SDP. A K symbol becomes a data byte; a data byte gets bit 0 flipped. So the same field is hit every run, whatever the timing

--------------------
#### End of Document
