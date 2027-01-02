# PCIe Data Link Layer (DLL)

## Description
Written in this NLnet-funded project, and rewritten in December 2026.

The **Data Link Layer (DLL)** sits between the **Transaction Layer (TL)** above and the **Physical Layer (MAC + PIPE + PCS)** below. Its job is to make the link *reliable*:

- it wraps every outgoing TLP with a sequence number and a 32-bit LCRC;
- it keeps up to 14 sent TLPs in a retry buffer until they are acknowledged;
- it runs the ACK/NAK protocol, so corrupted or lost packets are replayed;
- it sends and receives DLLPs: ACK/NAK and flow control;
- it runs the **flow-control initialization** handshake before the link carries traffic.

It is soft RTL in the FPGA fabric. Below it, the MAC and the GateMate SerDes handle the LTSSM, 8b/10b and the serial link. `DATA_WIDTH` is **64 bits** (`DATA_BYTES = 8`, PCLK 31.25 MHz at Gen1), the only width built and tested.

<div align="center"><img alt="Our PCIe EndPoint stack: GateMate SerDes, PIPE, MAC, then the Data Link Layer between the MAC and the Transaction Layer (dll_if), TRN2PIO bridge and CSR example" src="../../0.doc/2.rtl/pcie-ep-top-stack.png" width="35%"></div>

## Architecture
Five blocks. Everything that goes to the MAC and the TL comes straight from registers or a block RAM:

<div align="center"><img alt="DLL blocks: MAC to rx_framer to dll_rx, which passes TLPs and credits to the TL, asks dll_tx for Acks and Naks, and hands received Acks and Naks to retry_buffer. The TL's TLPs go into retry_buffer, then through dll_tx to the MAC; the TL's credits go to dll_tx" src="./0.doc/DLL_Architecture.drawio.png" width="80%"></div>

| Block | What it does |
| --- | --- |
| [`dll_top`](dll_top.sv) | the link state (`DL_Inactive`, FC_INIT1, FC_INIT2, `DL_Active`); connects the rest |
| [`rx_framer`](rx_framer.sv) | finds STP and SDP at any byte and passes the packet on with STP or SDP in byte 0. So END can only be in byte 7, or in byte 11 (the middle of the next word) |
| [`dll_rx`](dll_rx.sv) | checks DLLPs and TLPs, streams TLPs to the TL with a verdict at the end, asks for Acks and Naks |
| [`retry_buffer`](retry_buffer.sv) | the TLPs to send (one block RAM), their sequence numbers and LCRC; acts on Acks and Naks; `REPLAY_TIMER`, `REPLAY_NUM` |
| [`dll_tx`](dll_tx.sv) | picks the next packet by priority, builds the DLLPs |

`dll_pkg` holds the types and the two CRCs. Each CRC is one flat XOR tree. The LCRC tree takes the state in with the data, so no second tree is needed for the state.

## The Interface
`dll_top` has `dll_if.dll tl` up to the TL, two AXI-Stream `axis_if` for its TLPs, and `mac_if.dll mac` down to the MAC. Clock, reset and link up stay plain ports.

### Upstream — Transaction Layer (TL)
A TLP has no first flag: its first word is the one after tlast. A TLP cut short (no END) gets its tlast too, on its last word. The RAM keeps tkeep as one bit (`dll_pkg` `keep_to_half`, `half_to_keep`).

| Direction | Signal              | Description                                  | Width      |
| --------- |:------------------- |:-------------------------------------------- |:---------- |
| in        | `s_axis_tlp`        | TLP words from the TL: tdata, tvalid, tlast, tkeep `0Fh` on a last word of one DW, else `FFh` | 64 + 8 + 2 bits |
| out       | `s_axis_tlp.tready` | a TLP may start: the retry buffer has a slot. Low inside a TLP: every word of it is taken | 1 bit      |
| in        | `tl.credits`        | credits given to the host so far, P and NP (`fc_cred_t`: header, data) | 2 × 20 bits |
| in        | `tl.credits_new`    | a pulse as they grow: an UpdateFC is due     | 2 bits     |
| out       | `m_axis_tlp`        | TLP words to the TL as they come: tdata, tvalid, tlast, tkeep as above; tuser ok = the TLP is good, with tlast or a clock later. No back-pressure: tready is not read | 64 + 8 + 3 bits |
| out       | `tl.rx_dllp`        | flow-control DLLP received (`fc_dllp_t`)     | 25 bits    |
| out       | `tl.dl_state`       | DL state of VC0 (debug)                      | 3 bits     |

### Downstream — Physical Layer
| Direction | Signal          | Description                                             | Width        |
| --------- |:--------------- |:------------------------------------------------------ |:------------ |
| in        | `phy_clk`       | PHY-domain clock                                       | 1 bit        |
| in        | `phy_reset`     | async reset from the physical layer                    | 1 bit        |
| in        | `mac.rx.data`   | receive data from the physical layer                   | DATA_WIDTH   |
| in        | `mac.rx.kcode`  | K-character (control) flags for `mac.rx.data`          | DATA_WIDTH/8 |
| out       | `mac.tx.data`   | transmit data to the physical layer                    | DATA_WIDTH   |
| out       | `mac.tx.kcode`  | K-character (control) flags for `mac.tx.data`          | DATA_WIDTH/8 |

> `mac.tx` and `mac.rx` are each a `pipe_sym_t` (`data`, `kcode`). The DLL's own link-up, `linkup` in `dll_top`, is not the MAC's `mac.link_up`: it goes up in L0 and holds through Recovery.
>
> The DLL frames its own packets: STP ... END around a TLP, SDP ... END around a DLLP, and checks them on RX ([framing symbols](../3.mac/README.md#symbols-and-ordered-sets)).

## DLL Init FSM
This FSM tracks whether the link is usable. It leaves reset in `DL_Inactive` and reaches `DL_Active` only once flow control is initialized.

<div align="center"><img alt="DLL initialization state machine: DL_Inactive, then DL_Init with sub-states DL_INITFC1 and DL_INITFC2, then DL_Active; linkup = 0 or reset returns to DL_Inactive" src="./0.doc/DLL_Init_FSM.drawio.png" width="50%"></div>

| State         | Meaning / transition |
| ------------- |:-------------------- |
| `DL_Inactive` | reset state, the DLL is idle. To `DL_Init` on `linkup = 1` |
| `DL_Init`     | flow-control initialization, `DL_INITFC1 → DL_INITFC2` ([below](#flow-control-initialization)). To `DL_Active` when it succeeds |
| `DL_Active`   | normal operation: TLPs and DLLPs flow |

Any state returns to `DL_Inactive` on `linkup = 0` or reset.

## Flow-control initialization
No TLP passes while in `DL_Init`. Each sub-state sends its three DLLPs (`-P`, `-NP`, `-Cpl`) back to back, repeating them until the exit conditions are met ([#5](https://github.com/chili-chips/openCologne-PCIE/issues/5)):

- **`DL_INITFC1`** sends and receives `InitFC1-P`, `InitFC1-NP`, `InitFC1-Cpl`, and records the partner's FC values.
- **`DL_INITFC2`** sends and receives `InitFC2-P`, `InitFC2-NP`, `InitFC2-Cpl`, ignoring their FC values, then moves to `DL_Active`.

## Packet Structures

### TLP

<img alt="TLP packet structure" src="./0.doc/TLP_structure.png" width=632 height=300 />

- Framing tokens: `STP = 1111_1011`, `END = 1111_1101`, `EDB = 1111_1110`.
- **LCRC**: `G(x) = x³² + x²⁶ + x²³ + x²² + x¹⁶ + x¹² + x¹¹ + x¹⁰ + x⁸ + x⁷ + x⁵ + x⁴ + x² + x + 1`, initial value `FFFF_FFFFh`, bytes fed in LSb first, result inverted and bit-reversed.

### DLLP

<img alt="DLLP packet structure" src="./0.doc/DLLP_structure.png" width=700 height=300 />

`DLLP Type = {packet_type[1:0], update_type[1:0], 1'b0, VC[2:0]}`. `HdrFC` and `DataFC` go to the TL in `dll_if.rx_dllp` (`fc_dllp_t`: `hdr`, `data`); the reserved `R` bytes are ignored.

| Code (`byte 1`) | DLLP Type |
| --------------- |:--------- |
| `0000_0000`     | ACK |
| `0001_0000`     | NAK |
| `0010_0000`     | PM_Enter_L1 (not supported) |
| `0010_0001`     | PM_Enter_L23 (not supported) |
| `0010_0011`     | PM_Active_State_Request_L1 (not supported) |
| `0010_0100`     | PM_Request_Ack (not supported) |
| `0011_0000`     | Vendor specific (not supported) |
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
- The 32-bit and 64-bit datapaths need no padding.

### ACK/NAK
Field layout: `type | Reserved | AckNak_Seq_Num | 16-bit CRC`. The `type` is `0000_0000b` for ACK and `0001_0000b` for NAK.

<img alt="Ack/Nak DLLP structure" src="./0.doc/AckNak_structure.png" width=700 height=175 />

## TLP Handler

### TX
- The TL marks the last word of each TLP (tlast). The DLL stores the TLP in its retry buffer, gives it a **12-bit sequence number** and appends the **32-bit LCRC** ([above](#tlp)).
- **Error injection** (`PLUS_ERR_INJ`, a test of the host): `retry_buffer` corrupts the LCRC of one new TLP in N as it is read out, never the copy in the RAM, so the replay is good. Mode 1 flips bit 0 of its first byte. Mode 2 marks that byte, and `pipe_top` sends it as `INJ_CODE10`, a 10-bit code that is no 8b/10b symbol, through the SerDes' 8b/10b bypass. The next injection waits until the host has Acked the last one, so the host's Naks equal the count.
- **Transmission priority**: packet in progress → NAK → ACK → UpdateFC → other DLLPs → TLP (new or replayed). Packets start only in L0, InitFC1/InitFC2 aside. In Recovery the MAC sends ordered sets, so whatever is due waits for L0. A packet in progress when the LTSSM leaves L0 goes out whole: the MAC drains it first (4.2.6.5, [3.mac](../3.mac/README.md#scrambling)). Back in L0, an Ack and an UpdateFC of every class go out at once, in case one was lost ([#32](https://github.com/chili-chips/openCologne-PCIE/issues/32)). A link down clears the scheduled Acks, Naks and DLLPs.

### RX
A TLP is judged once, at its END, when its LCRC is known (3.5.3.1). By then the TL already has its words. Its queue keeps them if the verdict is good; if not, the next TLP overwrites them. So the DLL needs no receive buffer.

| The TLP | Answer |
| --- | --- |
| a Receiver Error, a bad LCRC, EDB with any but the inverted LCRC, or no END before the next packet | dropped, a NAK |
| nullified: EDB and the inverted LCRC | dropped, no answer ([#29](https://github.com/chili-chips/openCologne-PCIE/issues/29)) |
| the expected sequence number (`NEXT_RCV_SEQ`) | to the TL, an ACK |
| an old one: `(NEXT_RCV_SEQ − TLP_Seq_Num) mod 4096 ≤ 2048` | dropped, an ACK |
| any other | dropped, a NAK |

- Every ACK and NAK carries the sequence number of the last TLP accepted.
- One NAK until a good TLP (`NAK_SCHEDULED`, [#44](https://github.com/chili-chips/openCologne-PCIE/issues/44)). The TLPs behind a bad one are out of sequence and dropped without a NAK of their own. A corrupt TLP is reported every time; one out of sequence only with its NAK.
- An ACK goes out as soon as it is due; there is no `AckNak_LATENCY_TIMER` yet. ACKs waiting behind a TLP merge into one.
- TLPs may come back to back, with no gap ([#4](https://github.com/chili-chips/openCologne-PCIE/issues/4)). A TLP of any length with a good LCRC is Acked and handed on (3.5.3.1). If it is longer than its header says or than Max_Payload_Size, the TL drops it as Malformed (2.2.2). A TLP without END ends at the next STP or SDP, or when the MAC stops passing packets (Recovery.RcvrCfg): a Bad TLP, Nak. The EP never nullifies a TLP it sends.

## DLLP Handler

### RX
- `rx_framer` hands over a DLLP as one word, and `dll_rx` checks its CRC and its END. A bad one, or one with EDB or no END, is dropped; a good flow-control DLLP goes to the TL with `tl.rx_dllp.valid` set.
- **ACK** releases every TLP in the retry buffer up to its sequence number and sets `ACKD_SEQ` to `Ack_Seq_Num`.
- **NAK** releases the TLPs up to its sequence number, as an ACK does, then retransmits the rest. A NAK of `ACKD_SEQ` retransmits all.
- An ACK or NAK naming a TLP never sent (past `NEXT_TRANSMIT_SEQ` − 1) is a Data Link Protocol Error: reported and ignored (3.5.2.1). One older than `ACKD_SEQ` is ignored without an error (Figure 3-16).

### TX
- `tl.credits_new` asks for an UpdateFC. It carries `tl.credits` as they are when it goes out, so one UpdateFC can stand for several requests.
- ACKs and NAKs follow the [RX table](#rx) above.

## Retry Buffer
- **14 slots** in one block RAM, each for a largest TLP as it goes out, STP, sequence number, ECRC, LCRC and END included (36 words at MPS 256; with `PLUS_MPS512B`, `RETRY_ADDR_WIDTH` 10: 15 slots of 68 words, 8 KB in two blocks) ([#42](https://github.com/chili-chips/openCologne-PCIE/issues/42)). `RETRY_ADDR_WIDTH` in [`top_pkg`](../top_pkg.sv) sets the RAM's size.
- **Sent back to back.** The next TLP follows in the clock after END, unless a DLLP is waiting; an SKP ordered set (`mac.skp_due`) takes one word. The TL hands over the next TLP 2 PCLKs after the last word of one, so one PCLK goes free between them at the TL. It never reaches the line: STP, sequence number, LCRC and END turn a 256-byte MemWr's 34 beats into 35 words (18 into 19 at 128 bytes), so the DLL needs that clock anyway. So EP → host runs near the line rate ([measured](../8.dma/README.md#performance-the-numbers-behind-the-chart)).
- **Release** follows `ACKD_SEQ` alone: an Ack frees every slot up to the TLP it names.
- **Replay**, on a NAK or when `REPLAY_TIMER` expires (3.5.2.1), restarts from the first TLP not Acked, once the TLP in flight is out. If an Ack comes meanwhile, the replay skips what it covers (5.sim SVA `a_release`).
- **`REPLAY_TIMER`** runs while a sent TLP is not Acked, in L0 only, from the last Symbol of the first one. An Ack that releases a TLP restarts it, and so does a replay. It expires after 1400 Symbol Times at Max_Payload_Size 128, 2480 at 256 and 3340 at 512. That is just inside Table 3-4's 711, 1248 and 1677 +100% (x1), so a host with slow Acks, like a Raspberry Pi CM5 (about 1000), causes no replays.
- **`REPLAY_NUM`** counts replays and is cleared by an Ack or Nak that releases a TLP. When it rolls over from 3 to 0, the DLL asks the LTSSM for Recovery (`mac.retrain`, L0 to Recovery as 4.2.6.5 allows) and replays once the link is back in L0. A replay asked for while the partner retrains also waits for L0.
- **Link down:** the sequence numbers start over, and the TL empties its queues.

## Errors to the TL
`tl.dl_err` (`dl_err_t`) gives the TL a one-PCLK pulse per error. The TL logs and signals them (6.2.5, [5.tlp](../5.tlp/README.md#error-handling)):
- **Correctable**: Receiver Error (an 8b/10b error, or a word with RxValid low, in a TLP or DLLP); Bad TLP (any TLP Naked: bad LCRC, sequence number out of order, STP before END; not a nullified TLP); Bad DLLP (bad CRC, or no END); `REPLAY_NUM` Rollover; Replay Timer Timeout.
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
The DLL sources are in this folder. [`sim/tb_dll_wavecrux.sv`](sim/tb_dll_wavecrux.sv) loops the DLL's `phy_tx_data` back into `phy_rx_data`. It is built on the first block bench, `tb_dll_logic` (not kept), written by Hai Luong ([@HaiLuong01](https://github.com/HaiLuong01)) in this NLnet-funded project:

| Step | Exercises |
|---|---|
| 1 | DLL Init FSM `DL_Inactive → DL_Init → DL_Active`, flow-control initialization |
| 2 | three TLPs from the TL, every received word checked |
| 3 | one TLP with its LCRC corrupted on the loopback: NAK and replay |
| 4 | an UpdateFC-P DLLP, its received fields checked |

It injects no out-of-sequence or duplicate TLPs and checks no timers. Our own benches go much further: see [sim/README.md](sim/README.md).

## Viewing the DLL in WaveCrux

Ferrite's [PCIe PIPE and Data Link Layer decoders](https://github.com/Ferrite-Engineering/wavecrux-decoders) (`wcx-pcie` 0.1.0 or later) in [WaveCrux](https://wavecrux.app) decode the DLL's PHY-side stream. The source is `sim/tb_dll_wavecrux.sv` ([above](#sources-and-testbench)). Its TLPs carry real headers (MWr32, MWr64, CplD), so the decoders can name them.

To reproduce, from `2.rtl/4.dll`:

```
verilator --binary --timing --trace-fst --trace-structs -O0 -Wno-fatal --top-module tb_dll_wavecrux ../top_pkg.sv ../2.pipe/pipe_pkg.sv ../3.mac/mac_pkg.sv dll_pkg.sv ../3.mac/mac_if.sv ../6.trn_bridge/axis_if.sv $(ls *.sv | grep -v _pkg.sv) sim/rx_good.sv sim/tb_dll_wavecrux.sv sim/dll_wavecrux_view.sv
./obj_dir/Vtb_dll_wavecrux          # writes sim/dll_wavecrux.fst
```

Once per machine, add the unzipped `wcx-pcie` release under **Settings -> Extensions -> Decoder Plugins** in WaveCrux (1.0.1 or later). Then open [`sim/tb.DLL-PIPE.wavecrux`](sim/tb.DLL-PIPE.wavecrux): it loads `dll_wavecrux.fst` from the same directory with all four decoders bound.

- [`sim/dll_wavecrux_view.sv`](sim/dll_wavecrux_view.sv) is `bind`-attached to the testbench. It shows the stream under the names the decoders auto-bind to: **Tx** (orange) is DLL -> PHY, **Rx** (blue) is PHY -> DLL.
- The testbench loops Tx back into Rx through one register, so Rx runs one clock behind. `RxDataK` is `TxDataK` through the same register.
- `-O0` matters: without it Verilator traces these copies as aliases, and WaveCrux's signal pickers hide them.
- Decoder rows, top to bottom: Data Link Layer Tx, Data Link Layer Rx, PIPE Tx, PIPE Rx.

**The whole run.** Flow-control initialization, three TLPs each followed by an Ack, the TLP whose LCRC is corrupted on the way back (red), its Nak and replay, and a final UpdateFC:

<img alt="WaveCrux view of the whole DLL testbench run" src="./0.doc/wavecrux-dll-overview.png" width=900 />

**Flow-control initialization.** One DLLP per clock, SDP on lane 0 and END on lane 7 (`TxDataK` = `81`), advertising the receive credits. `dll_pkg`'s `INIT_*` give P `H=8 D=64`, NP `H=8 D=8`, Cpl infinite; the picture, from an earlier build, shows `InitFC1-P H=32 D=1008`, `InitFC1-NP H=32 D=1`, `InitFC1-Cpl H=0 D=0` (0 = infinite). The PIPE decoder counts 6 symbols between SDP and END:

<img alt="WaveCrux view: InitFC1 DLLPs" src="./0.doc/wavecrux-dll-fc-init.png" width=900 />

**A TLP.** `MWr32` with sequence number 0 and a 3-DW payload: STP on lane 0 (`TxDataK` = `01`), the sequence number, the 3-DW header, the payload, the LCRC and END on lane 7 (`80`). The 30 symbols are 2 sequence bytes, 24 TLP bytes and 4 LCRC bytes:

<img alt="WaveCrux view: an MWr32 TLP" src="./0.doc/wavecrux-dll-tlp.png" width=900 />

**A corrupted LCRC.** The testbench flips bit 40 of the last word on the way back (`fd2eb881...` sent, `fd2eb981...` received). The Rx decoder reports `LCRC mismatch`, and so does the DLL. It answers `Nak seq=2`, naming the last TLP it received intact (at 1.72 us in the overview):

<img alt="WaveCrux view: TLP with a corrupted LCRC" src="./0.doc/wavecrux-dll-lcrc-error.png" width=900 />

**The replay.** The retry buffer resends the TLP with the same sequence number, and the Tx decoder marks it `(replay)`. Rx receives it intact and answers `Ack seq=3` (at 2.0 us). The Rx row does not say `(replay)`, since the first copy never arrived intact:

<img alt="WaveCrux view: the replayed TLP" src="./0.doc/wavecrux-dll-replay.png" width=900 />

## Simulation with pcieVHost

> **pcieVHost is a Root Complex model written in C.** Its **PIPE interface** connects straight to our **MAC**, so the MAC and the DLL are **both** tested against an independent link partner.

These pictures come from Hai's first pcieVHost test (`pcievhost_test`), scrambling off, decoded as above. The current pcieVHost runs are in [`5.sim`](../../5.sim). Signals:
- `LinkDownData`/`LinkDownDataK`: pcieVHost (Root Complex) -> our MAC.
- `LinkUpData`/`LinkUpDataK`: our MAC -> pcieVHost.

**Link number detection.** In Configuration, pcieVHost, the downstream port, proposes a link number with TS1 `link=0 lane=PAD`. Our MAC first sends TS1 `link=PAD lane=PAD`, then echoes `link=0` back:

<img alt="pcieVHost simulation: link number detection" src="./0.doc/LinkNum_Detection.png" width=900 />

**Lane number detection.** pcieVHost then assigns the lane number with TS1 `link=0 lane=0`, while our MAC still sends `link=0 lane=PAD`. Once the lane number is accepted, both sides finish Configuration and the LTSSM enters L0:

<img alt="pcieVHost simulation: lane number detection" src="./0.doc/LaneNum_Detection.png" width=900 />

**InitFC1.** With the link up, the DLL sends its three InitFC1 DLLPs, one per clock (`LinkUpDataK` = `81`). pcieVHost answers with its own set, not lane-aligned: its first SDP is on lane 6 (`LinkDownDataK` = `40`), so each DLLP spans two words. The DLL finds DLLPs at any SDP position:

<img alt="pcieVHost simulation: InitFC1 sequence" src="./0.doc/INITFC1.png" width=900 />

**InitFC2.** Both sides exchange their InitFC2 DLLPs, and the DLL reaches `DL_Active`:

<img alt="pcieVHost simulation: InitFC2 sequence" src="./0.doc/INITFC2.png" width=900 />

**TLP received.** pcieVHost sends its first TLP, a `CfgWr0` with sequence number 0 and a 1-DW payload (22 symbols from STP to END). STP is on lane 6 (`LinkDownDataK` = `40`) and END on lane 5 of the last word (`20`):

<img alt="pcieVHost simulation: CfgWr0 TLP received by the DLL" src="./0.doc/TLP_received.png" width=900 />

**Returned ACK.** The DLL checks the LCRC and the sequence number, passes the TLP to the TL and returns `Ack seq=0`:

<img alt="pcieVHost simulation: Ack returned by the DLL" src="./0.doc/Returned_ACK.png" width=900 />

## Simulation over MAC, PIPE and SerDes

`sim/run-dll-phy.sh` runs this DLL over the MAC/LTSSM, the PIPE logic and the open-source SerDes BFM: two link partners on a bit-level serial link. It covers training to L0, InitFC, TLPs both ways, NAK and replay of TLPs corrupted on the wire, UpdateFC, and (with `PLUS_ERR_INJ = 1`) the EP's error injection. Steps and settings: [sim/README.md](sim/README.md).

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
