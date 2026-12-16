# PCIe MAC Layer

The MAC started as Cologne Chip's [gatemate-pipe](https://github.com/colognechip/gatemate-pipe), as PIPE ([2.pipe](../2.pipe)) and the DLL ([4.dll](../4.dll)) did. It was written anew in December 2026.

## Description
The **Media Access Control (MAC)** is the logical sub-block of the PCIe **Physical Layer**, between the **Data Link Layer (DLL)** above and the **PIPE interface / SerDes PHY** below.

- **TX:** turns the DLL's byte stream into a scrambled symbol stream for the PHY; **RX** does the reverse.
- **Link:** owns bring-up and maintenance through the **Link Training and Status State Machine (LTSSM)**.
- **Soft RTL** in the FPGA fabric. **8b/10b** encode/decode, the **elastic buffer** and **word alignment** are done by the GateMate SerDes, behind [PIPE](../2.pipe/README.md).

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
| `mac.ltssm_state` | out | LTSSM state (`ltssm_state_e` in `mac_pkg`); `dll_top` raises the DLL's link up when it reaches L0. |
| `mac.skp_due`     | out | An SKP ordered set waits for a word with no packet in it. With TLPs back to back there is none, so the DLL leaves one word free after the TLP going out (4.2.7.1, [#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)). |

### Downstream — PIPE / PHY
`pipe_if.mac pipe`: `pclk`, `tx`/`rx` (`pipe_sym_t`: `data[63:0]`, `kcode[7:0]`), the command signals (`reset_n`, driven by `pcie_core`, `power_down[1:0]`, `tx_elec_idle`, `tx_detect_rx`, `rx_polarity`) and the status signals (`phy_status`, `rx_elec_idle`, `rx_valid`, `rx_status[2:0]`). Descriptions, 32-/64-bit datapath handling and `RxStatus` encoding: [PIPE](../2.pipe/README.md).

## LTSSM
The heart of the MAC control plane. Top-level states for endpoint bring-up:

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
| Link control | Disabled, Loopback, Hot Reset | as an Upstream Port, from the host: Hot Reset (two TS1 with the bit in Recovery.Idle; TS1 with it back, 2 ms after the host's last, then an EIOS (4.2.4.2) and Detect; LinkUp 0, so DL_Down resets the DLL, the TL and the configuration space, 4.2.6.11, 2.9.1) and Disabled (two TS1 with Disable Link in Configuration.Linkwidth.Start or Recovery.Idle; 17 TS1 with the bit, EIOS, electrical idle, then Detect when the host leaves electrical idle, 4.2.6.9). No Loopback |
| Speed change | Recovery.Speed | none: Gen1 only |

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
| EDB    | K30.7  | EnD Bad       | TX: a packet end to the MAC. RX: the PHY puts it in place of a symbol with an 8b/10b error; a TLP that ends in EDB with an inverted LCRC is dropped by the DLL, no Nak ([#29](https://github.com/chili-chips/openCologne-PCIE/issues/29)) |

Ordered sets generated/detected by the MAC: **TS1/TS2** (Polling, Configuration, Recovery), **SKP** (sent only: in L0 one SKP ordered set and four Idle data symbols in the word; outside L0 two SKP ordered sets, right after an ordered set and right before the next, so Polling, Configuration and Recovery carry ordered sets only ([#7](https://github.com/chili-chips/openCologne-PCIE/issues/7)); RX only checks that they keep coming, and the SerDes passes them on unchanged). The SerDes does no clock compensation: clock correction is off (`RX_CLKCOR_USE` left at 0 in `phy_top.sv`, as in Cologne Chip's wrapper), so its elastic buffer neither adds nor removes SKP symbols, and `RxStatus` never reports it. Both link partners must run from the same REFCLK.

## Scrambling
Data (D) symbols are scrambled with the standard PCIe LFSR, **G(x) = x¹⁶ + x⁵ + x⁴ + x³ + 1**, seeded FFFFh by COM and advanced once per symbol but SKP (Base 2.1, 4.2.3). Not scrambled: K symbols, and on TX the TS1/TS2 data symbols. RX descrambles with the identical LFSR.

- **Disable Scrambling:** Training Control bit 3 turns both off. The MAC sets it from two consecutive TS2 with the bit, in Configuration.Complete (Base 2.1, 4.2.6.3.5; [#10](https://github.com/chili-chips/openCologne-PCIE/issues/10)); it stays set until Detect or a new Configuration (from Polling or Recovery). The EP's own TS carry that bit, and Hot Reset or Disable Link only in those states, back to the host; never Loopback. Test: `make EP=rtl SCRAMBLE=0 run` (the RC sets the bit) and SVA #10.
- **RX, TS1/TS2:** they are looked for in the symbols as received, in every state, so the EP sees a TS1/TS2 in L0 too and follows the partner into Recovery ([#9](https://github.com/chili-chips/openCologne-PCIE/issues/9)).
- **TX, out of L0:** a TLP or DLLP the DLL has begun goes out whole before the first TS1 ("the Transmitter may complete any TLP or DLLP in progress", Base 2.1, 4.2.6.5, L0 to Recovery; our choice). `mac_top` sends the DLL's words for 3 clocks after L0 (the DLL sees L0 a clock late, its words come a clock after) and on while they hold a packet. Before, a TLP the host's Recovery cut was lost until the host's Nak: the tester's `Retrain()` with BAR0 reads at hardware speed (`PLUS_EDUBOS5 = 0`) showed it as `DL.SEQ` (2026-12-07).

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
The host may stop being heard while the link is up: the SerDes loses symbol lock, or the host goes away. The LTSSM then goes to Recovery, which trains the receiver anew ([#48](https://github.com/chili-chips/openCologne-PCIE/issues/48)). Both triggers are optional in Base 2.1, and only L0 may use them (4.2.4.6):

| In L0 | Base 2.1 | Then |
|---|---|---|
| no `RxValid` for 2 us: no symbol lock | 4.2.4.6: a Link Error may start a Recovery. The 2 us are our choice | Recovery.RcvrLock |
| no SKP ordered set for 128 us | Table 4-6: Electrical Idle inferred; 4.2.6.5: without an EIOS before it, Recovery | Recovery.RcvrLock |

If the host is heard again, the link is back in a few microseconds and nothing is lost: the DLL replays. If it has gone away, Recovery.RcvrLock times out to Detect after 24 ms, ready for it to come back. Tests: [`sim/tb_ltssm.sv`](sim/tb_ltssm.sv), and `make EP=rtl NO_SKP=1` in [5.sim](../../5.sim/README.md).

## Where it departs from PCIe 2.1

| What | Base 2.1 | Issue |
|---|---|---|
| Framing (STP, SDP, END, EDB) is done in the DLL, not the Physical Layer | 4.2.2 | |
| No clock tolerance compensation: SerDes clock correction off; common REFCLK only | 4.2.7 | |
| No L0s (required of every component), L1, L2, Loopback or Polling.Compliance | 4.2.6, 5.4.1 | [#11](https://github.com/chili-chips/openCologne-PCIE/issues/11) |
| Gen1 only: TS advertise 2.5 GT/s, no Recovery.Speed | 4.2.6.4 | |
| x1 only: no Configuration.Lanenum.Wait. Its 2 ms timeout is Lanenum.Accept's; the Lane number is taken as the host gives it, once | 4.2.6.3 | |
| Polling.Active times out straight to Detect | 4.2.6.2.1 | |

## Tests
| Bench | Checks |
|---|---|
| [`sim/tb_mac.sv`](sim/tb_mac.sv), `bash run-mac.sh` | `mac_rx` and `mac_tx` against a model that goes symbol by symbol through the spec: random Ordered Sets, whole and broken, at every place of a word, packets, Idle data; random orders from the LTSSM |
| [`sim/tb_ltssm.sv`](sim/tb_ltssm.sv), `bash run-ltssm.sh` | `ltssm`: each count with one less and with enough, each timeout to the clock, each way out of each state |
| [`../4.dll/sim`](../4.dll/sim/README.md), `bash run-dll-phy.sh` | two of these MACs, with DLLs and SerDes models, against each other |
| [5.sim](../../5.sim/README.md), `make EP=rtl run` | the whole endpoint against the host model |

## References
- [PIPE Specs, Sept. 2025, v7.1](https://cdrdv2-public.intel.com/643108/643108_PIPE_Arch_Spec_Rev_7_1.pdf)
- [Simon Southwell's Primer](https://www.linkedin.com/pulse/pci-express-primer-1-overview-physical-layer-simon-southwell/)
- [MAC Overview](./0.doc/MAC_Overview.pdf) (Cologne Chip's, of the MAC this one started from)

--------------------
#### End of Document
