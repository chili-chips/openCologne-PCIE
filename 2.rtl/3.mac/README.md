# PCIe MAC Layer

This folder (`ccfpga_*`) started as Cologne Chip's [gatemate-pipe](https://github.com/colognechip/gatemate-pipe); we forked it and maintain it here, with PIPE ([2.pipe](../2.pipe)) and the DLL ([4.dll](../4.dll)).

## Description
The **Media Access Control (MAC)** is the logical sub-block of the PCIe **Physical Layer**, between the **Data Link Layer (DLL)** above and the **PIPE interface / SerDes PHY** below.

- **TX:** turns the DLL's byte stream into a scrambled symbol stream for the PHY; **RX** does the reverse.
- **Link:** owns bring-up and maintenance through the **Link Training and Status State Machine (LTSSM)**.
- **Soft RTL** in the FPGA fabric. **8b/10b** encode/decode, the **elastic buffer** and **word alignment** are done by the GateMate SerDes, behind [PIPE](../2.pipe/README.md).

<div align="center">
  <img alt="Position of the MAC layer in the PCIe stack" width="50%" src="../1.phy/0.doc/PHY-Layers-GateMate.drawio.png">
</div>

## Architecture
A transmit datapath, a receive datapath, and the control plane binding them.

<img alt="MAC block diagram" src="./0.doc/MAC_Block_Diagram.png" width=700 height=457 />

- **TX datapath**: receive framed packets from DLL → scrambling → `TxData`/`TxDataK` to the PIPE interface.
- **RX datapath**: `RxData`/`RxDataK` from the PIPE interface → descrambling → packet detection → packet stream to the DLL.
- **LTSSM**: drives the PIPE command signals (`pipe.power_down`, `pipe.tx_detect_rx`, `pipe.tx_elec_idle`, `pipe.rx_polarity`, `pipe.tx_compliance`) and consumes the PIPE status signals (`pipe.phy_status`, `pipe.rx_valid`, `pipe.rx_elec_idle`, `pipe.rx_status`) to sequence the link through Detect → Polling → Configuration → L0, and Recovery.
- **Ordered-set generator/detector**: builds and recognises TS1/TS2, SKP used during link training.
- **Scrambler/descrambler**: LFSR applied to data symbols only; reset by COM and bypassed for training sequences and control symbols (RX in L0: see [Scrambling](#scrambling)).

## The Interface
**Upstream** to the Data Link Layer, **downstream** to the PIPE / PHY. `ccfpga_mac_top` takes two interfaces, `mac_if.mac mac` (DLL side) and `pipe_if.mac pipe`; its reset `i_reset_n` stays a plain port.

### Upstream — Data Link Layer
| Signal            | Dir | Description |
| ----------------- |:---:|:----------- |
| `mac.tx.data`     | in  | Byte stream of the packet to transmit. |
| `mac.tx.kcode`    | in  | Control flags of the byte stream to transmit. |
| `mac.rx.data`     | out | Descrambled byte stream from PHY, in L0 only: the bytes of each packet, from its STP or SDP to its END or EDB, in their places in the word; every other byte D0.0 (data 00, K 0), also the COM and SKP of an SKP Ordered Set ([#8](https://github.com/chili-chips/openCologne-PCIE/issues/8)). |
| `mac.rx.kcode`    | out | Control flags of the received byte stream. |
| `mac.link_up`     | out | LTSSM in L0 or Recovery. `dll_top` raises the DLL's link up in L0 and holds it through Recovery, until `mac.link_up` drops. |
| `mac.ltssm_state` | out | LTSSM state (`ccfpga_LTSSM_fsm` encoding); `dll_top` raises the DLL's link up when it reaches L0. |
| `mac.skp_due`     | out | An SKP ordered set waits for a word with no packet in it. With TLPs back to back there is none, so the DLL leaves one word free after the TLP going out (4.2.7.1, [#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)). |

### Downstream — PIPE / PHY
`pipe_if.mac pipe`: `pclk`, `tx`/`rx` (`pipe_sym_t`: `data[63:0]`, `kcode[7:0]`), the command signals (`reset_n`, driven by `pcie_core`, `power_down[1:0]`, `tx_elec_idle`, `tx_detect_rx`, `tx_compliance[7:0]`, `rx_polarity`) and the status signals (`phy_status`, `rx_elec_idle`, `rx_valid`, `rx_status[2:0]`). Descriptions, 32-/64-bit datapath handling and `RxStatus` encoding: [PIPE](../2.pipe/README.md).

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
  <img alt="Our LTSSM: Detect, Polling, Configuration, L0, Recovery, with the PIPE power state of each" width="60%" src="./0.doc/MAC_LTSSM.drawio.png">
</div>

**Against the full LTSSM** (Base 2.1, 4.2.5), with the PIPE power state of each state:

<div align="center">
  <img alt="The full PCIe LTSSM with the PIPE power states" width="50%" src="./0.doc/MAC_LTSSM_full.png">
</div>

| | Full LTSSM | Ours |
|---|---|---|
| States | 11: Detect, Polling, Configuration, L0, L0s, L1, L2, Recovery, Disabled, Loopback, Hot Reset | 5: Detect, Polling, Configuration, L0, Recovery |
| PIPE power states | P0, P0s, P1, P2 | P1 in Detect, P0 elsewhere |
| Low power | L0s, L1, L2 | none |
| Link control | Disabled, Loopback, Hot Reset | none |
| Speed change | Recovery.Speed | none: Gen1 only |

## Symbols and Ordered Sets
The MAC uses the PHY's control-symbol flags (`TxDataK`/`RxDataK`); 8b/10b lives in the SerDes. The control symbols (K-codes), by who handles them:

**Ordered-set symbols**: the MAC builds them (`ccfpga_send_OS.sv`) and detects COM, TS1/TS2 and PAD (`ccfpga_OS_process.sv`); SKP it only sends.

| Symbol | Code   | Name          | Use |
| ------ |:------ |:------------- |:--- |
| COM    | K28.5  | Comma         | Starts every ordered set; symbol alignment |
| PAD    | K23.7  | Pad           | Link and Lane numbers not yet set, in TS1/TS2 during Configuration |
| SKP    | K28.0  | Skip          | The SKP ordered set, for clock-tolerance compensation |

**Framing symbols**: the DLL inserts and checks them (`retry_buffer.sv`, `dll_tx.sv`, `rx_framer.sv`); the MAC only watches them for where a packet starts and ends (`ccfpga_send_data.sv`, `ccfpga_rx_MAC_data.sv`). Base 2.1 puts framing in the Physical Layer (4.2.2); our design puts it in the DLL.

| Symbol | Code   | Name          | Use |
| ------ |:------ |:------------- |:--- |
| STP    | K27.7  | Start TLP     | Starts a TLP |
| SDP    | K28.2  | Start DLLP    | Starts a DLLP |
| END    | K29.7  | End           | Ends a TLP or DLLP |
| EDB    | K30.7  | EnD Bad       | TX: a packet end to the MAC. RX: the PHY puts it in place of a symbol with an 8b/10b error; a TLP that ends in EDB with an inverted LCRC is dropped by the DLL, no Nak ([#29](https://github.com/chili-chips/openCologne-PCIE/issues/29)) |

Ordered sets generated/detected by the MAC: **TS1/TS2** (Polling, Configuration, Recovery), **SKP** (sent only: in L0 one SKP ordered set and four Idle data symbols in the word; outside L0 two SKP ordered sets, right after an ordered set and right before the next, so Polling, Configuration and Recovery carry ordered sets only ([#7](https://github.com/chili-chips/openCologne-PCIE/issues/7)); RX only checks that they keep coming, and the SerDes passes them on unchanged). The SerDes does no clock compensation: clock correction is off (`RX_CLKCOR_USE` left at 0 in `phy_top.sv`, as in Cologne Chip's wrapper), so its elastic buffer neither adds nor removes SKP symbols, and `RxStatus` never reports it. Both link partners must run from the same REFCLK.

## Scrambling
Data (D) symbols are scrambled with the standard PCIe LFSR, **G(x) = x¹⁶ + x⁵ + x⁴ + x³ + 1**, seeded FFFFh by COM and advanced once per symbol but SKP (Base 2.1, 4.2.3). Not scrambled: K symbols, and on TX the TS1/TS2 data symbols. RX descrambles with the identical LFSR.

- **Disable Scrambling:** Training Control bit 3 turns both off. The MAC sets it from two consecutive TS2 with the bit, in Configuration.Complete (Base 2.1, 4.2.6.3.5; [#10](https://github.com/chili-chips/openCologne-PCIE/issues/10)); it stays set until Detect or a new Configuration (from Polling or Recovery). The EP's own TS carry that bit and no other Training Control bit: it has no Hot Reset, Disable Link or Loopback. Test: `make EP=rtl SCRAMBLE=0 run` (the RC sets the bit) and SVA #10.
- **RX, TS1/TS2:** the ordered-set detector reads the symbols as received, before the descrambler, so it sees a TS1/TS2 in L0 too and the EP follows the partner into Recovery ([#9](https://github.com/chili-chips/openCologne-PCIE/issues/9)). The DLL gets the descrambled symbols; the descrambler works on all data symbols in L0, Configuration.Idle and PRE_L0 (the cycle before L0), and on none in the other states.

## Waiting for the PHY (PhyStatus)
The PHY answers each request with PhyStatus, and the LTSSM waits for it ([#12](https://github.com/chili-chips/openCologne-PCIE/issues/12)):

| When | It waits before |
|---|---|
| after reset | the first receiver detection |
| receiver detection | going on: to Polling if RxStatus says found, back to Detect.Quiet at once if not, for 1 µs at least |
| P1 to P0 (Detect to Polling) | leaving electrical idle: the first TS1 |
| P0 to P1 (back to Detect) | the next receiver detection |

A PHY that does not answer within 2 ms on the way to P0 sends the LTSSM back to Detect. The waits are what PIPE 7.1 asks for (8.2, 8.3, 8.7); the 1 µs and the 2 ms are our choice (PIPE 7.1, Table 6-7 leaves the error recovery to the MAC).

## A disturbed link: back without going down
Recovery.RcvrLock waits up to 24 ms for eight training sets (TS1 or TS2) in a row. If they never come, the next state depends on what did come (Base 2.1, 4.2.6.4.1, [#46](https://github.com/chili-chips/openCologne-PCIE/issues/46)):

| In those 24 ms | Next | The host |
|---|---|---|
| at least one good training set, with our Link and Lane numbers | Configuration | notices only a pause: LinkUp holds (Table 4-7), so the DLL and TL keep their state, the BARs included |
| none | Detect: the link goes down | must enumerate the EP again |

Entering Configuration, the EP sends PAD for both numbers until the host gives them anew. [`sim/tb_ltssm.sv`](sim/tb_ltssm.sv) (`bash run-ltssm.sh`) checks the choice; `make EP=rtl LOCK_TO=1` in [5.sim](../../5.sim/README.md) runs the whole 24 ms against the host model.

## A receiver gone deaf in L0
The host may stop being heard while the link is up: the SerDes loses symbol lock, or the host goes away. [`mac_rx_watch`](mac_rx_watch.sv) then takes the LTSSM to Recovery, which trains the receiver anew ([#48](https://github.com/chili-chips/openCologne-PCIE/issues/48)). Both triggers are optional in Base 2.1, and only L0 may use them (4.2.4.6):

| In L0 | Base 2.1 | Then |
|---|---|---|
| no `RxValid` for 2 us: no symbol lock | 4.2.4.6: a Link Error may start a Recovery. The 2 us are our choice | Recovery.RcvrLock |
| no SKP ordered set for 128 us | Table 4-6: Electrical Idle inferred; 4.2.6.5: without an EIOS before it, Recovery | Recovery.RcvrLock |

If the host is heard again, the link is back in a few microseconds and nothing is lost: the DLL replays. If it has gone away, Recovery.RcvrLock times out to Detect after 24 ms, ready for it to come back. Tests: [`sim/tb_rx_watch.sv`](sim/tb_rx_watch.sv), and `make EP=rtl NO_SKP=1` in [5.sim](../../5.sim/README.md).

## Where it departs from PCIe 2.1

| What | Base 2.1 | Issue |
|---|---|---|
| Framing (STP, SDP, END, EDB) is done in the DLL, not the Physical Layer | 4.2.2 | |
| No clock tolerance compensation: SerDes clock correction off; common REFCLK only | 4.2.7 | |
| L0 goes to Recovery on two received TS1, not on a TS2 | 4.2.6.5 | |
| No L0s (required of every component), L1, L2, Disabled, Loopback, Hot Reset or Polling.Compliance | 4.2.6, 5.4.1 | [#11](https://github.com/chili-chips/openCologne-PCIE/issues/11) |
| Gen1 only: TS advertise 2.5 GT/s, no Recovery.Speed | 4.2.6.4 | |
| x1 only: Configuration.Lanenum.Wait is never entered | 4.2.6.3 | |
| Polling.Active times out straight to Detect | 4.2.6.2.1 | |

<!--## Prerequisites
The simulation can be run using the pcieVHost ... TODO

## Run Testbench
make -f makefile.ica run

## Testbench description
The testbench drives the MAC from both sides. On the downstream side it models the PIPE/SerDes responses (`pipe.phy_status`, `pipe.rx_valid`, `pipe.rx_status`, `pipe.rx`) so the LTSSM can be walked through Detect → Polling → Configuration → L0, including receiver detection and TS1/TS2 exchange. On the upstream side it injects TLP/DLLP packets to exercise framing, scrambling and the return path. Fault injection on the modelled receive symbols (bad 8b/10b, disparity, EDB) is used to check the error-handling and Recovery transitions.-->

## References
- [PIPE Specs, Sept. 2025, v7.1](https://cdrdv2-public.intel.com/643108/643108_PIPE_Arch_Spec_Rev_7_1.pdf)
- [Simon Southwell's Primer](https://www.linkedin.com/pulse/pci-express-primer-1-overview-physical-layer-simon-southwell/)
- [MAC Overview](./0.doc/MAC_Overview.pdf)

--------------------
#### End of Document
