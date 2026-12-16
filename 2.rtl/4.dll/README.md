# PCIe Data Link Layer (DLL)

## Description
The **Data Link Layer (DLL)** sits between the **Transaction Layer (TL)** above and the **Physical Layer (MAC + PIPE + PCS)** below. It makes the link *reliable*:

- wraps every outgoing TLP with a sequence number and a 32-bit LCRC;
- holds transmitted TLPs, up to 14, in a retry buffer until acknowledged;
- drives the ACK/NAK protocol, so corrupted or lost packets are replayed;
- generates and consumes DLLPs: ACK/NAK and flow-control;
- runs the **flow-control initialization** handshake before the link carries traffic.

Soft-core RTL in the FPGA fabric. Below it, the MAC and the GateMate SerDes handle the LTSSM, 8b/10b and the serial link, reached through the PHY interface. `DATA_WIDTH` is **64 bits** (`DATA_BYTES = 8`, PCLK 31.25 MHz at Gen1), the only width built and tested.

<div align="center"><img alt="Our PCIe EndPoint stack: GateMate SerDes, PIPE, MAC, then the Data Link Layer between the MAC and the Transaction Layer (dll_if), TRN2PIO bridge and CSR example" src="../../0.doc/2.rtl/pcie-ep-top-stack.png" width="35%"></div>

## Architecture
Five blocks. What goes to the MAC and the TL comes straight from registers or a block RAM:

```mermaid
flowchart LR
  mac_rx([MAC, received]) --> framer[rx_framer<br>aligns the packets] --> rx[dll_rx<br>CRC, LCRC, sequence number]
  rx -- TLPs, credits --> tl_rx([TL])
  rx -- Ack or Nak due --> tx[dll_tx<br>what goes out next]
  rx -- Ack or Nak received --> retry[retry_buffer<br>TLPs kept until Acked,<br>when to replay]
  tl_tx([TL]) -- TLPs --> retry -- TLP words --> tx --> mac_tx([MAC, to send])
  tl_tx -- credits --> tx
```

| Block | What it does |
| --- | --- |
| [`dll_top`](dll_top.sv) | the link's state: `DL_Inactive`, FC_INIT1, FC_INIT2, `DL_Active`; connects the rest |
| [`rx_framer`](rx_framer.sv) | finds STP and SDP at any byte and hands the packet on as it was on the wire, STP or SDP in byte 0. So END can only be in byte 7, or in byte 11, the middle of the next word |
| [`dll_rx`](dll_rx.sv) | checks DLLPs and TLPs, gives the TLPs to the TL as they come, with a verdict at the end, asks for Acks and Naks |
| [`retry_buffer`](retry_buffer.sv) | the TLPs to send (one block RAM), their sequence numbers and LCRC; acts on Acks and Naks; `REPLAY_TIMER`, `REPLAY_NUM` |
| [`dll_tx`](dll_tx.sv) | picks the next packet by priority, makes the DLLPs |

`dll_pkg` has the types and the two CRCs. Each is one flat XOR tree. The LCRC's takes the state in with the data, so there is no second tree for the state.

## The Interface
**Upstream** to the Transaction Layer, **downstream** to the Physical Layer. `dll_top` takes two interfaces, `dll_if.dll tl` (TL side) and `mac_if.dll mac` (MAC side); clock, reset and link up stay plain ports.

### Upstream — Transaction Layer (TL)
| Direction | Signal              | Description                                  | Width      |
| --------- |:------------------- |:-------------------------------------------- |:---------- |
| in        | `tl.tx_tlp`         | TLP word from TL (`tlp_beat_t`: valid, first, last, half = the last word holds one DW, data) | 68 bits |
| out       | `tl.tx_tlp_ready`   | Retry buffer can take a TLP                  | 1 bit      |
| in        | `tl.credits`        | Credits given to the host so far, for P and NP (`fc_cred_t`: header, data) | 2 × 20 bits |
| in        | `tl.credits_new`    | A pulse as they grow: an UpdateFC is due     | 2 bits     |
| out       | `tl.rx_tlp`         | TLP word to TL as it comes (`tlp_rx_t`: valid, first, last, half = the last word holds one DW, ok = the TLP is good, with its last word or a clock behind, data) | 69 bits    |
| out       | `tl.rx_dllp`        | Flow-control DLLP received (`fc_dllp_t`)     | 25 bits    |
| out       | `tl.dl_state`        | DL state of VC0 (debug)                      | 3 bits     |

### Downstream — Physical Layer
| Direction | Signal          | Description                                             | Width        |
| --------- |:--------------- |:------------------------------------------------------ |:------------ |
| in        | `phy_clk`       | PHY-domain clock                                       | 1 bit        |
| in        | `phy_reset`     | Async reset from the physical layer                    | 1 bit        |
| in        | `mac.rx.data`   | Receive data stream from the physical layer            | DATA_WIDTH   |
| in        | `mac.rx.kcode`  | K-character (control) markers for `mac.rx.data`        | DATA_WIDTH/8 |
| out       | `mac.tx.data`   | Transmit data stream to the physical layer             | DATA_WIDTH   |
| out       | `mac.tx.kcode`  | K-character (control) markers for `mac.tx.data`        | DATA_WIDTH/8 |

> `mac_if` connects the DLL to the MAC: the DLL drives `mac.tx` and reads `mac.rx`, each a `pipe_sym_t` (`data`, `kcode`). The DLL's own link-up, `linkup` in `dll_top`, is not the MAC's `mac.link_up`: it goes up in L0 and holds through Recovery.
>
> The DLL frames its own packets: STP ... END around a TLP, SDP ... END around a DLLP, and checks them on RX ([framing symbols](../3.mac/README.md#symbols-and-ordered-sets)).

## DLL Init FSM
Tracks whether the link is usable: `DL_Inactive` out of reset, `DL_Active` only once flow-control is initialized.

<div align="center"><img alt="DLL initialization state machine: DL_Inactive, then DL_Init with sub-states DL_INITFC1 and DL_INITFC2, then DL_Active; linkup = 0 or reset returns to DL_Inactive" src="./0.doc/DLL_Init_FSM.drawio.png" width="50%"></div>

| State         | Meaning / transition |
| ------------- |:-------------------- |
| `DL_Inactive` | Reset state; the DLL is idle. Move to `DL_Init` when `linkup = 1`. |
| `DL_Init`     | Runs flow-control initialization. Contains two sub-states, `DL_INITFC1 → DL_INITFC2`. Move to `DL_Active` when flow-control initialization succeeds. |
| `DL_Active`   | Normal operation; TLPs and DLLPs flow. |

Any state returns to `DL_Inactive` on `linkup = 0` or reset.

## Flow-control initialization
While in `DL_Init`, **all TLPs are blocked**. `DL_Init` has two sub-states:

- **`DL_INITFC1`**
  - Transmit and receive three InitFC1 DLLPs: `InitFC1-P`, `InitFC1-NP`, `InitFC1-Cpl`.
  - Repeat the three back to back while the exit conditions are not met ([#5](https://github.com/chili-chips/openCologne-PCIE/issues/5)).
  - Record the FC unit values, then move on to `DL_INITFC2`.
- **`DL_INITFC2`**
  - Transmit and receive three InitFC2 DLLPs: `InitFC2-P`, `InitFC2-NP`, `InitFC2-Cpl`.
  - Repeat the three back to back while the exit conditions are not met ([#5](https://github.com/chili-chips/openCologne-PCIE/issues/5)).
  - Ignore the FC unit values, then move on to `DL_Active`.

## Packet Structures

### TLP

<img alt="TLP packet structure" src="./0.doc/TLP_structure.png" width=632 height=300 />

- Framing tokens: `STP = 1111_1011`, `END = 1111_1101`, `EDB = 1111_1110`.
- **LCRC**: `G(x) = x³² + x²⁶ + x²³ + x²² + x¹⁶ + x¹² + x¹¹ + x¹⁰ + x⁸ + x⁷ + x⁵ + x⁴ + x² + x + 1`, initial value `FFFF_FFFFh`, bytes fed in LSb first, result inverted and bit-reversed.

### DLLP

<img alt="DLLP packet structure" src="./0.doc/DLLP_structure.png" width=700 height=300 />

`DLLP Type = {packet_type[1:0], update_type[1:0], 1'b0, VC[2:0]}`. `HdrFC` and `DataFC` go to the TL in `dll_if.rx_dllp` (`fc_dllp_t`: `hdr`, `data`); the `R` (reserved) bytes are not considered.

| Code (`byte 1`) | DLLP Type |
| --------------- |:--------- |
| `0000_0000`     | ACK |
| `0001_0000`     | NAK |
| `0010_0000`     | PM_Enter_L1 (currently not supported) |
| `0010_0001`     | PM_Enter_L23 (currently not supported) |
| `0010_0011`     | PM_Active_State_Request_L1 (currently not supported) |
| `0010_0100`     | PM_Request_Ack (currently not supported) |
| `0011_0000`     | Vendor specific (currently not supported) |
| `0100_0xxx`     | InitFC1-P  (`xxx` = virtual channel #) |
| `0101_0xxx`     | InitFC1-NP |
| `0110_0xxx`     | InitFC1-Cpl |
| `1100_0xxx`     | InitFC2-P |
| `1101_0xxx`     | InitFC2-NP |
| `1110_0xxx`     | InitFC2-Cpl |
| `1000_0xxx`     | UpdateFC-P |
| `1001_0xxx`     | UpdateFC-NP |
| `1010_0xxx`     | UpdateFC-Cpl |

- Framing tokens: `SDP = 0101_1100`, `END = 1111_1101`, `PAD = 1111_0111`.
- **CRC**: `G(x) = x¹⁶ + x¹² + x³ + x + 1`, initial value `FFFFh`, bytes fed in LSb first, result inverted and bit-reversed.
- PM and Vendor DLLPs are **not** supported in this first version of the DLL. Padding is not needed for the 32-bit and 64-bit datapaths.

### ACK/NAK
Field layout: `type | Reserved | AckNak_Seq_Num | 16-bit CRC`.

<img alt="Ack/Nak DLLP structure" src="./0.doc/AckNak_structure.png" width=700 height=175 />

| `type`       | Meaning |
| ------------ |:------- |
| `0000_0000b` | ACK |
| `0001_0000b` | NAK |

## TLP Handler

### TX
- The TL indicates the start and end of the TLP payload.
- The DLL stores the TLP payload in a buffer.
- Each TLP is assigned a **12-bit sequence number**.
- The TLP is protected by a **32-bit LCRC** (polynomial above); the result is complemented and the bits of each byte are stored in reversed order.
- **Error injection** (`PLUS_ERR_INJ`, a test of the host): `retry_buffer` corrupts the LCRC of one new TLP in N as it is read out, never the copy in the RAM, so the replay is good. Mode 1 flips bit 0 of its first byte; mode 2 marks that byte, and `pipe_top` sends it as `INJ_CODE10`, a 10-bit code that is no 8b/10b symbol, through the SerDes' 8b/10b bypass. The next one waits until the host has Acked the last, so the host's Naks equal the count.
- **Transmission priority**: TLP/DLLP already in progress → NAK → ACK → UpdateFC DLLP → other DLLPs → TLP (new or replayed). A packet starts only in L0, InitFC1/InitFC2 aside: in Recovery the MAC sends ordered sets, so what is due waits for L0. One in progress as the LTSSM leaves L0 is cut (4.2.6.5 permits completing it, does not require it): a TLP is replayed, and back in L0 an Ack and an UpdateFC of every class go at once, in case one was cut ([#32](https://github.com/chili-chips/openCologne-PCIE/issues/32)). A link down clears the Acks, Naks and DLLPs scheduled.

### RX
A TLP is judged once, at its END, when its LCRC is known (3.5.3.1). The TL has its words by then: its queue keeps them if the verdict is good, and the next TLP overwrites them if not. So the DLL needs no receive buffer.

| The TLP | Answer |
| --- | --- |
| a Receiver Error, a bad LCRC, EDB with any but the inverted LCRC, or no END before the next packet | dropped, a NAK |
| nullified: EDB and the inverted LCRC | dropped, no answer ([#29](https://github.com/chili-chips/openCologne-PCIE/issues/29)) |
| the expected sequence number (`NEXT_RCV_SEQ`) | to the TL, an ACK |
| an old one: `(NEXT_RCV_SEQ − TLP_Seq_Num) mod 4096 ≤ 2048` | dropped, an ACK |
| any other | dropped, a NAK |

- Every ACK and NAK carries the number of the last TLP accepted.
- One NAK until a good TLP (`NAK_SCHEDULED`, [#44](https://github.com/chili-chips/openCologne-PCIE/issues/44)): the TLPs behind a bad one are out of sequence and dropped with no NAK of their own. A corrupt TLP is reported each time, one out of sequence only with its NAK.
- An ACK is sent as soon as it is due; there is no `AckNak_LATENCY_TIMER` yet. ACKs that wait behind a TLP merge into one.
- TLPs may come back to back, with no gap ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)). A TLP of any length with a good LCRC is Acked and handed on (3.5.3.1); one longer than its header or Max_Payload_Size is the TL's to drop as Malformed (2.2.2). A TLP without END ends at the next STP or SDP: a Bad TLP, Nak. The EP never nullifies a TLP it sends.

## DLLP Handler

### RX
- `rx_framer` hands a DLLP over as one word; `dll_rx` checks its CRC.
  - CRC fail → discard the packet.
  - CRC pass → forward the data to the TL with `tl.rx_dllp.valid` set.
- For ACK / NAK:
  - **ACK** → release all unacknowledged TLPs in the retry buffer at and below the sequence number in the ACK, and update `ACKD_SEQ` to `Ack_Seq_Num`.
  - **NAK** → release the TLPs up to its sequence number (as an ACK does), then retransmit the rest; a NAK of `ACKD_SEQ` retransmits all.
  - An ACK or NAK naming a TLP never sent (past `NEXT_TRANSMIT_SEQ` − 1) is a Data Link Protocol Error: reported and ignored (3.5.2.1). One older than `ACKD_SEQ` is ignored, no error (Figure 3-16).

### TX
- `tl.credits_new` from the TL asks for an UpdateFC; it carries `tl.credits` as they are when it goes out, so one can stand for several.
- Received TLP LCRC fails: send a **NAK** with the sequence number of the last TLP received intact; passes: an **ACK** with the error-free packet's sequence number.

## Retry Buffer
- **14 slots** in one block RAM, each for a largest TLP: STP, sequence number, LCRC and END included, as it goes out ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)). `RETRY_ADDR_WIDTH` in [`top_pkg`](../top_pkg.sv) sets the RAM's size.
- **Sent back to back.** The next TLP follows in the clock after END, unless a DLLP waits, or an SKP ordered set (`mac.skp_due`). So EP → host runs near the line rate ([measured](../8.dma/README.md#performance-the-numbers-behind-the-chart)).
- **Release** follows `ACKD_SEQ` alone: an Ack frees every slot up to the TLP it names.
- **Replay**, on a NAK or when `REPLAY_TIMER` expires (3.5.2.1), goes back to the first TLP not Acked, once the TLP in flight is out. If an Ack comes meanwhile, the replay skips what it covers (5.sim SVA `a_release`).
- **`REPLAY_TIMER`** runs while a TLP sent is not Acked, in L0 only, from the last Symbol of the first one. An Ack that releases a TLP restarts it, and so does a replay. It expires after 1400 Symbol Times at Max_Payload_Size 128 and 2480 at 256, just inside Table 3-4's 711 and 1248 +100% (x1): so a host with slow Acks, as a Raspberry Pi CM5 (about 1000), causes no replays.
- **`REPLAY_NUM`** counts the replays, cleared by an Ack or Nak that releases a TLP. When it rolls over from 3 to 0, the DLL asks the LTSSM for Recovery (`mac.retrain`, L0 to Recovery as 4.2.6.5 allows) and replays once the link is back in L0. A replay asked while the partner retrains waits for L0 too.
- **Link down:** the sequence numbers start over, and the TL empties its queues.

## Errors to the TL
`tl.dl_err` (`dl_err_t`) gives the TL a one-PCLK pulse per error; the TL logs and signals them (6.2.5, [5.tlp](../5.tlp/README.md#error-handling)):
- **Correctable**: Receiver Error (an 8b/10b error in a TLP or DLLP); Bad TLP (its Nak: a bad LCRC, a sequence number out of order, an STP before END; not a nullified TLP); Bad DLLP (a bad CRC); `REPLAY_NUM` Rollover; Replay Timer Timeout.
- **Fatal**: Data Link Protocol Error.

## Where it departs from PCIe 2.1

| What | Base 2.1 | Issue |
|---|---|---|
| The DLL frames its packets (STP, SDP, END); the spec puts framing in the Physical Layer | 4.2.2 | |
| No `AckNak_LATENCY_TIMER`: one Ack per TLP, sent at once | 3.5.3.1 | |
| FC_INIT2 waits for all three InitFC2 (or an UpdateFC or a TLP), not any one InitFC2 | 3.3.1 | |
| A Receiver Error is reported only in a TLP or DLLP, not for an 8b/10b error between packets | 4.2.4.6 | |
| No PM DLLPs: D3hot does not take the link to L1 | 3.4, 5.3.2.1 | |

## Sources and testbench
The DLL sources are in this folder. Cologne Chip's block testbench, `sim/tb_dll_logic.sv` in [gatemate-pipe](https://github.com/colognechip/gatemate-pipe), loops the DLL's `phy_tx_data` back into `phy_rx_data`:

| Step | Exercises |
|---|---|
| 1 | DLL Init FSM `DL_Inactive → DL_Init → DL_Active`, flow-control initialization |
| 2 | three TLPs from the TL, every received word checked |
| 3 | one TLP with its LCRC corrupted on the loopback: NAK and replay |
| 4 | an UpdateFC-P DLLP, its received fields checked |

It does not inject out-of-sequence or duplicate TLPs and checks no timers.

Our own DLL simulation, [`sim/run-dll-phy.sh`](#simulation-over-mac-pipe-and-serdes), runs similar steps between two DLLs, with the MAC, PIPE and SerDes BFM below each.

## Viewing the DLL in WaveCrux

Ferrite's [PCIe PIPE and Data Link Layer decoders](https://github.com/Ferrite-Engineering/wavecrux-decoders) (`wcx-pcie` 0.1.0 or later) in [WaveCrux](https://wavecrux.app) decode the DLL's PHY-side stream. Source: `sim/tb_dll_wavecrux.sv`, a fork of gatemate-pipe's `tb_dll_logic.sv` with the same test steps, whose TLPs carry real headers (MWr32, MWr64, CplD) so the decoders can name them.

To reproduce, from `2.rtl/4.dll`:

```
verilator --binary --timing --trace-fst --trace-structs -O0 -Wno-fatal --top-module tb_dll_wavecrux ../top_pkg.sv ../2.pipe/pipe_pkg.sv ../3.mac/mac_pkg.sv dll_pkg.sv ../3.mac/mac_if.sv $(ls *.sv | grep -v _pkg.sv) sim/rx_good.sv sim/tb_dll_wavecrux.sv sim/dll_wavecrux_view.sv
./obj_dir/Vtb_dll_wavecrux          # writes sim/dll_wavecrux.fst
```

Then, once per machine, add the unzipped `wcx-pcie` release under **Settings -> Extensions -> Decoder Plugins** in WaveCrux (1.0.1 or later), and open [`sim/tb.DLL-PIPE.wavecrux`](sim/tb.DLL-PIPE.wavecrux). It loads `dll_wavecrux.fst` from the same directory with all four decoders bound.

- [`sim/dll_wavecrux_view.sv`](sim/dll_wavecrux_view.sv) is `bind`-attached to the testbench and presents the stream under the names the decoders auto-bind to: **Tx** (orange) is DLL -> PHY, **Rx** (blue) is PHY -> DLL.
- The testbench loops Tx back into Rx through one register, so Rx runs one clock behind; `RxDataK` is `TxDataK` through the same register, as fed to the DLL's `phy_rx_data_k`.
- `-O0` matters: without it Verilator traces these copies as aliases of the original signals, and WaveCrux's signal pickers hide them.
- Decoder rows, top to bottom: Data Link Layer Tx, Data Link Layer Rx, PIPE Tx, PIPE Rx.

**The whole run.** Flow-control initialization, three TLPs each followed by an Ack, the TLP whose LCRC is corrupted on the way back (red), its Nak and replay, and a final UpdateFC:

<img alt="WaveCrux view of the whole DLL testbench run" src="./0.doc/wavecrux-dll-overview.png" width=900 />

**Flow-control initialization.** One DLLP per clock, each framed by SDP on lane 0 and END on lane 7 (`TxDataK` = `81`). The DLL advertises its receive credits for Posted, Non-Posted and Completion traffic. The picture shows the fixed credits of its time, `InitFC1-P H=32 D=1008`, `InitFC1-NP H=32 D=1`, `InitFC1-Cpl H=0 D=0` (0 means infinite); today they are `dll_pkg`'s `INIT_*`: P `H=8 D=64`, NP `H=8 D=8`, Cpl infinite. The PIPE decoder counts the 6 symbols between SDP and END:

<img alt="WaveCrux view: InitFC1 DLLPs" src="./0.doc/wavecrux-dll-fc-init.png" width=900 />

**A TLP.** `MWr32` with sequence number 0 and a 3-DW payload: STP on lane 0 (`TxDataK` = `01`), the sequence number, the 3-DW header, the payload, the LCRC and END on lane 7 (`80`). The 30 symbols are the 2 sequence bytes, 24 TLP bytes and 4 LCRC bytes:

<img alt="WaveCrux view: an MWr32 TLP" src="./0.doc/wavecrux-dll-tlp.png" width=900 />

**A corrupted LCRC.** The testbench flips bit 40 of the last word on the way back (`fd2eb881...` sent, `fd2eb981...` received). The Rx Data Link Layer decoder reports `LCRC mismatch`, and so does the DLL: it answers `Nak seq=2`, naming the last TLP it received intact (at 1.72 us in the overview):

<img alt="WaveCrux view: TLP with a corrupted LCRC" src="./0.doc/wavecrux-dll-lcrc-error.png" width=900 />

**The replay.** The retry buffer resends the TLP with the same sequence number; the Tx decoder marks it `(replay)`. Rx receives it intact and answers `Ack seq=3` (at 2.0 us). The Rx row does not say `(replay)`, as the first copy never arrived intact:

<img alt="WaveCrux view: the replayed TLP" src="./0.doc/wavecrux-dll-replay.png" width=900 />

## Simulation with pcieVHost

> **pcieVHost is a Root Complex model written in C.** Its **PIPE interface** connects directly to our **MAC layer**, so traffic passes through our MAC (LTSSM, ordered sets, packet framing) and the DLL: this tests **both the MAC and the DLL** against an independent link partner.

Pictures from Cologne Chip's test in the [`dll_test` branch of gatemate-pipe](https://github.com/colognechip/gatemate-pipe/tree/dll_test) (`sim/pcievhost_test`), scrambling disabled on both sides, decoded with the WaveCrux PCIe decoders above. Our own runs against pcieVHost are in [`5.sim`](../../5.sim). Signals:
- `LinkDownData`/`LinkDownDataK`: pcieVHost (Root Complex) -> our MAC.
- `LinkUpData`/`LinkUpDataK`: our MAC -> pcieVHost.

**Link number detection.** In Configuration, pcieVHost, as the downstream port, proposes a link number by sending TS1 with `link=0 lane=PAD`. Our MAC first sends TS1 with `link=PAD lane=PAD`, then echoes `link=0` back:

<img alt="pcieVHost simulation: link number detection" src="./0.doc/LinkNum_Detection.png" width=900 />

**Lane number detection.** pcieVHost then assigns the lane number by sending TS1 with `link=0 lane=0`, while our MAC is still sending `link=0 lane=PAD`. Once the lane number is accepted, both sides complete Configuration and the LTSSM enters L0:

<img alt="pcieVHost simulation: lane number detection" src="./0.doc/LaneNum_Detection.png" width=900 />

**InitFC1.** With the link up, the DLL enters `DL_INITFC1` and sends `InitFC1-P`, `InitFC1-NP` and `InitFC1-Cpl`, one DLLP per clock with SDP on lane 0 and END on lane 7 (`LinkUpDataK` = `81`). pcieVHost answers with its own InitFC1 set, not aligned to a lane boundary: its first SDP sits on lane 6 (`LinkDownDataK` = `40`), so each DLLP spans two words. This confirms the DLL detects DLLPs at any SDP position:

<img alt="pcieVHost simulation: InitFC1 sequence" src="./0.doc/INITFC1.png" width=900 />

**InitFC2.** Both sides move on to `DL_INITFC2` and exchange `InitFC2-P`, `InitFC2-NP` and `InitFC2-Cpl`, after which the DLL is in `DL_Active`:

<img alt="pcieVHost simulation: InitFC2 sequence" src="./0.doc/INITFC2.png" width=900 />

**TLP received.** pcieVHost sends its first TLP, a `CfgWr0` with sequence number 0 and a 1-DW payload (22 symbols from STP to END). STP is on lane 6 (`LinkDownDataK` = `40`) and END on lane 5 of the last word (`20`):

<img alt="pcieVHost simulation: CfgWr0 TLP received by the DLL" src="./0.doc/TLP_received.png" width=900 />

**Returned ACK.** The DLL checks the LCRC and the sequence number, forwards the TLP to the TL and returns `Ack seq=0` to pcieVHost:

<img alt="pcieVHost simulation: Ack returned by the DLL" src="./0.doc/Returned_ACK.png" width=900 />

## Simulation over MAC, PIPE and SerDes

`sim/run-dll-phy.sh` runs this DLL over the MAC/LTSSM, the PIPE logic and the opensource SerDes BFM, two link partners on a bit-level serial link: LTSSM training to L0, InitFC, TLPs both ways, NAK and replay of a TLP corrupted on the wire, and an UpdateFC DLLP. Built with `PLUS_ERR_INJ = 1`, a step 11 has the EP corrupt one TLP in 2, an LCRC bit and then an invalid 8b/10b code: each is Naked once, counted by the RC (Bad TLP, Receiver Error), and replayed good. See [sim/README.md](sim/README.md).

```sh
bash 2.rtl/4.dll/sim/run-dll-phy.sh
```

## References
- [PIPE Specs, Sept. 2025, v7.1](https://cdrdv2-public.intel.com/643108/643108_PIPE_Arch_Spec_Rev_7_1.pdf)
- [Simon Southwell's Primer](https://www.linkedin.com/pulse/pci-express-primer-1-overview-physical-layer-simon-southwell/)
- [DLL Overview](0.doc/DLL_draft_v2.pdf)
- [openPCIE Controller White Paper](0.doc/opensource-PCIE-Controller.applsci-16-03409.pdf)
- [openPCIE Controller repo](https://github.com/isomoye-msu/pcie_datalink_layer)

--------------------
#### End of Document
