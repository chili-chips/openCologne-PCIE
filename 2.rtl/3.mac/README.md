# PCIe MAC Layer

Like [2.pipe](../2.pipe), the MAC started in [gatemate-pipe](https://github.com/colognechip/gatemate-pipe). We wrote it anew in December 2026.

## Description
The **Media Access Control (MAC)** is the logical half of the PCIe **Physical Layer**. Above it is the **Data Link Layer (DLL)**, below it the **PIPE interface** and the SerDes.

- **TX** turns the DLL's byte stream into scrambled symbols for the PHY; **RX** does the reverse.
- **The link** is brought up and kept up by the **Link Training and Status State Machine (LTSSM)**.
- It is soft RTL. **8b/10b**, the RX buffer and **word alignment** are the GateMate SerDes' job, behind [PIPE](../2.pipe/README.md).

<div align="center">
  <img alt="Position of the MAC layer in the PCIe stack" width="50%" src="../1.phy/0.doc/PHY-Layers-GateMate.drawio.png">
</div>

## Architecture
Three blocks, each with its outputs from registers:

| Block | Does |
|---|---|
| [`mac_rx`](mac_rx.sv) | takes the word from the SerDes, descrambles it for the DLL, finds the Ordered Sets and Idle data. It knows no states |
| [`ltssm`](ltssm.sv) | the states, and all that is counted for them: Ordered Sets received and sent, time. Drives the PIPE commands |
| [`mac_tx`](mac_tx.sv) | sends what the LTSSM says: TS1, TS2, Idle data or the DLL's words, scrambled, with a SKP Ordered Set when one is due |

A word takes two PCLK from the SerDes to the DLL, and one from the DLL to the SerDes. [`mac_top`](mac_top.sv) connects the three, [`mac_pkg`](mac_pkg.sv) has the types and the scrambler's XOR trees.

What keeps it small:
- **Descrambler:** SKP only comes right behind COM, where the LFSR is at its seed. So a SKP may set it to the seed as well as hold it, and no symbols are counted.
- **Scrambler:** we know our own words. What each does to the LFSR is a constant, or eight symbols on.
- **TS1 and TS2** may start at any of the eight symbols of a word. They are not aligned: the ten identifiers are compared with each other, and one of them says which they are.
- **One count for all Ordered Sets:** in a row, of the kind that takes the state on, or of the kind that makes it give up. The first clock in a state clears it, so there are no extra states for that.
- **One timer**, loaded for each state. In L0 it runs from SKP to SKP.

## The Interface
**Upstream** to the Data Link Layer, **downstream** to the PIPE / PHY. `mac_top` takes two interfaces, `mac_if.mac mac` (DLL side) and `pipe_if.mac pipe`; its reset `rst_n` stays a plain port.

### Upstream — Data Link Layer
| Signal            | Dir | Description |
| ----------------- |:---:|:----------- |
| `mac.tx.data`     | in  | Byte stream of the packet to transmit. |
| `mac.tx.kcode`    | in  | Control flags of the byte stream to transmit. |
| `mac.tx_free`     | in  | The word holds no packet: a SKP Ordered Set may go in its place. |
| `mac.rx.data`     | out | The word from the PHY, descrambled, all eight symbols. The DLL finds the packets in it ([`rx_framer`](../4.dll/rx_framer.sv)) and ignores what is between them. |
| `mac.rx.kcode`    | out | Its K flags; 0 in the states in which no packets may come, so that the DLL finds none. |
| `mac.link_up`     | out | LTSSM in L0 or Recovery. `dll_top` raises the DLL's link up in L0 and holds it through Recovery, until `mac.link_up` drops. |
| `mac.ltssm_state` | out | LTSSM state (`ltssm_state_e` in `mac_pkg`). |
| `mac.skp_due`     | out | An SKP ordered set waits for a word with no packet in it. With TLPs back to back there is none, so the DLL leaves one word free after the TLP going out (4.2.7.1, [#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)). |

### Downstream — PIPE / PHY
`pipe_if.mac pipe`: `pclk`, `tx`/`rx` (`pipe_sym_t`: `data[63:0]`, `kcode[7:0]`), the command signals (`reset_n`, driven by `pcie_core`, `power_down[1:0]`, `tx_elec_idle`, `tx_detect_rx`, `rx_polarity`) and the status signals (`phy_status`, `rx_elec_idle`, `rx_valid`, `rx_status[2:0]`). What each one means, and the `RxStatus` codes: [PIPE](../2.pipe/README.md).

## LTSSM
The heart of the MAC. Its top-level states, as an endpoint goes through them:

| State           | Description |
| --------------- |:----------- |
| Detect          | Detect the presence of a receiver on the link via the PHY's receiver-detection sequence (`pipe.tx_detect_rx` → `pipe.phy_status` / `pipe.rx_status` `RX_DETECTED`). |
| Polling         | Establish bit lock, symbol lock and lane polarity; exchange TS1/TS2 ordered sets. |
| Configuration   | Assign link and lane numbers and configure link width; TS1/TS2 carry the assigned numbers. |
| L0              | Fully active operational state; TLPs and DLLPs flow. |
| Recovery        | Retrain the link from L0: RcvrLock, RcvrCfg, Idle. |

<div align="center">
  <img alt="Our LTSSM: Detect, Polling, Configuration, L0, Recovery, and Hot Reset and Disabled as the host directs them, with the PIPE power state of each" width="60%" src="./0.doc/MAC_LTSSM.drawio.png">
</div>

**Against the full LTSSM** (Base 2.1, 4.2.5), with the PIPE power state of each state:

<div align="center">
  <img alt="The full PCIe LTSSM with the PIPE power states" width="50%" src="./0.doc/MAC_LTSSM_full.png">
</div>

| | Full LTSSM | Ours |
|---|---|---|
| States | 11: Detect, Polling, Configuration, L0, L0s, L1, L2, Recovery, Disabled, Loopback, Hot Reset | 7: Detect, Polling, Configuration, L0, Recovery, Disabled, Hot Reset |
| PIPE power states | P0, P0s, P1, P2 | P1 in Detect, P0 elsewhere |
| Low power | L0s, L1, L2 | none |
| Link control | Disabled, Loopback, Hot Reset | Hot Reset and Disabled, as an Upstream Port, when the host asks. Hot Reset: two TS1 with the bit in Recovery.Idle; TS1 with it back until 2 ms after the host's last, then an EIOS (4.2.4.2) and Detect. LinkUp drops, so DL_Down resets the DLL, the TL and the configuration space (4.2.6.11, 2.9.1). Disabled: two TS1 with Disable Link in Configuration.Linkwidth.Start or Recovery.Idle; 17 TS1 with the bit, EIOS, electrical idle (the counts of the state before never count: os_done), then Detect when the host leaves electrical idle, or 2 ms after entry with no EIOS from the host (4.2.6.9). No Loopback |
| Speed change | Recovery.Speed | none: Gen1 only |

### State and transition table
A script reads this table from the RTL, so it cannot drift: the states from `ltssm_state_e` in [`mac_pkg.sv`](mac_pkg.sv), each state's ways out, timeout and output from [`ltssm.sv`](ltssm.sv). The conditions are the RTL's own expressions, in the order it tests them. After an LTSSM change, run `python3 2.rtl/3.mac/0.doc/ltssm-table.py`; `--check` exits 1 if the table is stale. If the RTL takes a shape the script does not know, it stops rather than write a wrong table.

<!-- ltssm-table: begin (generated by 0.doc/ltssm-table.py, do not edit) -->

16 states in the RTL. A state stays where it is until one of its conditions holds; the first that holds wins. Of the 23 Base 2.1 states below, 16 are covered, 7 are not (❌).

| State | Base 2.1 | What it does | Sends | Goes to | When (first match wins) |
|---|---|---|---|---|---|
| `DETECT_QUIET` | Detect.Quiet (4.2.6.1.1) | waits, transmitter electrically idle, until the host leaves electrical idle or 12 ms pass | electrically idle | `DETECT_ACTIVE` | `(timeout \| ~rx_elec_idle) & phy_ready & short_over` (timeout: 12 ms) |
| `DETECT_ACTIVE` | Detect.Active (4.2.6.1.2) | asks the PHY to detect a receiver on the line | electrically idle | `POLLING_P0` | `phy_status & (rx_status == RX_DETECTED)` |
| | | | | `DETECT_QUIET` | `phy_status \| timeout` (timeout: 12 ms) |
| `POLLING_P0` | none: ours (PIPE 8.3) | a receiver is there: waits for the PHY to reach P0 before the first TS1 | electrically idle | `POLLING_ACTIVE` | `phy_ready` |
| | | | | `DETECT_QUIET` | `timeout` (timeout: 2 ms) |
| `POLLING_ACTIVE` | Polling.Active (4.2.6.2.1) | sends 1024 TS1; waits for 8 TS1 or TS2 in a row | TS1 | `POLLING_CONFIG` | `got & all_sent` |
| | | | | `DETECT_QUIET` | `timeout` (timeout: 24 ms) |
| `POLLING_CONFIG` | Polling.Configuration (4.2.6.2.3) | sends TS2; waits for 8 TS2 in a row | TS2 | `CONFIG_LINKWIDTH_START` | `got & all_sent` |
| | | | | `DETECT_QUIET` | `timeout` (timeout: 48 ms) |
| `CONFIG_LINKWIDTH_START` | Configuration.Linkwidth.Start (4.2.6.3.1) | waits for TS1 with a Link number from the host | TS1 | `DISABLED` | `dl2` |
| | | | | `CONFIG_LINKWIDTH_ACCEPT` | `got` |
| | | | | `DETECT_QUIET` | `timeout` (timeout: 24 ms) |
| `CONFIG_LINKWIDTH_ACCEPT` | Configuration.Linkwidth.Accept (4.2.6.3.2) | sends the Link number back; waits for a Lane number | TS1 | `CONFIG_LANENUM_ACCEPT` | `got` |
| | | | | `DETECT_QUIET` | `got_bad \| timeout` (timeout: 2 ms) |
| `CONFIG_LANENUM_ACCEPT` | Configuration.Lanenum.Accept (4.2.6.3.3) | sends both numbers back; waits for TS2 | TS1 | `CONFIG_COMPLETE` | `got` |
| | | | | `DETECT_QUIET` | `got_bad \| timeout` (timeout: 2 ms) |
| `CONFIG_COMPLETE` | Configuration.Complete (4.2.6.3.5) | sends TS2; waits for 8 TS2 in a row with our numbers | TS2 | `CONFIG_IDLE` | `got & all_sent` |
| | | | | `DETECT_QUIET` | `timeout` (timeout: 2 ms) |
| `CONFIG_IDLE` | Configuration.Idle (4.2.6.3.6) | sends Idle data; waits for 8 Idle data symbols | Idle data | `L0` | `got & all_sent` |
| | | | | `CONFIG_LINKWIDTH_START` | `got_bad` |
| | | | | `DETECT_QUIET` | `timeout & idle_to_rlock` (timeout: 2 ms) |
| | | | | `RECOVERY_RCVRLOCK` | `timeout` (timeout: 2 ms) |
| `L0` | L0 (4.2.6.5) | the link is up: TLPs and DLLPs flow | the DLL's packets | `RECOVERY_RCVRLOCK` | `got \| retrain \| short_over \| timeout` (timeout: 128 µs) |
| `RECOVERY_RCVRLOCK` | Recovery.RcvrLock (4.2.6.4.1) | retrains the receiver: sends TS1; waits for 8 TS1 or TS2 in a row | TS1 | `RECOVERY_RCVRCFG` | `got & all_sent` |
| | | | | `CONFIG_LINKWIDTH_START` | `timeout & seen` (timeout: 24 ms) |
| | | | | `DETECT_QUIET` | `timeout` (timeout: 24 ms) |
| `RECOVERY_RCVRCFG` | Recovery.RcvrCfg (4.2.6.4.3) | sends TS2; waits for 8 TS2 in a row | TS2 | `RECOVERY_IDLE` | `got & all_sent` |
| | | | | `CONFIG_LINKWIDTH_START` | `got_bad & all_sent` |
| | | | | `DETECT_QUIET` | `timeout` (timeout: 48 ms) |
| `RECOVERY_IDLE` | Recovery.Idle (4.2.6.4.4) | sends Idle data; waits for 8 Idle data symbols | Idle data | `DISABLED` | `dl2` |
| | | | | `HOT_RESET` | `hr2` |
| | | | | `L0` | `got & all_sent` |
| | | | | `CONFIG_LINKWIDTH_START` | `got_bad` |
| | | | | `DETECT_QUIET` | `timeout & idle_to_rlock` (timeout: 2 ms) |
| | | | | `RECOVERY_RCVRLOCK` | `timeout` (timeout: 2 ms) |
| `HOT_RESET` | Hot Reset (4.2.6.11) | the host resets us: TS1 with Hot Reset back, then EIOS | TS1, EIOS | `DETECT_QUIET` | `os_done & eidle` (os_done: the 2 ms timeout, never on the first clock) |
| `DISABLED` | Disabled (4.2.6.9) | the host turns the link off: TS1 with Disable Link, EIOS, electrical idle | TS1, EIOS, electrical idle | `DETECT_QUIET` | `(eios_rcvd & rx_quiet & ~rx_elec_idle) \| (timeout & ~eios_rcvd)` (timeout: 2 ms) |

| Signal | Means |
|---|---|
| `timeout` | the state's timer has run out (its time is in the row) |
| `got` | what the state waits for has come (see "What it does") |
| `got_bad` | the TS that make the state give up have come: TS1 with PAD numbers, or ones not ours |
| `all_sent` | we have sent what the state must send (1024 TS1, 16 TS2, 16 Idle data symbols, ...) |
| `seen` | at least one TS with our Link and Lane numbers came |
| `dl2` | two TS1 in a row with Disable Link |
| `hr2` | two TS1 in a row with Hot Reset and our numbers |
| `retrain` | the DLL asks for Recovery (REPLAY_NUM rolled over) |
| `short_over` | 2 µs have passed (Detect.Quiet: the line settles; L0: no RxValid, no symbol lock) |
| `phy_ready` | the PHY is out of reset and in the power state we ask for |
| `phy_status` | PhyStatus: the PHY has finished a request |
| `rx_status` | RxStatus from the PHY |
| `RX_DETECTED` | RxStatus 011: a receiver is on the line |
| `rx_elec_idle` | the line from the host is electrically idle |
| `rx_quiet` | both sides have been electrically idle since our EIOS |
| `eios_rcvd` | the host's EIOS came (Disabled) |
| `eidle` | our EIOS has gone out, our transmitter is idle |
| `idle_to_rlock` | an Idle state has already timed out to Recovery once (#34) |

**Against Base 2.1** (4.2.6): our states are those of an Upstream Port of a x1 link at 2.5 GT/s.

| Base 2.1 state | Section | Ours |
|---|---|---|
| Detect.Quiet | 4.2.6.1.1 | ✅ `DETECT_QUIET` |
| Detect.Active | 4.2.6.1.2 | ✅ `DETECT_ACTIVE`: then `POLLING_P0` (ours): the PHY goes to P0 first |
| Polling.Active | 4.2.6.2.1 | ✅ `POLLING_ACTIVE`: its timeout goes straight to Detect |
| Polling.Compliance | 4.2.6.2.2 | ❌ not implemented: no compliance pattern |
| Polling.Configuration | 4.2.6.2.3 | ✅ `POLLING_CONFIG` |
| Polling.Speed | 4.2.6.2.4 | ❌ not implemented: Gen1 only |
| Configuration.Linkwidth.Start | 4.2.6.3.1 | ✅ `CONFIG_LINKWIDTH_START` |
| Configuration.Linkwidth.Accept | 4.2.6.3.2 | ✅ `CONFIG_LINKWIDTH_ACCEPT` |
| Configuration.Lanenum.Accept | 4.2.6.3.3 | ✅ `CONFIG_LANENUM_ACCEPT` |
| Configuration.Lanenum.Wait | 4.2.6.3.4 | ✅ `CONFIG_LANENUM_ACCEPT`: not needed with one Lane: merged into Lanenum.Accept |
| Configuration.Complete | 4.2.6.3.5 | ✅ `CONFIG_COMPLETE` |
| Configuration.Idle | 4.2.6.3.6 | ✅ `CONFIG_IDLE` |
| Recovery.RcvrLock | 4.2.6.4.1 | ✅ `RECOVERY_RCVRLOCK` |
| Recovery.Speed | 4.2.6.4.2 | ❌ not implemented: Gen1 only |
| Recovery.RcvrCfg | 4.2.6.4.3 | ✅ `RECOVERY_RCVRCFG` |
| Recovery.Idle | 4.2.6.4.4 | ✅ `RECOVERY_IDLE` |
| L0 | 4.2.6.5 | ✅ `L0` |
| L0s (Rx_L0s, Tx_L0s) | 4.2.6.6 | ❌ not implemented: required of every component; #11 |
| L1 (Entry, Idle) | 4.2.6.7 | ❌ not implemented: no ASPM, no PCI-PM L1 |
| L2 (Idle, TransmitWake) | 4.2.6.8 | ❌ not implemented: no auxiliary power |
| Disabled | 4.2.6.9 | ✅ `DISABLED`: as the host directs it; Detect 2 ms after entry with no EIOS from the host |
| Loopback (Entry, Active, Exit) | 4.2.6.10 | ❌ not implemented: neither master nor slave |
| Hot Reset | 4.2.6.11 | ✅ `HOT_RESET`: as the host directs it |

<!-- ltssm-table: end -->

## Symbols and Ordered Sets
The MAC uses the PHY's control-symbol flags (`TxDataK`/`RxDataK`); 8b/10b lives in the SerDes. The control symbols (K-codes), by who handles them:

**Ordered-set symbols**: `mac_tx` builds them, `mac_rx` detects them.

| Symbol | Code   | Name          | Use |
| ------ |:------ |:------------- |:--- |
| COM    | K28.5  | Comma         | Starts every ordered set; symbol alignment |
| PAD    | K23.7  | Pad           | Link and Lane numbers not yet set, in TS1/TS2 during Configuration |
| SKP    | K28.0  | Skip          | The SKP ordered set, for clock-tolerance compensation |

**Framing symbols**: the DLL inserts and checks them (`retry_buffer.sv`, `dll_tx.sv`, `rx_framer.sv`); the MAC passes them on. Base 2.1 puts framing in the Physical Layer (4.2.2); our design puts it in the DLL.

| Symbol | Code   | Name          | Use |
| ------ |:------ |:------------- |:--- |
| STP    | K27.7  | Start TLP     | Starts a TLP |
| SDP    | K28.2  | Start DLLP    | Starts a DLLP |
| END    | K29.7  | End           | Ends a TLP or DLLP |
| EDB    | K30.7  | EnD Bad       | TX: a packet end to the MAC. RX: the PHY puts it, as a K symbol, in place of a symbol with an 8b/10b error; a TLP that ends in EDB with an inverted LCRC is dropped by the DLL, no Nak ([#29](https://github.com/chili-chips/openCologne-PCIE/issues/29)) |

The MAC sends and finds **TS1/TS2** in Polling, Configuration and Recovery. It sends **SKP** ordered sets: in L0 one, with four Idle data symbols, in the word; outside L0 two, right after an ordered set and right before the next, so those states carry ordered sets only ([#7](https://github.com/chili-chips/openCologne-PCIE/issues/7)). On RX it only checks that SKP keep coming; the SerDes passes them on unchanged, as both link partners share the REFCLK ([clock tolerance](../2.pipe/README.md#clock-tolerance-compensation)).

## Scrambling
Data (D) symbols are scrambled with the standard PCIe LFSR, **G(x) = x¹⁶ + x⁵ + x⁴ + x³ + 1**, seeded FFFFh by COM and advanced once per symbol but SKP (Base 2.1, 4.2.3). Not scrambled: K symbols, and on TX the TS1/TS2 data symbols. RX descrambles with the identical LFSR.

- **Disable Scrambling:** Training Control bit 3 turns both off. The MAC sets it from two consecutive TS2 with the bit, in Configuration.Complete (Base 2.1, 4.2.6.3.5; [#10](https://github.com/chili-chips/openCologne-PCIE/issues/10)); it stays set until Detect or a new Configuration (from Polling or Recovery). The EP's own TS carry that bit, and Hot Reset or Disable Link only in those states, back to the host; never Loopback. Test: `make EP=rtl SCRAMBLE=0 run` (the RC sets the bit) and SVA #10.
- **RX, TS1/TS2:** they are looked for in the symbols as received, in every state, so the EP sees a TS1/TS2 in L0 too and follows the partner into Recovery ([#9](https://github.com/chili-chips/openCologne-PCIE/issues/9)).
- **TX, out of L0:** a TLP or DLLP the DLL has begun goes out whole before the first TS1 ("the Transmitter may complete any TLP or DLLP in progress", Base 2.1, 4.2.6.5; our choice). `mac_top` sends the DLL's words for 3 clocks after L0 (the DLL sees L0 a clock late, its words come a clock after), and on while they hold a packet. Without it, a TLP cut by the host's Recovery was lost until the host's Nak (`DL.SEQ` in the tester's `Retrain()`, BAR0 reads at hardware speed).
- **TX, out of electrical idle:** `mac_top` holds TxElecIdle until a word starts with COM. `mac_tx`'s words come a clock after the LTSSM's state, so one word of Idle data went out before the first TS1 (Base 2.1, 4.2.4; found by openPCIE_BFM's cocotb `PL.OS-ONLY`).

## Waiting for the PHY (PhyStatus)
The PHY answers each request with PhyStatus, and the LTSSM waits for it ([#12](https://github.com/chili-chips/openCologne-PCIE/issues/12)):

| When | It waits before |
|---|---|
| after reset | the first receiver detection |
| receiver detection | going on: to Polling if RxStatus says found, back to Detect.Quiet at once if not, for 2 µs at least |
| P1 to P0 (Detect to Polling) | leaving electrical idle: the first TS1 |
| P0 to P1 (back to Detect) | the next receiver detection |

A PHY that does not answer within 2 ms on the way to P0 sends the LTSSM back to Detect. The waits are what PIPE 7.1 asks for (8.2, 8.3, 8.7); the 2 µs and the 2 ms are our choice (PIPE 7.1, Table 6-7 leaves the error recovery to the MAC).

## A disturbed link: back without going down
Recovery.RcvrLock waits up to 24 ms for eight training sets (TS1 or TS2) in a row. If they never come, the next state depends on what did come (Base 2.1, 4.2.6.4.1, [#46](https://github.com/chili-chips/openCologne-PCIE/issues/46)):

| In those 24 ms | Next | The host |
|---|---|---|
| at least one good training set, with our Link and Lane numbers | Configuration | notices only a pause: LinkUp holds (Table 4-7), so the DLL and TL keep their state, the BARs included |
| none | Detect: the link goes down | must enumerate the EP again |

Entering Configuration, the EP sends PAD for both numbers until the host gives them anew. [`sim/tb_ltssm.sv`](sim/tb_ltssm.sv) (`bash run-ltssm.sh`) checks the choice; `make EP=rtl LOCK_TO=1` in [5.sim](../../5.sim/README.md) runs the whole 24 ms against the host model.

**Extended Synch** (Link Control bit 7): when the host sets it, Recovery.RcvrLock also waits until the EP has sent 1024 TS1 (4.2.6.4.1), about 66 µs, so a protocol analyzer on the line can lock. Linux leaves it clear. Tests: `tb_ltssm` step 7, and `make EP=rtl PROFILE=full A7RC_CASE=ext-synch` in [5.sim](../../5.sim/README.md).

## A receiver gone deaf in L0
The host may fall silent while the link is up: the SerDes loses symbol lock, or the host goes away. The LTSSM then goes to Recovery and trains the receiver anew ([#48](https://github.com/chili-chips/openCologne-PCIE/issues/48)). Both triggers are optional in Base 2.1, and only L0 may use them (4.2.4.6):

| In L0 | Base 2.1 | Then |
|---|---|---|
| no `RxValid` for 2 us: no symbol lock | 4.2.4.6: a Link Error may start a Recovery. The 2 us are our choice | Recovery.RcvrLock |
| no SKP ordered set for 128 us | Table 4-6: Electrical Idle inferred; 4.2.6.5: without an EIOS before it, Recovery | Recovery.RcvrLock |

If the host is heard again, the link is back in a few microseconds and nothing is lost: the DLL replays. If it has gone away, Recovery.RcvrLock times out to Detect after 24 ms, ready for it to come back. Tests: [`sim/tb_ltssm.sv`](sim/tb_ltssm.sv), and `make EP=rtl NO_SKP=1` in [5.sim](../../5.sim/README.md).

## Where it departs from PCIe 2.1

| What | Base 2.1 | Issue |
|---|---|---|
| Framing (STP, SDP, END, EDB) is done in the DLL, not the Physical Layer | 4.2.2 | |
| No clock tolerance compensation: common REFCLK only, by design ([why](../2.pipe/README.md#clock-tolerance-compensation)) | 4.2.7 | [#26](https://github.com/chili-chips/openCologne-PCIE/issues/26) |
| No L0s (required of every component), L1, L2, Loopback or Polling.Compliance | 4.2.6, 5.4.1 | [#11](https://github.com/chili-chips/openCologne-PCIE/issues/11) |
| Gen1 only: TS advertise 2.5 GT/s, no Recovery.Speed | 4.2.6.4 | |
| x1 only: no Configuration.Lanenum.Wait. Its 2 ms timeout is Lanenum.Accept's; the Lane number is taken as the host gives it, once | 4.2.6.3 | |
| Polling.Active times out straight to Detect | 4.2.6.2.1 | |

## Tests
| Bench | Checks |
|---|---|
| [`sim/tb_mac.sv`](sim/tb_mac.sv), `bash run-mac.sh` | `mac_rx` and `mac_tx` against a model that goes symbol by symbol through the spec: random Ordered Sets (EIOS among them), whole and broken, at every place of a word, packets, Idle data; RxValid low now and then, so that word comes with `rx_err`; random orders from the LTSSM |
| [`sim/tb_ltssm.sv`](sim/tb_ltssm.sv), `bash run-ltssm.sh` | `ltssm`: each count with one less and with enough, each timeout to the clock, each way out of each state. Disabled: from Configuration and Recovery.Idle, also with its Idle data sent, 16 to 32 TS1 on the line before the EIOS; Detect after the host's EIOS and idle exit, or 2 ms after entry without one. Hot Reset: TS1 until 2 ms after the host's last, then an EIOS and Detect, also when it starts on Recovery.Idle's timeout |
| [`../4.dll/sim`](../4.dll/sim/README.md), `bash run-dll-phy.sh` | two of these MACs, with DLLs and SerDes models, against each other |
| [5.sim](../../5.sim/README.md), `make EP=rtl run` | the whole endpoint against the host model |

## References
- [PIPE Specs, Sept. 2025, v7.1](https://cdrdv2-public.intel.com/643108/643108_PIPE_Arch_Spec_Rev_7_1.pdf)
- [Simon Southwell's Primer](https://www.linkedin.com/pulse/pci-express-primer-1-overview-physical-layer-simon-southwell/)
- [MAC Overview](./0.doc/MAC_Overview.pdf) (from gatemate-pipe, of the MAC this one started from)

--------------------
#### End of Document
