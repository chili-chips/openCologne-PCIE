# PCIe Transaction Layer (TL)

## Description
The **Transaction Layer (TL)** sits between the SOC above and the **Data Link Layer (DLL)** below. It knows what a TLP means:

- **RX:** checks every received TLP; keeps receive buffers within the advertised flow-control credits; answers configuration requests from its own configuration space; sends Unsupported Request completions; handles the messages an Endpoint must; forwards memory requests that hit its BAR to the SOC.
- **TX:** merges its own completions and messages with the SOC's TLPs; sends a TLP only when the link partner has the credits.

An Endpoint, function 0, single virtual channel (VC0), 32-bit memory BAR0, BAR1 (`PLUS_BAR1_PIO`) and BAR2 (`PLUS_BAR2_BURSTPIO`), one MSI vector, per PCI Express Base Specification 2.1.

- **User interface:** derived from that of the AMD `PCIE_2_1` hard block in EP mode ([UG477](../../0.doc/2.rtl/ug477_7Series_IntBlock_PCIe.pdf)): TLPs in 64-bit beats on `trn_tx_if` / `trn_rx_if`, the TRN bus cut to what this core uses, and the `cfg` sideband. [`trn_compat`](trn_compat.sv) maps them back to TRN for user logic written for the HM ([mapping](#trn-mapping)).
- **Above it:** [`trn_bridge`](../6.trn_bridge), the same as on [openPCIE](https://github.com/chili-chips/openPCIE), turns the TRN bus into the SOC's two 64-bit AXI-Stream streams, as the AXI wrapper of `PCIE_2_1` does.

<img alt="Position of the Transaction Layer in the PCIe stack" src="./0.doc/TL_Position.png" width=300 />

## Architecture

<img alt="Transaction Layer block diagram" src="./0.doc/TL_Block_Diagram.png" width=900 />

- **tl_top**: the top. It connects the blocks below to `dll_if`, `trn_tx_if`, `trn_rx_if` and `cfg_if`, swaps the byte order at the DLL boundary and the DW order at the TRN boundary, keeps the TLPs of the SOC in the TX buffer, and takes DL_Up from the DLL state.
- **tlp_rx**: takes the TLPs from the DLL as they come, word by word, with the DLL's verdict at the end. It decodes and checks the header, counts the credits, and finds what is to be done with the TLP. A TLP is committed to its queue only if the DLL and all checks say it is good; if not, the next one overwrites it. It also keeps the credits given to the link partner, which the DLL sends in InitFC and UpdateFC.
- **tlp_queue**: a queue for TLPs in block RAM; the reader sees the head straight at the RAM's output. There are three: the posted/completion queue, the non-posted queue, and the TX buffer for the TLPs of the SOC. The RAM's spare bits carry what `tlp_rx` found, so the reader need not decode again.
- **tlp_rx_dispatch**: takes TLPs out of the two queues in an order the ordering rules allow, and does with each what `tlp_rx` found: configuration access, forwarding to the SOC, Unsupported Request, message handling. Its user output (`trn_rx`) comes from flip-flops: a TLP to the user starts when the user is ready, and a request the TL answers itself waits until that register is empty, so no read passes a write still on its way to the user (2.4.1). When a TLP has been consumed, its credits are released.
- **config_space**: Type 0 configuration header, PCI Power Management, MSI and PCI Express capabilities, error status and error message requests.
- **cpl_gen**: builds Cpl and CplD for configuration requests and Unsupported Requests, the PME_TO_Ack, ERR_COR, ERR_NONFATAL and ERR_FATAL messages, and the MSI MWr.
- **tlp_tx**: keeps the credit limits of the link partner (from InitFC1, InitFC2 and UpdateFC) and the credits the TL has used of them, chooses between `cpl_gen` and the SOC, lets one TLP through the credit gate, and streams it to the DLL.
- **tl_pkg**: the types of the TL, the header decoder (`tlp_kind`, `tlp_class`, `tlp_words`, ...) and the configuration registers as structs. It also holds the TLP header and AXI-Stream sideband structs and the TRN widths, which openPCIE keeps in `pcie_pkg`.

Next to the TL:
- **hw_pio, msi_doorbell**: PIO in hardware, one `hw_pio` per BAR, and the firmware's MSI doorbell without a CPU ([below](#hw_pio-pio-in-hardware)).
- **trn_tx_if, trn_rx_if, trn_compat**: the TL's user side, in this folder. Split from openPCIE's TRN, where it sits on `PCIE_2_1`; `trn_compat` maps them back to TRN.
- **trn_bridge** (`trn_tx`, `trn_rx`, `trn_tx_throttle`): in [6.trn_bridge](../6.trn_bridge). `pcie_core` puts `trn_bridge` between the TL and the SOC, as in the [RTL block diagram](../../0.doc/2.rtl/block-diagram.drawio): AXI-Stream to and from TRN, and the TX throttle of the SOC.

## The Interface

| Port        | Type             | Description                                   |
|:----------- |:---------------- |:--------------------------------------------- |
| `clk`       | `input logic`    | PCLK                                          |
| `rst_n`     | `input logic`    | `mac_rst_n`, asynchronous, active low         |
| `dll`       | `dll_if.tl`      | the Data Link Layer                           |
| `trn_tx`    | `trn_tx_if.dst`  | TLPs from `trn_bridge`                        |
| `trn_rx`    | `trn_rx_if.src`  | TLPs to `trn_bridge`                          |
| `cfg`       | `cfg_if.core`    | status sideband to the SOC                    |

### Byte order
| Bus | Order |
|---|---|
| `dll_if` | byte 0 of a TLP in `[7:0]` of the first word, as the DLL sends it |
| AXI-Stream (UG477, `tl_pkg`) | header DW0 in `[31:0]`, DW1 in `[63:32]`; byte 0 of every DW, payload included, in `[31:24]` |
| TRN | DW0 in `[63:32]`: the two DWs swapped; `trn_bridge` swaps them back |

`tl_top` swaps the bytes of every DW at the DLL boundary (`wire_byte_swap`) and the two DWs at the TRN boundary (`trn_dw_swap`, in `trn_pkg`), so the whole TL works in AXI-Stream order and reads the header through the `tl_pkg` structs.

<div align="center">
  <img alt="3-DW request header, byte 0 of every DW in [31:24]: H0 Fmt, Type, TC, TD, EP, Attr, Length; H1 Requester ID, Tag, Last and 1st DW byte enables; H2 Address[31:2]" src="0.doc/tlp_header_request.drawio.png" width="48%">
  <img alt="3-DW completion header: H0 as for a request; H1 Completer ID, Status, BCM, Byte Count; H2 Requester ID, Tag, Lower Address" src="0.doc/tlp_header_completion.drawio.png" width="48%">
</div>

### Data Link Layer (dll_if)
- **DL_Up** is `dl_state` in DL_Init FC_INIT2 or DL_Active, registered. While DL_Up is low the TL is held in reset: DL_Down resets the TL, as required for an upstream port. The TX credit limits are the exception: `tlp_tx` takes them from InitFC1 and InitFC2 in DL_Init, and clears them in DL_Inactive. In FC_INIT2 the TL already takes TLPs (DL_Up, 3.2.1); a credit it releases there goes out as an UpdateFC at once, between the InitFC2s. A partner still in FC_INIT1 ignores it, and the next UpdateFC carries the cumulative count.
- **TLPs**: the TL starts a TLP only while `tx_tlp_ready` is high, and sends it in consecutive words. The DLL drops `tx_tlp_ready` from the clock after a TLP's first word to the clock after its last, and raises it again while its retry buffer has room for another. The last word of a TLP with an odd number of DWs is marked with `dll.tx_tlp.half`: the DLL then sends only its lower 4 bytes. On receive, `dll.rx_tlp.half` marks it the same way (END in byte 11 of the word), so the TL checks Length to the DW.
- **DLLPs**: the TL hands the DLL the credits given so far (`credits`, with `credits_new` when they move), which the DLL sends in UpdateFC DLLPs, and takes the credits of the InitFC1, InitFC2 and UpdateFC DLLPs the DLL receives.

InitFC credits: the DLL used to send InitFC1 and InitFC2 with fixed credits (P 32/1008, NP 32/1, Cpl infinite). It now builds them from the `INIT_*` localparams in `dll_pkg`, which the TL reads too: both layers advertise and count the same credits.

### SOC side (trn_tx_if, trn_rx_if and cfg_if)

<div align="center"><img alt="TLPs on TRN: MWr32, MRd32 and CplD in 64-bit beats, header DW0 in [63:32], eof on the last beat" src="0.doc/trn_format.drawio.png" width="70%"></div>

- **TRN RX** (`trn_rx_if`) carries memory reads and writes that hit a BAR (to the SOC or a `hw_pio`), and all completions. Flags on every beat say where a TLP goes: `bar_hit` (a bit per BAR, UG477 `trn_rbar_hit`), `cpl` (a Completion), and `dma_csr` (with `PLUS_DMA`: a 3-DW MemRd or MemWr to BAR0 `0x8000`-`0xFFFF`, LitePCIe's registers), decoded with the BARs in `tlp_rx`.
  - A beat moves when `vld` and `rdy` are both high; `eof` marks the last. There is no `sof`: the first beat after `eof`, or after reset, starts a TLP. The TL holds a TLP at its first beat until `rdy`, and DL_Down resets the TL's RX side, `trn_bridge` and the SOC on the same edge, so a TLP always arrives whole.
  - `trn_bridge` turns them into `m_axis_rx`: `tdata`, `tvalid`, `tlast`. The SOC reads no more, so `tkeep` is `8'hFF` and `tuser` 0.
- **TRN TX** (`trn_tx_if`) takes the SOC's TLPs, from `s_axis_tx` through `trn_bridge`, into the TX buffer; a TLP leaves whole, when the arbiter sends it.
  - The buffer is a FIFO of 2^`TRN_TX_ADDR_W` - 1 = 511 beats (`trn_pkg`): one 40K block RAM, 512 x 80 bit, which a 65-bit beat needs at any depth. `free_words` is its free space; a beat's place frees when the TL reads it out for the DLL.
  - As on `PCIE_2_1`, `trn_bridge` does not wait for `rdy` inside a TLP: it throttles `s_axis_tx` between TLPs while `free_words` is below a largest TLP plus 4 (34 beats: a 4-DW header and a payload of `PCIE_MPS_BYTES`, 256), so a TLP it lets in always fits, if the SOC keeps to Max_Payload_Size.
  - `rdy` is high in DL_Active, except between TLPs while a largest TLP would not fit. As on `PCIE_2_1` (UG477, Destination Throttling of the Transmit Datapath), a TLP the TL has begun to take is taken whole, so a source waiting for `rdy` instead of watching `free_words` cannot overfill the buffer either.
  - Credit type and length come from the header: no `rem`, and no TX qualifier.
  - SOC memory and I/O requests are not sent while Bus Master Enable is clear (7.5.1.1): a read waits in the buffer until it is set; a posted write at the head is dropped, so it cannot hold the Completions behind it (2.4.1).
- The SOC must answer every memory read with a completion, Completer ID `cfg.id` (`pcie_id_t`: bus, device, function 0). Completions are advertised with infinite credits, so always taken from the link; a SOC that issues requests must keep accepting their completions. The P queue holds them next to the posted credits we advertise and the DMA's reads (`tl_top`, RD_BUDGET_WORDS: 363 words without the DMA); a requester on TRN keeps its Completions outstanding within that, as a CplD of n DWs takes (4 + n) / 2 words. A Completion that does not fit is dropped whole, never cut or merged with the next (`tlp_queue`'s `drop`), and the read ends in the requester's Completion Timeout; a simulation warns (`a_q_drop`). A posted or non-posted TLP never fits short: `tl_top` checks the queue sizes against the credits at elaboration.
- **cfg**: `id` (`pcie_id_t`): bus and device are captured from Type 0 configuration writes, the function is 0.

#### TRN mapping

[`trn_compat`](trn_compat.sv) connects user logic written for the 64-bit TRN of `PCIE_2_1` to the TL. Our RTL does not use it; the TL test bench goes through it.

| UG477 TRN | Ours | In `trn_compat` |
|---|---|---|
| `trn_td`, `trn_tsof`, `trn_teof` | `trn_tx.dat`, `.sof`, `.eof` | as they are |
| `trn_tsrc_rdy`, `trn_tdst_rdy` | `trn_tx.vld`, `.rdy` | as they are |
| `trn_tbuf_av` | `trn_tx.free_words` | the largest TLPs that fit (`trn_tlps_fit`) |
| `trn_trem` | – | not read: the TL takes the length from the header |
| `trn_tsrc_dsc`, `trn_terrfwd`, `trn_tstr`, `trn_tecrc_gen` | – | not supported, not read |
| `trn_rd`, `trn_reof` | `trn_rx.dat`, `.eof` | as they are |
| `trn_rsrc_rdy`, `trn_rdst_rdy` | `trn_rx.vld`, `.rdy` | as they are |
| `trn_rsof` | – | rebuilt: an in-packet register (UG477 Appendix G) |
| `trn_rrem` | – | rebuilt from the header: the length |
| `trn_rbar_hit` | `trn_rx.bar_hit` | as it is (BAR0, BAR1, BAR2); 0 for a completion |
| `trn_rerrfwd`, `trn_recrc_err`, `trn_rsrc_dsc` | – | 0: a poisoned completion reaches the user unflagged, no ECRC, no TLP cut short |
| `trn_lnk_up` | – | `dll_up` of `pcie_core` |
| `cfg_bus_number`, `cfg_device_number`, `cfg_function_number` | `cfg.id` | as they are |
| `cfg_command`, `cfg_dcommand` | `cfg.command`, `.dcommand` | the Command and Device Control registers: Bus Master Enable, Max_Payload_Size, Max_Read_Request_Size, for a requester (LitePCIe's DMA) |
| `cfg_interrupt`, `cfg_interrupt_rdy`, `cfg_interrupt_msienable` | `cfg.int_req`, `.int_rdy`, `.msi_en` | MSI, one vector |
| `cfg_interrupt_assert`, `cfg_interrupt_di`, `cfg_interrupt_do`, `cfg_interrupt_mmenable`, other `cfg_*` | – | not supported (no INTx, one MSI vector), no port |
| `trn_terr_drop`, `trn_tcfg_*`, `trn_rnp_*`, `trn_rfcp_ret`, `trn_fc_*`, `trn_tdllp_*` | – | not supported, no port |

Requester and DMA features are not supported either: no tags, Completion Timeout or Unexpected Completion check. Our own DMA has them ([8.dma](../8.dma/README.md#when-a-read-fails)).

### Settings
Localparams, not module parameters: `tl_top` has none. Each row says where it lives.

| Setting            | Value          | Description                                          |
|:------------------ |:-------------- |:---------------------------------------------------- |
| `PCIE_VENDOR_ID`   | `16'h1397`     | Vendor ID: Cologne Chip Designs GmbH, approved by Cologne Chip (`top_pkg`) |
| `PCIE_DEVICE_ID`   | `16'hCC00`     | Device ID (`top_pkg`)                                |
| `PCIE_REVISION_ID` | `8'h00`        | Revision ID (`top_pkg`)                              |
| `PCIE_CLASS_CODE`  | `24'hFF0000`   | Class Code (`top_pkg`)                               |
| `PCIE_SUBSYS_VENDOR_ID` | `16'h0000` | Subsystem Vendor ID (`top_pkg`)                    |
| `PCIE_SUBSYS_ID`   | `16'hCABA`     | Subsystem ID (`top_pkg`)                             |
| `BAR0_SIZE_BITS`   | `16`           | BAR0 size is `2^BAR0_SIZE_BITS` bytes, 64 KB (`top_pkg`) |
| `PLUS_BAR2_BURSTPIO` | `1'b0`       | BAR2 Burst PIO in hardware, a `hw_pio`; 0: no BAR2 (`top_pkg`) |
| `BAR2_SIZE_BITS`   | `16`           | BAR2 size, `2^BAR2_SIZE_BITS` bytes, 64 KB (`top_pkg`) |
| `PLUS_BAR1_PIO`    | `1'b0`         | BAR1, a `hw_pio`; 0: no BAR1 (`top_pkg`) |
| `BAR1_SIZE_BITS`   | `12`           | BAR1 size, 4 KB (`top_pkg`) |
| `BARn_RAM_KB`, `BARn_SOC_IF` | 4, 4, 64; 0 | each `hw_pio`'s RAM and its soc_if ([below](#hw_pio-pio-in-hardware), `top_pkg`) |
| `PLUS_DMA`         | `1'b0`         | LitePCIe's DMA in hardware ([8.dma](../8.dma/README.md), `top_pkg`) |
| `PLUS_EDUBOS5`     | `1'b0`         | 0: no CPU; a `hw_pio` and `msi_doorbell` serve BAR0 in hardware ([2.rtl](../README.md#without-the-cpu-plus_edubos5--0), `top_pkg`) |
| `PLUS_CC_FIFO_HM`  | `1'b1`         | the DMA's FIFOs on GateMate's `CC_FIFO_40K` ([8.dma](../8.dma/README.md), `top_pkg`) |
| `INIT_PH`          | `8'd8`         | Posted header credits advertised (`dll_pkg`)         |
| `INIT_PD`          | `12'd64`       | Posted data credits advertised (`dll_pkg`): 4 MemWr of 256 bytes |
| `INIT_NPH`         | `8'd8`         | Non-posted header credits advertised (`dll_pkg`)     |
| `INIT_NPD`         | `12'd8`        | Non-posted data credits advertised (`dll_pkg`)       |
| `TL_P_ADDR_W`      | `9`            | Posted/completion queue depth, `2^n` words (`top_pkg`): the posted credits and all of the DMA's Completions fit |
| `TL_NP_ADDR_W`     | `6`            | Non-posted queue depth, `2^n` words (`top_pkg`)      |
| `ASPM_SUPPORT`     | `ASPM_NONE`    | Link Capabilities ASPM Support: none, as the MAC has no L0s or L1 (`config_space`, as are the rows below) |
| `L0S_EXIT_LATENCY` | `3'b111`       | Link Capabilities L0s Exit Latency                   |
| `L1_EXIT_LATENCY`  | `3'b111`       | Link Capabilities L1 Exit Latency                    |
| `L0S_ACCEPT_LAT`   | `3'b000`       | Device Capabilities Endpoint L0s Acceptable Latency: 64 ns, so a host keeps L0s off on its side too |
| `L1_ACCEPT_LAT`    | `3'b111`       | Device Capabilities Endpoint L1 Acceptable Latency   |
| `SLOT_CLOCK`       | `1'b1`         | Link Status Slot Clock Configuration                 |


## Receive path

<img alt="Transaction Layer receive flow" src="./0.doc/RX_flow.png" width=900 />

### Checks
Every received TLP is checked before it is committed to a queue; a failed check discards it.

| Check                                                                  | Result                     |
|:---------------------------------------------------------------------- |:-------------------------- |
| Fmt/Type is not a defined TLP type                                     | Malformed TLP              |
| Number of DWs does not match the header (Length, TD; 2.2.2, 2.2.3): words, and the DLL's `rx_tlp.half` for the last one | Malformed TLP |
| Payload larger than Max_Payload_Size                                   | Malformed TLP              |
| Configuration or I/O request with TC, Attr, Length or Last BE not as required | Malformed TLP       |
| A Message that must use TC0 on another TC: Unlock, PM, INTx, Error, Set_Slot_Power_Limit (2.2.8.1-5) | Malformed TLP |
| TLP exceeds the credits allocated to the link partner                  | Receiver Overflow          |

The digest of a TLP with TD set is not checked (no ECRC support); it is accounted for in the length.

### Queues and ordering
Posted requests and completions go to one queue, non-posted requests to the other. A non-posted TLP has the number of posted ones received before it with it in its queue, and waits until so many are gone: it never passes a posted one. A waiting non-posted request never holds back posted requests and completions: if the non-posted head cannot be served (e.g. the SOC is not ready), the posted queue keeps going.

### What happens to a TLP
| TLP                                         | Action                                                      |
|:------------------------------------------- |:----------------------------------------------------------- |
| CfgRd0 / CfgWr0 to function 0               | Configuration access, CplD / Cpl with Successful Completion |
| CfgRd0 / CfgWr0 to another function         | Cpl with Unsupported Request                                |
| CfgWr0 with poisoned data                   | Not written, Cpl with Unsupported Request                   |
| CfgRd1 / CfgWr1, IORd / IOWr, AtomicOp      | Cpl with Unsupported Request                                |
| MRdLk                                       | CplLk with Unsupported Request                              |
| MRd that hits BAR0                          | To the SOC, or its `hw_pio` without the CPU                 |
| MRd that hits BAR1 or BAR2 (`PLUS_BAR1_PIO`, `PLUS_BAR2_BURSTPIO`) | To its `hw_pio`, which answers in hardware |
| MRd that misses every BAR                   | Cpl with Unsupported Request                                |
| MWr that hits BAR0                          | To the SOC, or its `hw_pio` without the CPU                 |
| MWr that hits BAR1 or BAR2                  | To its `hw_pio`                                             |
| MWr that hits a BAR, poisoned               | Discarded, Poisoned TLP Received (Non-Fatal)                |
| MWr that misses every BAR                   | Discarded, Unsupported Request                              |
| PME_Turn_Off                                | PME_TO_Ack sent                                             |
| Set_Slot_Power_Limit                        | Value and scale copied to Device Capabilities               |
| Unlock, PM_Active_State_Nak, Vendor_Defined Type 1, Ignored Messages | Discarded                          |
| Any other message                           | Discarded, Unsupported Request                              |
| Cpl / CplD                                  | To the SOC; a poisoned one unflagged                        |

BAR hits require Memory Space Enable and the function in D0. For an Unsupported Request completion to a memory read, Byte Count and Lower Address are calculated from Length, the byte enables and the address, as for a successful completion (Tables 2-31 and 2-32 of the specification). For an Unsupported Request completion to an AtomicOp, Byte Count is the operand size. For all other completions Byte Count is 4 and Lower Address is 0.

## Transmit path

<img alt="Transaction Layer transmit flow" src="./0.doc/TX_flow.png" width=900 />

`tlp_tx` alternates between `cpl_gen` and the SOC, whose TLPs come from the TX buffer. It checks one candidate at a time, the TLP at the head of one source, and moves to the other source when that one has a TLP and the candidate cannot go. A TLP is sent only if every credit type it needs passes the gating test of section 2.6.1.1:

`(CREDIT_LIMIT - (CREDITS_CONSUMED + needed)) mod 2^[Field Size] <= 2^[Field Size] / 2`

Credit types that were advertised as 0 in InitFC are infinite and always pass. An internal completion is not sent ahead of a posted TLP of the SOC at the head of the TX buffer (2.4.1, D2a), and a request of the SOC needs Bus Master Enable: a Non-Posted one waits for it, a Posted one at the head is dropped while it is clear (our choice: held, it would hold every Completion behind it, and BAR0 reads with them).

## Flow control
- **Transmit**: the credit limits are taken from the first InitFC1 or InitFC2 of each credit type, then from UpdateFC. They are kept during DL_Init and cleared while the DLL is in DL_Inactive.
- **Receive**: `CREDITS_ALLOCATED` starts at `INIT_*` and grows when a TLP leaves the queue, either consumed by the TL or taken by `trn_bridge` on TRN RX. Every release of posted or non-posted credits sends an UpdateFC with the new value. The periodic UpdateFC every 30 µs is sent by the DLL with the last value it received.

## hw_pio: PIO in hardware

[`hw_pio`](hw_pio.sv) serves the MemWr and MemRd of one BAR itself, Singular and Burst, with no CPU. `pcie_core` has one per BAR: BAR2 (`PLUS_BAR2_BURSTPIO`), BAR1 (`PLUS_BAR1_PIO`), BAR0 (`PLUS_EDUBOS5` 0). Each sits on TRN between the TL and `trn_bridge`: it takes the TLPs whose `bar_hit` bit is its BAR, passes the rest on in the same clock (no register on the way), and sends its CplDs between the TLPs from below. A MemRd gets one CplD per Max_Payload_Size block (2.3.1.1).

Behind it, per BAR, two sub-options (`top_pkg` `BARn_SOC_IF` 1), as the user put them:

1. **Internal RAM** of a given size (`BARn_RAM_KB`) **from the start of the BAR address window, with external soc_if mapped to the remainder of the BAR window.** An internal address decoder and read mux pick the RAM or soc_if.
2. **Nothing internally** (`BARn_RAM_KB` 0): **the full BAR address range is exposed to the user on soc_if.** The user attaches registers, RAM or anything else to it.

`BARn_SOC_IF` 0, the default: the RAM is aliased over the whole window, as before; soc_if is tied off, and synthesis removes it.

| `top_pkg`        | BAR0             | BAR1            | BAR2                 |
|:---------------- |:---------------- |:--------------- |:-------------------- |
| on               | `PLUS_EDUBOS5` 0 | `PLUS_BAR1_PIO` | `PLUS_BAR2_BURSTPIO` |
| window, `BARn_SIZE_BITS` | 16: 64 KB | 12: 4 KB   | 16: 64 KB            |
| `BARn_RAM_KB`    | 4                | 4               | 64                   |
| `BARn_SOC_IF`    | 0                | 0               | 0                    |
| prefetchable, 64-bit | never        | never           | `BAR2_PREFETCH` 1 and `BAR2_SOC_IF` 0 |

A TLP may not cross a 4 KB boundary (2.2.7). So with a RAM of 0 or a multiple of 4 KB, every TLP goes all to the RAM or all to soc_if, by its address: none is split.

**Prefetchable BAR2.** A BAR that is only RAM is declared prefetchable (`BAR2_PF` in `top_pkg`): reads have no side effects, and merged writes do no harm. Linux then gives user space a write-combined mapping, `resource2_wc` in sysfs: the CPU gathers its stores into 64-byte writes, with no kernel driver. On by default with BAR2 (`BAR2_PREFETCH` 1); 0 turns it off.

- **A prefetchable BAR is 64-bit** (7.5.2.1). BAR2 takes BAR3 for its upper half: the type bits read `1100b`, BAR3 is writable, and the TL compares `Address[63:32]` of a 4-DW request with it. The host may place BAR2 above 4 GB; its requests then come in 4-DW headers (2.2.4.1).
- **Never with soc_if** (`BAR2_SOC_IF` 1): the user's registers may have read side effects, or may not take merged writes.
- **BAR0 stays non-prefetchable**: it holds `msi_doorbell` (a write there sends an MSI; merged writes would break that), the DMA registers, or the firmware.
- **BAR1 stays non-prefetchable**: a 64-bit BAR1 would take BAR2's slot.

**The soc_if contract.** soc_if is eduBOS5's SOC bus ([`7.soc/soc_if.sv`](../7.soc/soc_if.sv)); `hw_pio` is the master, the user's logic the slave.

- One DW a transfer: `vld` with `addr`, `we` and `wdat`, held until `rdy`; the transfer is the clock with both high. `we` are the byte enables; none is a read, and `rdat` is taken with `rdy`.
- `addr` is the word address of the DW in the BAR window (byte offset / 4). Offsets in the RAM never appear.
- The host's byte order: byte 0 of the DW, the lowest address, is `[7:0]` and `we[0]`. A 32-bit value an x86 host writes reads as the same value.
- A MemWr's DWs come in address order; a DW with no byte enabled is not sent. A MemRd's DWs are read in order, one at a time, while its CplDs go out (the TL takes a CplD with gaps).
- `rdy` may come a clock after `vld`, or later. Every request must be answered: a missing `rdy` stalls the BAR. The bus runs on PCLK and `core_rst_n` (the interface's `clk`, `arst_n`).

**How to attach your logic.** [`pcie_top`](../pcie_top.sv) holds the three buses, `bar0_soc` to `bar2_soc`, each with a tie-off (every request answered at once, reads 0). Replace the tie-off of your BAR with your slave, e.g. `my_regs u_regs (.bus (bar1_soc));`, and set `BARn_SOC_IF` 1. The 3-BAR test does that with a memory model (`5.sim/models/soc_user_model.sv`, `SOC_USER_MODEL`).

[`msi_doorbell`](msi_doorbell.sv) (`PLUS_EDUBOS5` 0) does the rest of what the firmware does for the host: a 1-DW MemWr to BAR0 `0xF80`-`0xFFF`, with MSI Enable and Bus Master Enable, writes that DW to the host at `BAR0_MSI_MARKER` and raises one MSI; the first MemRd to BAR0 sets `fw_pass`. It sits just above the BAR0 `hw_pio` and sends its MWr into that `hw_pio`'s TX, in `trn_bridge`'s place.

### Where each transaction ends

One picture per build ({`PLUS_EDUBOS5`, `PLUS_BAR2_BURSTPIO`, `PLUS_DMA`}), and the 3-BAR configuration. Masters: [`0.doc/2.rtl`](../../0.doc/2.rtl) `transactions-*.drawio`.

<div align="center">
  <img alt="Build 000, the default: configuration requests end at config_space; BAR0 MemWr and MemRd at the BAR0 hw_pio, 4 KB RAM aliased over the 64 KB window; a 1-DW MemWr to BAR0 0xF80-0xFFF also at msi_doorbell, which writes the marker to the host and raises the MSI through the TL; Completions dropped; BAR1 and BAR2 not implemented: Unsupported Request at the TL" src="../../0.doc/2.rtl/transactions-000.drawio.png" width="49%">
  <img alt="Build 100: eduBOS5 and its firmware answer BAR0 through trn_bridge and the SOC's CSR window, and raise the MSI; BAR2 not implemented: Unsupported Request at the TL" src="../../0.doc/2.rtl/transactions-100.drawio.png" width="49%">
  <img alt="Build 110: BAR0 at eduBOS5 as in 100, BAR2 at its hw_pio with 64 KB of RAM" src="../../0.doc/2.rtl/transactions-110.drawio.png" width="49%">
  <img alt="Build 111, the full build: as 110, and the DMA takes 3-DW requests to BAR0 0x8000-0xFFFF (its registers) and the Completions to its own reads, and adds its MSI" src="../../0.doc/2.rtl/transactions-111.drawio.png" width="49%">
  <img alt="The 3-BAR configuration: BAR0 hw_pio with 4 KB RAM and soc_if for the rest of 64 KB, BAR1 hw_pio all soc_if (4 KB), BAR2 hw_pio with 64 KB RAM; msi_doorbell on BAR0; the user's logic on the soc_if buses" src="../../0.doc/2.rtl/transactions-3bar.drawio.png" width="49%">
</div>

## Configuration space

<div align="center"><img alt="Type 0 configuration space, 00h to FFFh: implemented registers in green (IDs, Command, Status, Class Code, Header Type, Cache Line Size, BAR0, Subsystem IDs, Capabilities Pointer, Interrupt Line, PM capability with PMCSR D0/D3hot, PCI Express capability, MSI capability at 90h, Vendor-Specific capability at A0h with twelve 32-bit link counters at A4h to D0h; drawn before BAR2 and, for the DMA, Device Capabilities 2 and Device Control 2, which are implemented now); not implemented, reading 0, in grey (BIST, Latency Timer, BAR1 and BAR3-5, CardBus CIS, Expansion ROM, Max_Lat, Min_Gnt, Interrupt Pin, PM Data, Slot and Root registers, Device Capabilities/Control/Status 2, Link Capabilities 2 and Link Status 2, 84h-8Ch, D4h-FFh, extended space)" src="./0.doc/Config_Space.drawio.png" width="75%"></div>

| Register                 | Notes                                                                                   |
|:------------------------ |:--------------------------------------------------------------------------------------- |
| Command                  | Memory Space, Bus Master, Parity Error Response, SERR# Enable are writable; I/O Space is 0 (no I/O BAR) |
| Status                   | Capabilities List set; Signaled System Error, Detected Parity Error and, for the DMA's reads, Received Master Abort, Received Target Abort and Master Data Parity Error are RW1C |
| BAR0                     | 32-bit, non-prefetchable memory, `2^BAR0_SIZE_BITS` bytes                               |
| BAR1                     | with `PLUS_BAR1_PIO`: 32-bit, non-prefetchable memory, `2^BAR1_SIZE_BITS` bytes; else reads 0 |
| BAR2                     | with `PLUS_BAR2_BURSTPIO`: memory, `2^BAR2_SIZE_BITS` bytes; 64-bit and prefetchable with `BAR2_PF`, else 32-bit and non-prefetchable; without it reads 0 |
| BAR3                     | with `BAR2_PF`: BAR2's upper 32 address bits, all writable; else reads 0       |
| PMCSR                    | D0 and D3hot; writes of D1/D2 are ignored; No_Soft_Reset set                            |
| PCI Express Capabilities | Version 2, PCI Express Endpoint                                                         |
| Device Capabilities      | Max_Payload_Size 256 bytes, Role-Based Error Reporting, Captured Slot Power Limit       |
| Device Control           | Error reporting enables, Relaxed Ordering, Max_Payload_Size, No Snoop, Max_Read_Request_Size |
| Device Status            | Correctable, Non-Fatal, Fatal and Unsupported Request Detected are RW1C; Transactions Pending while the DMA has reads outstanding |
| Device Capabilities 2, Device Control 2 | with `PLUS_DMA`: Completion Timeout Disable; else read 0 |
| Link Capabilities        | 2.5 GT/s, x1, ASPM support and exit latencies are parameters                            |
| Link Control / Link Control 2 | ASPM Control, RCB, Common Clock, Extended Synch / Target Link Speed and the test fields |
| MSI (90h)                | One vector, 64-bit Message Address, no per-vector masking: MSI Enable and Multiple Message Enable, Message Address, Upper Address and Data are writable. The TL sends the MWr itself on `cfg_if.int_req` (`trn_compat`: `cfg_interrupt`), with Bus Master Enable, after the SOC's TLPs before it. A request while MSI Enable or Bus Master Enable is clear is dropped: `int_rdy`, no MSI (a request held would stall its user: msi_doorbell takes no RX meanwhile) |
| Vendor-Specific (A0h) | 52 bytes (A0h to D3h), revision 2: twelve 32-bit [link counters](../../6.test/README.md#link-counters) ([`link_counters`](../link_counters.sv)), a DW each from A4h, that wrap; a write to a counter's DW clears it. The last capability: Next 00h. Revision 1 (an older bitstream): 16 bytes, twelve 8-bit counters that stop at 255 |

Each register is one 32-bit word with a write mask (and an RW1C mask where needed), merged with the byte enables of the configuration write (`cfg_write_merge`, `cfg_w1c` in `tl_pkg`). The Bus and Device Number are captured from every Type 0 configuration write to function 0, before its completion is built, and are used as Completer ID and Requester ID.

## Error handling
The function has no Advanced Error Reporting, so errors are handled as in Figure 6-2 of the specification for a function without AER. One choice where the specification disagrees with itself: Figure 6-2 ends an Advisory Non-Fatal error without AER before any Device Status bit, while 7.8.5 (bit 3, "the Function received an Unsupported Request ... regardless of whether error reporting is enabled") and 6.2.6 ("the appropriate status bit(s) must be set upon detection of the error") ask for UR Detected. We set UR Detected for a non-posted UR too, and nothing else: no Correctable or Non-Fatal Error Detected, no Message (6.2.3.2.4: an agent without AER sends none).

| Error                                    | Severity            | Device Status            | Message, if enabled |
|:---------------------------------------- |:------------------- |:------------------------ |:------------------- |
| Malformed TLP                            | Fatal               | Fatal Error Detected     | ERR_FATAL           |
| Receiver Overflow                        | Fatal               | Fatal Error Detected     | ERR_FATAL           |
| Data Link Protocol Error (the DLL)       | Fatal               | Fatal Error Detected     | ERR_FATAL           |
| Unsupported Request, posted              | Non-Fatal           | Non-Fatal, UR Detected   | ERR_NONFATAL        |
| Unsupported Request, completion sent     | Advisory Non-Fatal  | UR Detected (7.8.5, 6.2.6) | none              |
| Poisoned MWr to BAR0, discarded          | Non-Fatal           | Non-Fatal; Status: Detected Parity Error | ERR_NONFATAL |
| Other poisoned TLP (CfgWr: UR completion; CplD: to the SOC) | Advisory Non-Fatal | Status: Detected Parity Error | none |
| Completion Timeout (the DMA)             | Non-Fatal           | Non-Fatal                | ERR_NONFATAL        |
| The DMA's read answered with Unsupported Request, Completer Abort or poisoned data | the driver's to handle | Status: Received Master Abort, Received Target Abort, or Master Data Parity Error (with Parity Error Response) | none |
| Unexpected Completion (the DMA)          | Advisory Non-Fatal  | not logged               | none                |
| Receiver Error, Bad TLP, Bad DLLP, REPLAY_NUM Rollover, Replay Timer Timeout (the DLL) | Correctable | Correctable Error Detected | ERR_COR |

ERR_FATAL is sent when Fatal Error Reporting Enable or SERR# Enable is set. ERR_NONFATAL for an Unsupported Request is sent when (Unsupported Request Reporting Enable or SERR# Enable) and (Non-Fatal Error Reporting Enable or SERR# Enable) are set; for a poisoned MWr or a Completion Timeout when Non-Fatal Error Reporting Enable or SERR# Enable is set. Sending either message with SERR# Enable set sets Signaled System Error. ERR_COR is sent when Correctable Error Reporting Enable is set; SERR# Enable does not apply. With several pending, one of each kind goes, the most severe first. The DLL reports its errors on `dll_if.dl_err` ([4.dll](../4.dll/README.md)).

## Where it departs from PCIe 2.1

| What | Base 2.1 | Issue |
|---|---|---|
| Error Messages coalesce: while one of a kind waits to be sent, more errors of that kind send no more (Figure 6-2: one per error) | 6.2.5 | |
| No ASPM: Link Capabilities ASPM Support 00b, Reserved in Base 2.1 (L0s support required), No ASPM Support from Base 3.0 | 5.4.1, 7.8.6 | [#11](https://github.com/chili-chips/openCologne-PCIE/issues/11) |
| PM_Enter_L1 is never sent: D3hot does not take the link to L1 | 5.3.2.1 | |
| BAR1 is non-prefetchable even when it is only RAM, by choice: a prefetchable BAR is 64-bit, and BAR1's upper half would take BAR2's slot. BAR2 that is only RAM is prefetchable ([prefetchable BAR2](#hw_pio-pio-in-hardware)) | 7.5.2.1 | |

## Simulation
[`sim/tb_tl_top.sv`](sim/tb_tl_top.sv) tests `tl_top` with `trn_bridge` above it, as in `pcie_core`, through their interfaces. The test bench plays:

- **the DLL** on `dll_if`: injects TLPs and DLLPs in DLL byte order, steps `dl_state` through DL_Init, takes the TL's TLPs with the `tx_tlp_ready` behaviour of the DLL retry buffer;
- **the Root Complex** that issues the requests;
- **a PIO application** with a memory behind BAR0, on the AXI-Stream side of `trn_bridge`.

Runs on Verilator; Icarus Verilog does not take interfaces as module ports.

When the SOC drops `m_axis_rx.tready`, `trn_bridge` still takes two words from the TL (its output register and one more), so a two-word TLP leaves the TL and frees its credits. Steps 12 and 14 hold the SOC back on three-word TLPs, which stay in the TL.

```sh
cd 2.rtl/5.tlp/sim
bash run-tl.sh              # whole test, about 30 s with the Verilator build
bash run-tl.sh --seed 7     # other random sequence in step 19
bash run-tl.sh --dump       # with a waveform
```

Build products and the waveform go to `$SERDES_BUILD_DIR/tl` (default `~/.cache/opencologne-pcie`).

[`sim/tb_tlp_rx.sv`](sim/tb_tlp_rx.sv) tests the receive side alone: `tlp_rx`, its two queues and `tlp_rx_dispatch`. It sends random TLPs of every kind, good, malformed, past the credits or not good for the DLL, to a user that is ready or not. A model of the spec says what must come of each: words to the SOC, a Configuration access, the fields of a Completion, an error, nothing; in which order; and that every credit comes back.

```sh
bash run-tlp-rx.sh [+seed=N] [+tlps=N]   # 20,000 TLPs, about 1 s after the build
```

[`sim/tb_tlp_tx.sv`](sim/tb_tlp_tx.sv) tests the transmit side alone: `tlp_tx`. Both sources send random TLPs, a host gives credits back late in UpdateFC and sends DLLPs to be ignored, the DLL is ready or not, Bus Master Enable comes and goes, and the link goes down between runs. A model of the spec checks that every TLP goes out whole and in order, never past the host's credits, with an exact count of the credits used; that a completion of ours does not pass the SOC's posted TLP; that a posted request at the head without Bus Master Enable is dropped whole, and nothing else; and that neither source waits for ever.

```sh
bash run-tlp-tx.sh [+seed=N] [+tlps=N]   # 20,000 TLPs, about 1 s after the build
```

[`sim/tb_hw_pio.sv`](sim/tb_hw_pio.sv) tests `hw_pio` between a model of the TL and the real `trn_bridge`, with a memory model on its soc_if (0 to 3 clocks to answer). It fills the window, then sends random MemWr and MemRd (3DW and 4DW headers, Byte Enables, up to 128 DWs) and checks every CplD's header and data against a reference memory. With soc_if: requests right up to the RAM's end and from it, no soc_if request below it, and the host's byte order there. TLPs for the SOC pass both ways unchanged, under random back-pressure. `run-pio.sh` runs it three times: `ram` (64 KB RAM, BAR2 today), `mix` (64 KB window, 4 KB RAM, soc_if for the rest) and `soc` (4 KB window, all soc_if).

```sh
bash run-pio.sh             # 3000 requests each, a few seconds
bash run-pio.sh --seed 7 --ops 10000 mix
```

| Step | What is checked                                                                          |
|:---- |:---------------------------------------------------------------------------------------- |
| 1    | Flow control initialization, first configuration read with Completer ID 0                |
| 2    | Bus number capture, BAR0 sizing and assignment                                            |
| 3    | Capability list: PM, PCI Express, Device and Link registers, extended space             |
| 4    | Memory read with Memory Space disabled, Unsupported Request completion                    |
| 5    | Memory writes and reads through the SOC, 1 and 4 DWs, 64-bit address                    |
| 6    | Unsupported requests with completion: BAR miss, other function, Type 1, I/O, MRdLk (CplLk), AtomicOp, Byte Count and Lower Address |
| 7    | Posted Unsupported Request, Device Status, ERR_NONFATAL                                 |
| 8    | Malformed TLPs, ERR_FATAL; a MWr of Length 2 with 600 bytes on the wire, and one of 4 KB: Fatal, dropped, the next delivered |
| 9    | PME_Turn_Off and PME_TO_Ack, Set_Slot_Power_Limit, discarded and unsupported messages   |
| 10   | Poisoned configuration write                                                             |
| 11   | UpdateFC values for all credits released so far                                          |
| 12   | A non-posted request waits for an earlier posted request                                 |
| 13   | A posted request passes a non-posted request that is waiting for the SOC                |
| 14   | Receiver Overflow                                                                        |
| 15   | TLP with digest                                                                           |
| 16   | Completions forwarded to the SOC, a poisoned CplD too (`trn_rerrfwd` 0, not supported)    |
| 17   | D3hot disables Memory Space                                                                |
| 18   | SOC MWrs without Bus Master Enable: 30 of 128 bytes (18 beats), none sent, all dropped, the TX buffer empty again; none sent once Bus Master Enable is set |
| 19   | 80 random memory writes and reads with random back-pressure from the SOC, credits respected as the DLL would |
| 20   | DL_Down resets the TL, transmit stops at the completion credit limit and resumes after UpdateFC |
| 21   | DL_Down in the middle of a TLP on TRN RX: `trn_bridge` is reset with the link, as in `pcie_core`; the cut TLP is gone, and the next TLP reaches the SOC whole |
| 22   | A poisoned MWr dropped (Non-Fatal), the DLL's errors: ERR_COR and ERR_FATAL by their enables and SERR#; the DMA's failed reads in Status, Device Status and ERR_NONFATAL, Transactions Pending, Completion Timeout Disable |
| 23   | MSI through `trn_compat` (`cfg_interrupt`): none while MSI Enable or Bus Master Enable is clear, the request dropped (`cfg_interrupt_rdy`) and none after they are set again; a 3DW MWr, and a 4DW one with an Upper Address, of the Message Data; never ahead of a SOC MWr handed over before it, also when the request comes 0 to 9 clocks behind the MWr's last beat |
| 24   | The SOC takes nothing while 48 CplDs of 32 DWs arrive: the P queue fills, the CplDs that do not fit are dropped whole, and each one let through is whole and its own (`tlp_queue` GUARD_FULL) |
| 25   | 30 SOC MWrs wait for credits: 27 enter, `free_words` drops to 25 and `trn_bridge` holds the SOC back; Bus Master Enable cleared: all 30 dropped, a BAR0 read behind them answered, none sent once it is set again (S5) |

`trn_bridge` reaches the TL through `trn_compat`. Also checked, on TRN RX: `trn_rsof` on every first beat, and on every last beat `trn_rrem` against the header length and `trn_recrc_err` 0. On every clock: no TRN TX beat from `trn_bridge` finds `rdy` low or the TX buffer full, `trn_tbuf_av` matches `free_words`, `rdy` never drops inside a TLP.

[`sim/tb_link_counters.sv`](sim/tb_link_counters.sv) (`bash run-cnt.sh`) checks `link_counters` against a model, every clock: the counters started near the top, each must wrap from FFFF_FFFFh to 0; random events and clears, also in the clock of an event (not lost), 8b/10b errors counted only in L0.

[`sim/tb_msi_doorbell.sv`](sim/tb_msi_doorbell.sv) (`bash run-db.sh`) checks which 1-DW MemWrs ring `msi_doorbell`: only one to BAR0 0xF80-0xFFF with First DW BE 1111, MSI Enable and Bus Master Enable on (3-DW and 4-DW headers); each rings once, its DW goes to BAR0_MSI_MARKER, one MSI follows, and every write goes on to the hw_pio below.

## Viewing the TL in WaveCrux

The top-level run, `make EP=rtl DUMP=1 run` in [5.sim](../../5.sim/README.md#viewing-the-ep-in-wavecrux), puts the WaveCrux Pro PCIe TLP decoder on both sides of the TL, each instance taking both directions and pairing every completion with its request:

| Where | Signals | Decoder |
|---|---|---|
| `dll_if` | `tb.g_ep_rtl.dut.u_core.wavecrux.dll_*`, each DW in the byte order the TL reads | PCIe TLP |
| `trn_rx_if`, `trn_tx_if` | `trn_*` | PCIe TLP |
| AXI-Stream of `trn_bridge` | `m_axis_rx_*`, `s_axis_tx_*`: the interface of AMD's 7 Series PCIe core (PG054), which `trn_bridge` builds on the TRN ports of `PCIE_2_1` | Xilinx 7 Series preset |

The pictures are from the run with the DLL issues worked around locally, as described there; the far-left column, the layer of every row, is ours, added to the screenshots.

**Enumeration at `dll_if`.** The decoder learns the Type 0 header from the reads, names every register, and gives each completion the request it answers:

<img alt="WaveCrux Pro PCIe TLP decoder at dll_if: the configuration requests of the enumeration and their completions" src="./0.doc/wavecrux-tl-table.png" width=900 />

The host reads the IDs (`0x00011234` in this run: Device ID 0001, Vendor ID 1234; 1397h:CC00h now), the class code (`0xFF000000`) and the header type, then sizes the BARs: it writes 0xFFFFFFFF and reads back `BAR0 = 0xFFFFF000`, 4 KB of 32-bit memory (`BAR0_SIZE_BITS` in this run; 64 KB, 0xFFFF0000, now), and 0 for BAR1 to BAR5 (BAR2 is in now) (the picture ends at BAR4). None of this reaches TRN: `config_space` answers, `cpl_gen` builds the completions, 11 PCLK after the request.

**Memory requests go on to the SOC.** The first MWr32 and MRd32 to BAR0 pass from `dll_if` to TRN in 7 PCLK (`tlp_rx`, the queues, `tlp_rx_dispatch`), and the MWr32 on to the AXI-Stream with `bar_hit` BAR0 (the MRd32 gets there only at 345 µs, below). The decoder flags the MRd32 red at `dll_if` and TRN: a completion timeout, as its CplD comes 264 µs later and the decoder's default limit is 50 µs:

<img alt="WaveCrux, the first MWr32 and MRd32 to BAR0, from the link to the AXI-Stream of the SOC" src="./0.doc/wavecrux-tl-mem.png" width=900 />

**Where the MRd32 waits.** `trn_bridge` takes both of its beats from the TL at once (TRN RX `dst_rdy` drops only after them), so it leaves the TL's queue, and its credit goes back to the host, right away (a). It waits in `trn_bridge` with `m_axis_rx_tvalid` high until the SOC raises `tready` at 345.46 µs (b): the firmware is still clearing its PIO memory and has not yet released the MWr32 before it. The CplD leaves the SOC 23.8 µs later (c):

<img alt="WaveCrux, the MRd32 waiting in trn_bridge for the SOC" src="./0.doc/wavecrux-tl-wait.png" width=900 />

The Pro decoders' table, filtered on these requests' address, BAR0 + 0x010, names each TLP: the MWr32 (tag 0x16), this MRd32 (0x17) and the last read of the address (0x1D), at `dll_if` (`PCIe TLP #1`), TRN (`#2`) and the AXI-Stream. The latency of this MRd32 is 264.4 µs at TRN, that of the last read 24.4 µs; at the AXI-Stream it is 23.8 µs for both, which is the firmware alone (built without `-O` then; `-Os -flto` now). The `bar_hit`, `latency` and `tag` columns are further right in the same table; we put them next to the label:

<img alt="WaveCrux Pro PCIe TLP decoders, the requests to BAR0 + 0x010 and their completions at dll_if, TRN and the AXI-Stream" src="../../0.doc/5.sim/wavecrux-ep-mrd-table.png" width=900 />

Its Start column gives the share of the TL and `trn_bridge`: 6 PCLK from `dll_if` to TRN and 1 PCLK on to the AXI-Stream on the way in (the MWr32), and on the way out 1 PCLK in `trn_bridge` and 7 in the TL's TX buffer, which takes a TLP whole before it sends it (the CplD of tag 0x1D). A host whose completion timeout is short (the default range of the Base Specification starts at 50 µs) could give up on the first read.

## References
- [PCI Express Base Specification Revision 2.1](../../0.doc/PCIE-base-spec.Rev2-1.pdf)
- [PCIe Primer by Simon Southwell](../../0.doc/pcie-primer.Simon-Southwell.pdf)
- [UG477, 7 Series FPGAs Integrated Block for PCI Express](../../0.doc/2.rtl/ug477_7Series_IntBlock_PCIe.pdf)
- [DLL - TL interface](../0.doc/260511-TL_DPLL-gatemate.pdf)
- [Data Link Layer](../4.dll/README.md)

--------------------
#### End of Document
