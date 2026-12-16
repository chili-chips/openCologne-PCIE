# DLL simulation

| testbench | what it exercises | run |
|---|---|---|
| `tb_dll_wavecrux.sv` | a fork of gatemate-pipe's `tb_dll_logic.v` with real TLP headers, makes the WaveCrux pictures | see [../README.md](../README.md#viewing-the-dll-in-wavecrux) |
| `tb_dll_phy.sv` | the DLL over a real PHY: two link partners over a serial link | `bash run-dll-phy.sh` |
| `tb_dll_rx.sv` | the DLL's receive side (`rx_framer`, `dll_rx`): 100,000 random TLPs and DLLPs at any byte, a few TLPs up to 1029 DWs (Acked whole), back to back or not, with bad LCRCs and CRCs, nullified TLPs, Receiver Errors, symbols that do not decode, lost ENDs, duplicates and TLPs out of sequence. A model of 3.5.3.1 gives every TLP, Ack, Nak, DLLP and error that must come out ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4), [#29](https://github.com/chili-chips/openCologne-PCIE/issues/29), [#44](https://github.com/chili-chips/openCologne-PCIE/issues/44)) | `bash run-dll-rx.sh [--seed N] [--packets N]`, a second to run |
| `tb_retry.sv` | the DLL's transmit side with several TLPs in flight ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)): line rate first, then a link partner that loses and corrupts TLPs, Acks and Naks at random, merges Acks, sends old Acks and some for TLPs never sent, gives no answer at all (`REPLAY_NUM` rolls over), retrains and drops the link; each TLP must arrive once, whole and in order, and an SKP ordered set must find its word | `bash run-retry.sh [--seed N] [--tlps N]`, a second to run |

## DLL over the PHY: `run-dll-phy.sh`

Two complete stacks, an Endpoint and a Root Complex, connected by a bit-level serial link in both directions:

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

`pcie_stack.sv` is one side: the DLL, the MAC and `phy_top`, as on the chip, with the open SerDes model in place of `CC_SERDES`.

```sh
bash 2.rtl/4.dll/sim/run-dll-phy.sh           # ~15 s
bash 2.rtl/4.dll/sim/run-dll-phy.sh --dump    # with a waveform
bash 2.rtl/4.dll/sim/run-dll-phy.sh --inject=end   # #3: in place of steps 4 to 7, a TLP with its END (or stp: STP) hit
```

Build products and the waveform go to `$SERDES_BUILD_DIR/dll` (default `~/.cache/opencologne-pcie`). Needs Icarus Verilog 14 or later (interface ports); tested with 14.0 from the OSS CAD Suite.

The test first trains both LTSSMs from Detect.Quiet to L0, every state change is printed. Then:

1. both DLLs go through InitFC1/InitFC2 to DL_Active
2. three TLPs EP to RC, every word is checked
3. two TLPs RC to EP, every word is checked
4. a TLP EP to RC three times, one byte corrupted at the RC's DLL input each time: its sequence number, a TLP byte, its LCRC; the RC Naks it and the EP replays it
5. an UpdateFC-P DLLP EP to RC with a byte of its CRC corrupted: the RC drops it; then a clean one
6. TLPs of 3, 5 and 7 DW in both directions, the last word marked with `tl_tx_tlp_last_half`: each is sent once, with 12, 20 or 28 TLP bytes on the line
7. step 4 with a 5 DW TLP, its last TLP byte corrupted
8. a TLP EP to RC whose Acks name a TLP the EP never sent: the EP ignores them (a Data Link Protocol Error, 3.5.2.1), replays on `REPLAY_TIMER`, and takes the RC's real Ack
9. a TLP EP to RC answered with a Nak of its own sequence number: that acknowledges it (3.5.2.1), so the EP releases it and sends it once
10. Receiver Errors at the RC's receiver, the data good ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3)): a TLP Naked and replayed, a DLLP dropped
11. only with `PLUS_ERR_INJ = 1` in `top_pkg` (`bash 5.sim/top-copy.sh errinj PLUS_ERR_INJ=1`, then `run-dll-phy.sh` in the copy): the EP's error injection, one TLP in 2 it sends, an LCRC bit (mode 1), then an LCRC symbol sent as an invalid 8b/10b code (mode 2); 6 TLPs, 3 corrupted, each Naked once and replayed good (9 sent), the RC counting 3 Bad TLPs or 3 Receiver Errors. The line checker counts the injected LCRCs apart.

**`--inject=stp` and `--inject=end`** ([#3](https://github.com/chili-chips/openCologne-PCIE/issues/3)): a TLP whose STP or END is hit gets no Nak, so only the EP's `REPLAY_TIMER` brings it back. With END hit, the EP sends the TLP 3 times: the timer's replay ends the broken TLP at the RC, whose LCRC check then Naks it once more.

Every TLP the two DLLs send has its LCRC checked on the way out against a CRC-32 the testbench computes over the sequence number and TLP bytes; in step 6 also its length.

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

The MAC implements the upstream port. The Root Complex is a second instance of it, set to the downstream port role with `force`:

* in Configuration it transmits link number 0, and from Config.Linkwidth.Accept on lane number 0
* in Config.Linkwidth.Accept and Config.Lanenum.Accept it accepts both TS1 and TS2

### Settings

* scrambling is disabled in both MACs, as with `DISABLE_SCRAMBLING` in the MAC's pcievhost test
* the SerDes is set up and clocked as in `phy_top`: `PLL_FCNTRL = 6'h3A`, the PLL clock at the word rate, used as PCLK and as the SerDes TX and RX core clock, all 31.25 MHz
* the PIPE reset is released 256 `clk_aon` cycles after the global reset, the MAC and DLL reset once the SerDes reports ready, synchronised to PCLK
* the DLL gets `phy_linkup` when the MAC reports link up and the LTSSM is in L0; unlike `pcie_core`, `pcie_stack.sv` does not hold it through Recovery
* the errors in steps 4, 5 and 7 are forced on the RC's DLL input (`u_rx.rx`, data and K flags) for one PCLK, at a fixed byte from the frame's STP or SDP: a K symbol becomes a data byte, a data byte gets bit 0 flipped. The same field is hit every run, whatever the timing

--------------------
#### End of Document
