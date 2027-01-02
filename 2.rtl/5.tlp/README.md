# PCIe Transaction Layer (TL)

## Description
The **Transaction Layer (TL)** sits between the SOC above and the **Data Link Layer (DLL)** below. It knows what a TLP means:

- **RX:** checks every TLP, keeps within the credits it advertised, answers configuration requests, sends Unsupported Request completions, handles the messages an Endpoint must, and passes memory requests that hit a BAR to the SOC.
- **TX:** merges its own completions and messages with the SOC's TLPs, and sends each only when the link partner has the credits.

It is a PCIe 2.1 Endpoint: function 0, VC0, one MSI vector. BAR0 and BAR1 (`PLUS_BAR1_PIO`) are 32-bit memory; BAR2 (`PLUS_BAR2_BURSTPIO`) is 64-bit prefetchable when it is only RAM (`BAR2_PF`).

The user side follows the AMD `PCIE_2_1` hard block in EP mode ([UG477](../../0.doc/2.rtl/ug477_7Series_IntBlock_PCIe.pdf)): TLPs in 64-bit beats on two AXI-Stream `axis_if` (`s_axis_tx`, `m_axis_rx`) plus the `cfg` sideband. [`trn_compat`](trn_compat.sv) maps them to TRN for logic written for the hard macro ([mapping](#trn-mapping)).

<img alt="Position of the Transaction Layer in the PCIe stack" src="./0.doc/TL_Position.png" width=300 />

## Architecture

<img alt="Transaction Layer block diagram" src="./0.doc/TL_Block_Diagram.png" width=900 />

- **tl_top**: connects the blocks below to `dll_if`, `s_axis_tx`, `m_axis_rx` and `cfg_if`; swaps byte order at the DLL boundary ([byte order](#byte-order)); holds the SOC's TLPs in the TX buffer; takes DL_Up from the DLL state.
- **tlp_rx**: takes TLPs from the DLL word by word, with the DLL's verdict at the end. It checks the header, counts credits and decides what to do. A TLP enters its queue only if the DLL and every check say it is good; otherwise the next one overwrites it. It also keeps the credits given to the link partner, for the DLL's InitFC and UpdateFC.
- **tlp_queue**: a TLP queue in block RAM, with the head straight at the RAM output. Three of them: posted/completion, non-posted, and the SOC's TX buffer. Spare RAM bits carry what `tlp_rx` found, so nobody decodes twice.
- **tlp_rx_dispatch**: takes TLPs out of the two queues in an order the ordering rules allow and acts on them: configuration access, forward to the SOC, Unsupported Request, message. Its user output (`m_axis_rx`) is registered. A request the TL answers itself waits until that register is empty, so no read passes a write still on its way to the user (2.4.1). Meanwhile no new posted TLP or Completion goes to the user, also while the TL sends an MSI, so a stream of DMA Completions cannot hold a configuration read. A consumed TLP releases its credits.
- **config_space**: Type 0 header, PM, MSI and PCI Express capabilities, error status and error message requests.
- **cpl_gen**: builds Cpl and CplD for configuration requests and Unsupported Requests, the PME_TO_Ack and ERR_* messages, and the MSI MWr.
- **tlp_tx**: tracks the partner's credit limits and the credits used, picks `cpl_gen` or the SOC, lets one TLP through the credit gate, and streams it to the DLL. It tells the user how many non-posted header credits are left (`fc_nph`).
- **tl_pkg**: the TL's types, the header decoder (`tlp_kind`, `tlp_class`, `tlp_words`, ...), the configuration registers as structs, and the header and AXI-Stream structs and TRN widths that openPCIE keeps in `pcie_pkg`.

Inside the TL, TLPs also move on `axis_if`, a 64-bit word a beat: `cpl_gen` and the TX buffer's head to `tlp_tx`, and `tlp_rx_dispatch` to `m_axis_rx`. tlast ends a TLP; its flags ride in tuser (`tl_src_user_t`, `tl_txq_user_t`, `tl_app_user_t`). The queues' write sides stay as they are: a TLP is committed, or dropped, only at its end.

Next to the TL:
- **hw_pio, msi_doorbell**: PIO in hardware, one `hw_pio` per BAR, and the firmware's MSI doorbell without a CPU ([below](#hw_pio-pio-in-hardware)).
- **trn_compat**: TRN for logic written for `PCIE_2_1`, in this folder.
- **trn_bridge** in [6.trn_bridge](../6.trn_bridge), as on [openPCIE](https://github.com/chili-chips/openPCIE): between the TL and the SOC ([RTL block diagram](../../0.doc/2.rtl/block-diagram.drawio)), it hands on the BAR hit and throttles the SOC's TX.

## The Interface

| Port        | Type             | Description                                   |
|:----------- |:---------------- |:--------------------------------------------- |
| `clk`       | `input logic`    | PCLK                                          |
| `rst_n`     | `input logic`    | `mac_rst_n`, asynchronous, active low         |
| `dll`       | `dll_if.tl`      | the Data Link Layer                           |
| `s_axis_tx` | `axis_if.slave`  | TLPs from `trn_bridge`                        |
| `m_axis_rx` | `axis_if.master` | TLPs to `trn_bridge`; tuser `core_rx_user_t`  |
| `tx_free`   | `output trn_words_t` | free beats in the TX buffer               |
| `cfg`       | `cfg_if.core`    | status sideband to the SOC                    |

### Byte order
| Bus | Order |
|---|---|
| `dll_if` | byte 0 of a TLP in `[7:0]` of the first word, as the DLL sends it |
| AXI-Stream (UG477, `tl_pkg`) | header DW0 in `[31:0]`, DW1 in `[63:32]`; byte 0 of every DW, payload included, in `[31:24]` |
| TRN (`trn_compat` only) | DW0 in `[63:32]`: the two DWs swapped |

`tl_top` swaps the bytes of every DW at the DLL (`wire_byte_swap`). Every stream inside `pcie_core` is in AXI-Stream order, and headers are read through the `tl_pkg` structs. Only `trn_compat` swaps the two DWs (`trn_dw_swap`, in `trn_pkg`).

<div align="center">
  <img alt="3-DW request header, byte 0 of every DW in [31:24]: H0 Fmt, Type, TC, TD, EP, Attr, Length; H1 Requester ID, Tag, Last and 1st DW byte enables; H2 Address[31:2]" src="0.doc/tlp_header_request.drawio.png" width="48%">
  <img alt="3-DW completion header: H0 as for a request; H1 Completer ID, Status, BCM, Byte Count; H2 Requester ID, Tag, Lower Address" src="0.doc/tlp_header_completion.drawio.png" width="48%">
</div>

### Data Link Layer (dll_if)
- **DL_Up** is `dl_state` in FC_INIT2 or DL_Active, registered. While DL_Up is low the TL is held in reset, as DL_Down must reset an upstream port. The TX credit limits are the exception: `tlp_tx` takes them from InitFC1/InitFC2 in DL_Init and clears them in DL_Inactive. In FC_INIT2 the TL already takes TLPs (3.2.1). A credit it releases there goes out at once as an UpdateFC, between the InitFC2s. A partner still in FC_INIT1 ignores it; the next UpdateFC carries the cumulative count.
- **TLPs**: on two AXI-Stream `axis_if`, `m_axis_tlp` out and `s_axis_tlp` in. A TLP's first word is the one after tlast. The TL starts a TLP only while `tready` is high, then sends it in consecutive words. The DLL drops `tready` from the clock after the first word to the clock after the last, and raises it while its retry buffer has room. tkeep `0Fh` marks a last word that holds one DW; the DLL sends only its lower 4 bytes. On receive, tkeep marks it the same way (END in byte 11), so the TL checks Length to the DW. The TL takes every received word (tready 1); tuser is the DLL's ok.
- **DLLPs**: the TL hands the DLL its credits given so far (`credits`, plus `credits_new` when they move) for UpdateFC, and takes the partner's credits from the InitFC and UpdateFC DLLPs received. Both layers read `dll_pkg`'s `INIT_*`, so they advertise and count the same credits.

### SOC side (s_axis_tx, m_axis_rx and cfg_if)

- **RX** (`m_axis_rx`) carries memory requests that hit a BAR (to the SOC or a `hw_pio`) and all completions. tuser (`core_rx_user_t`, `trn_pkg`), on every beat and decoded in `tlp_rx`, says where a TLP goes: `bar_hit` (a bit per BAR, UG477 `trn_rbar_hit`), `cpl` (a Completion), and `dma_csr` (with `PLUS_DMA`: a 3-DW MemRd or MemWr to LitePCIe's registers, BAR0 `0x8000`-`0xFFFF`).
  - A beat moves when `tvalid` and `tready` are both high; `tlast` marks the last. The first beat after `tlast` or reset starts a TLP. The TL holds a TLP at its first beat until `tready`. DL_Down resets the TL's RX side, `trn_bridge` and the SOC on the same edge, so a TLP always arrives whole.
  - On the SOC's side ([6.trn_bridge](../6.trn_bridge/README.md)) `tkeep` is `8'hFF`, and tuser carries the BAR hit in `[8:2]` (`rx_tuser_t`).
- **TX** (`s_axis_tx`) takes the SOC's TLPs into the TX buffer. A TLP leaves whole, when the arbiter sends it. tkeep and tuser are not read.
  - The buffer is a FIFO of 2^`TRN_TX_ADDR_W` - 1 = 511 beats (`trn_pkg`): one 40K block RAM, 512 x 80 bit, which a 65-bit beat needs at any depth. `tx_free` is its free space.
  - As on `PCIE_2_1`, `trn_bridge` does not wait for `tready` inside a TLP. It throttles `s_axis_tx` between TLPs while `tx_free` is below a largest TLP plus 4: 34 beats, a 4-DW header and `PCIE_MPS_BYTES` (256) of payload; 66 with `PLUS_MPS512B`. So a TLP it lets in always fits, if the SOC keeps to Max_Payload_Size and sends no digest (TD 0: no ECRC). A longer TLP would overwrite the TX buffer; simulation flags it (`tl_top` `a_tx_len`).
  - `tready` is high in DL_Active, except between TLPs while a largest TLP would not fit. Once the TL has begun to take a TLP, it takes it whole (UG477, Destination Throttling of the Transmit Datapath). So a source that watches `tready` instead of `tx_free` cannot overfill the buffer either.
  - Credit type and length come from the header: no `rem`, and no TX qualifier.
  - SOC memory and I/O requests need Bus Master Enable (7.5.1.1). While it is clear, a request at the head is dropped, read or write, so it cannot block the Completions behind it (2.4.1).
- **Completions.** The SOC must answer every memory read, with Completer ID `cfg.id` (`pcie_id_t`: bus, device, function 0). Completions have infinite credits, so the TL always takes them from the link. They share the P queue with the posted credits and the DMA's reads. The queue counts each header with room for an ECRC digest, which it keeps. `RD_BUDGET_WORDS` in `tl_top` is what is left: 359 words without the DMA. Any other requester on the TL's streams must keep its outstanding Completions within that; a CplD of n DWs takes (4 + n) / 2 words. A Completion that does not fit is dropped whole (`tlp_queue`'s `drop`), and the read ends in the requester's Completion Timeout; simulation warns (`a_q_drop`). Posted and non-posted TLPs always fit: `tl_top` checks the queue sizes against the credits at elaboration.
- **cfg**: `id` (`pcie_id_t`): bus and device come from Type 0 configuration writes; the function is 0. `fc_nph` is UG477's `fc_nph` with `fc_sel` 100b, Transmit Credits Available Space: the partner's non-posted header credits left, less the user's requests in the TX buffer. 80h-FFh is negative, 7Fh infinite (UG477 Table 5-14). A request written while it is above 0 never waits for a credit ([Transmit path](#transmit-path)). `nph_in` (ours) pulses a clock after a non-posted request's first beat; `fc_nph` counts it 2 clocks later.

#### TRN mapping

[`trn_compat`](trn_compat.sv) connects user logic written for the 64-bit TRN of `PCIE_2_1` to the TL. Our RTL does not use it; the TL test bench goes through it.

<div align="center"><img alt="TLPs on TRN: MWr32, MRd32 and CplD in 64-bit beats, header DW0 in [63:32], eof on the last beat" src="0.doc/trn_format.drawio.png" width="70%"></div>

| UG477 TRN | Ours | In `trn_compat` |
|---|---|---|
| `trn_td`, `trn_teof` | `s_axis_tx.tdata`, `.tlast` | DWs swapped (`trn_dw_swap`); tlast as it is |
| `trn_tsof` | – | not read: the first beat after `tlast` starts a TLP |
| `trn_tsrc_rdy`, `trn_tdst_rdy` | `s_axis_tx.tvalid`, `.tready` | as they are |
| `trn_tbuf_av` | `tx_free` | the largest TLPs that fit (`trn_tlps_fit`) |
| `trn_trem` | – | not read: the TL takes the length from the header |
| `trn_tsrc_dsc`, `trn_terrfwd`, `trn_tstr`, `trn_tecrc_gen` | – | not supported, not read |
| `trn_rd`, `trn_reof` | `m_axis_rx.tdata`, `.tlast` | DWs swapped (`trn_dw_swap`); tlast as it is |
| `trn_rsrc_rdy`, `trn_rdst_rdy` | `m_axis_rx.tvalid`, `.tready` | as they are |
| `trn_rsof` | – | rebuilt: an in-packet register (UG477 Appendix G) |
| `trn_rrem` | – | rebuilt from the header: the length |
| `trn_rbar_hit` | `m_axis_rx.tuser` `bar_hit` | as it is (BAR0, BAR1, BAR2); 0 for a completion |
| `trn_rerrfwd`, `trn_recrc_err`, `trn_rsrc_dsc` | – | 0: a poisoned completion reaches the user unflagged, no ECRC, no TLP cut short |
| `trn_lnk_up` | – | `dll_up` of `pcie_core` |
| `cfg_bus_number`, `cfg_device_number`, `cfg_function_number` | `cfg.id` | as they are |
| `cfg_command`, `cfg_dcommand` | `cfg.command`, `.dcommand` | the Command and Device Control registers: Bus Master Enable, Max_Payload_Size, Max_Read_Request_Size, for a requester (LitePCIe's DMA) |
| `cfg_interrupt`, `cfg_interrupt_rdy`, `cfg_interrupt_msienable` | `cfg.int_req`, `.int_rdy`, `.msi_en` | MSI, one vector |
| `cfg_interrupt_assert`, `cfg_interrupt_di`, `cfg_interrupt_do`, `cfg_interrupt_mmenable`, other `cfg_*` | – | not supported (no INTx, one MSI vector), no port |
| `trn_terr_drop`, `trn_tcfg_*`, `trn_rnp_*`, `trn_rfcp_ret`, `trn_fc_*`, `trn_tdllp_*` | – | not supported, no port |

The TL's user side has no requester features either: no tags, Completion Timeout or Unexpected Completion check. Our own DMA has them ([8.dma](../8.dma/README.md#when-a-read-fails)). Without the DMA nothing here sends reads, so every Completion received is an Unexpected Completion ([`pcie_core`](../pcie_core.sv)), then dropped.

### Settings
These are localparams, not module parameters (`tl_top` has none). Each row says where it lives.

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
| `BARn_RAM_KB`, `BARn_SOC_IF` | 4, 4, 4; 0 | each `hw_pio`'s RAM and its soc_if ([below](#hw_pio-pio-in-hardware), `top_pkg`) |
| `PLUS_DMA`         | `1'b0`         | LitePCIe's DMA in hardware ([8.dma](../8.dma/README.md), `top_pkg`) |
| `PLUS_EDUBOS5`     | `1'b0`         | 0: no CPU; a `hw_pio` and `msi_doorbell` serve BAR0 in hardware ([2.rtl](../README.md#without-the-cpu-plus_edubos5--0), `top_pkg`) |
| `PLUS_CC_FIFO_HM`  | `1'b1`         | the DMA's FIFOs on GateMate's `CC_FIFO_40K` ([8.dma](../8.dma/README.md), `top_pkg`) |
| `INIT_PH`          | `8'd8`         | Posted header credits advertised (`dll_pkg`)         |
| `INIT_PD`          | `12'd64`       | Posted data credits advertised (`dll_pkg`): 4 MemWr of 256 bytes |
| `INIT_NPH`         | `8'd8`         | Non-posted header credits advertised (`dll_pkg`)     |
| `INIT_NPD`         | `12'd8`        | Non-posted data credits advertised (`dll_pkg`)       |
| `TL_P_ADDR_W`      | `9`            | Posted/completion queue depth, `2^n` words, worked out in `tl_pkg`: the posted credits, all of the DMA's Completions (every slot of `dma_tags` at the worst MRRS; an aligned read of N DWs takes N/16 CplDs) and 28 words for other requesters fit, each header counted with its ECRC digest; at least 9. With the DMA: 500 of 511 words. Past 511, `pcie_core` stops the build |
| `TL_NP_ADDR_W`     | `6`            | Non-posted queue depth, `2^n` words, worked out in `tl_pkg` from the non-posted credits (digest counted) |
| `ASPM_SUPPORT`     | `ASPM_NONE`    | Link Capabilities ASPM Support: none, as the MAC has no L0s or L1 (`config_space`, as are the rows below) |
| `L0S_EXIT_LATENCY` | `3'b111`       | Link Capabilities L0s Exit Latency                   |
| `L1_EXIT_LATENCY`  | `3'b111`       | Link Capabilities L1 Exit Latency                    |
| `L0S_ACCEPT_LAT`   | `3'b000`       | Device Capabilities Endpoint L0s Acceptable Latency: 64 ns, so a host keeps L0s off on its side too |
| `L1_ACCEPT_LAT`    | `3'b111`       | Device Capabilities Endpoint L1 Acceptable Latency   |
| `SLOT_CLOCK`       | `1'b1`         | Link Status Slot Clock Configuration                 |


## Receive path

<img alt="Transaction Layer receive flow" src="./0.doc/RX_flow.png" width=900 />

### Checks
Every received TLP is checked before it is committed to a queue. A failed check discards it.

| Check                                                                  | Result                     |
|:---------------------------------------------------------------------- |:-------------------------- |
| Fmt/Type is not a defined TLP type                                     | Malformed TLP              |
| Number of DWs does not match the header (Length, TD; 2.2.2, 2.2.3): words, and the DLL's tkeep for the last one | Malformed TLP |
| Payload larger than Max_Payload_Size                                   | Malformed TLP              |
| Configuration or I/O request with TC, Attr, Length or Last BE not as required | Malformed TLP       |
| A Message that must use TC0 on another TC: Unlock, PM, INTx, Error, Set_Slot_Power_Limit (2.2.8.1-5) | Malformed TLP |
| TLP exceeds the credits allocated to the link partner                  | Receiver Overflow          |

The digest of a TLP with TD set is not checked (no ECRC support), but it counts in the length.

### Queues and ordering
Posted requests and completions share one queue; non-posted requests use the other. Each non-posted TLP carries the number of posted ones received before it, and waits until that many are gone: it never passes a posted one. The reverse never blocks: if the non-posted head cannot be served (e.g. the SOC is not ready), the posted queue keeps going.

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

BAR hits require Memory Space Enable and the function in D0. An Unsupported Request completion to a memory read gets Byte Count and Lower Address from Length, the byte enables and the address, as a successful one would (Tables 2-31 and 2-32). For one to an AtomicOp, Byte Count is the operand size. All other completions have Byte Count 4 and Lower Address 0.

## Transmit path

<img alt="Transaction Layer transmit flow" src="./0.doc/TX_flow.png" width=900 />

`tlp_tx` alternates between `cpl_gen` and the SOC, whose TLPs come from the TX buffer. It looks at one candidate at a time, the head TLP of one source. It moves to the other source when that one has a TLP and the candidate cannot go. A TLP is sent only if every credit type it needs passes the gating test of 2.6.1.1:

`(CREDIT_LIMIT - (CREDITS_CONSUMED + needed)) mod 2^[Field Size] <= 2^[Field Size] / 2`

Credit types advertised as 0 in InitFC are infinite and always pass. A SOC request needs Bus Master Enable: one at the head is dropped while it is clear, posted or not. That drop is our choice. Held, it would block every Completion behind it, BAR0 reads included. A D3hot write to PMCSR clears it: a DMA read held at the head once kept that write's own Completion back for good (5.sim `rtl-case-d3`). A dropped read is flagged (`cfg_if.rd_drop`): the DMA fails it at once, with no Completion Timeout logged. A dropped MemWr is flagged too (`cfg_if.wr_drop`), with its source: [`dma_tx`](../8.dma/dma_tx.sv) marks its TLPs in `tuser`. It has no error path, so `dma_csr` counts both ([`bme_drops`](../8.dma/README.md#registers)).

A read that finds no NP header credit steps aside, into a park of one read, and the TLPs behind it go on. A posted request must be able to pass a non-posted one, and a Completion may (Table 2-40, A3 and D3). The read goes from the park as soon as a credit comes. A second blocked read waits at the head, and the TLPs behind it with it.

So the DMA queues a read only with a credit for it. `tlp_tx` counts the user's non-posted requests from their first word in the TX buffer until each passes the gate or is dropped. `fc_nph` is the credits left less that count, from flops, 3 clocks after the request's first beat on `s_axis_tx`. `dma_tx` starts an MRd only while `fc_nph` is above the requests that went to the TL in the last 2 clocks ([8.dma](../8.dma/README.md#architecture)). The TL shows each on `cfg.nph_in`, decoded from its own flops: `dma_tx` reads no TLP type off its TX stream, whose data can come straight from `hw_pio`'s block RAM. Its reads then never wait at the head, and writes and Completions go on (openPCIE_BFM `TL.NP-PASS`). The park stays for the SOC's reads, which come through `trn_bridge` without that gate. The gate costs 237 `CPE_LT` and 19 `CPE_FF` in the full build.

### Completions and posted writes (D2a)

A Completion must not pass a Posted Request (2.4.1, Table 2-34, D2a). A posted request may pass a Completion (A5a). So an internal Completion waits for the SOC's posted TLPs queued before its request came. It need not wait for later ones, and must not wait for ever: a host that returns credits slowly keeps the TX buffer full, and the Completion would starve into the host's Completion Timeout (2.8).

`tlp_tx` counts the SOC's posted TLPs in the TX buffer, from the first word in until each passes the gate or is dropped. A second counter takes that count when a non-posted request arrives and counts it down as they go. When the TL takes a request to answer it, its Completion gets that count and goes once it reaches 0. The TX buffer keeps order, so those TLPs go first. Writes queued after the request was taken never hold it.

The count is the latest request's, so it may include a few writes queued after an older request came. That keeps D2a and costs two 9-bit counters, not one per request.

Why at the request: the host may send 8 config reads at once, and `cpl_gen` answers them one by one. A count taken at each Completion would make each wait for a full buffer of writes. Taken at the request, the whole burst waits for one.

The cost: a Completion behind a C2H stream waits for at most one TX buffer of writes, 4 KB. Measured with the DMA Writer streaming without pause (5.sim `rtl-cfg-c2h`, 1,000 config reads, bursts of up to 8): 3.4 to 19.6 us (mean 9.5); with a slow host that returns credits at 167 MB/s (`FC_RATE=24`), 3.4 to 11.4 us (mean 7.9). Both within the shortest Completion Timeout, 50 us (2.8).

Why the count: a Completion that waits only while a posted TLP sits idle at the head passes the writes queued behind the one being sent. Behind a slow host, where the head always waits for credits, it starves until the stream stops (2.2 ms).

The host ever slower (5.sim `rtl-rate-sweep`: openPCIE_BFM's `rate-sweep.sh --bound`, 300 config reads at each pace, 2026-12-18). The bound is 3.4 us + 4 KB / R, +30%, R the rate the host takes the writes. Every wait stays under 50 us, down to 58 MB/s. Below about 88 MB/s a full 4 KB queue alone would take longer than 50 us to drain: D2a's own limit, not a stall.

| `FC_RATE` | R, MB/s | Wait, us: min / mean / max | Bound, us | |
|---|---|---|---|---|
| 4 | 213.4 | 3.4 / 8.3 / 17.4 | 22.6 | ✅ |
| 20 | 203.3 | 3.4 / 7.8 / 14.3 | 23.5 | ✅ |
| 24 | 169.5 | 3.4 / 7.7 / 11.4 | 27.6 | ✅ |
| 30 | 134.8 | 3.4 / 8.6 / 12.6 | 33.8 | ✅ |
| 36 | 112.7 | 3.4 / 9.9 / 13.2 | 39.7 | ✅ |
| 42 | 96.9 | 3.4 / 10.6 / 12.8 | 45.7 | ✅ |
| 48 | 84.9 | 3.4 / 12.0 / 14.6 | 51.6 | ✅ |
| 56 | 73.0 | 3.4 / 13.5 / 14.5 | 59.5 | ✅ |
| 64 | 63.8 | 3.4 / 15.5 / 16.6 | 67.6 | ✅ |
| 70 | 58.3 | 3.4 / 17.0 / 18.1 | 73.7 | ✅ |

The host also sees the order (5.sim `rtl-order-pc`, `rtl-order-pc-lb`: openPCIE_BFM `OrderPc()`, `TL.ORDER-PC`). The DMA Writer fills buffers; the host reads its loop status at random, and every buffer it counts must be in memory. A quarter of those reads, if still unanswered 4 us later, get a config read then: by then the status was read, so the config Completion must come behind every buffer it names. Fed by the Reader, the old `tlp_tx` fails this 12 times in 32 pairs: an MRd at the head let the Completion pass. The new one: 0.

## Flow control
- **Transmit**: the credit limits come from the first InitFC1 or InitFC2 of each credit type, then from UpdateFC. They are kept during DL_Init and cleared while the DLL is in DL_Inactive.
- **Receive**: `CREDITS_ALLOCATED` starts at `INIT_*` and grows as TLPs leave the queue, consumed by the TL or taken by `trn_bridge` on `m_axis_rx`. Every release of posted or non-posted credits sends an UpdateFC with the new value. The DLL also sends the last value about every 30 µs (937 PCLKs, 29.98 µs; an UpdateFC may come sooner).

## hw_pio: PIO in hardware

[`hw_pio`](hw_pio.sv) serves the MemWr and MemRd of one BAR by itself, single and burst, with no CPU. `pcie_core` has one per BAR: BAR2 (`PLUS_BAR2_BURSTPIO`), BAR1 (`PLUS_BAR1_PIO`), BAR0 (`PLUS_EDUBOS5` 0). Each sits on the TL's streams between the TL and `trn_bridge`. It takes the TLPs whose `bar_hit` bit is its BAR and passes the rest on in the same clock, with no register on the way. It sends its CplDs between the TLPs from below, one per Max_Payload_Size block of a MemRd (2.3.1.1).

With `BARn_SOC_IF` 1 in `top_pkg`, a BAR has two layouts:

1. **Internal RAM** of `BARn_RAM_KB` from the start of the BAR window, **with soc_if mapped to the rest.** An internal address decoder and read mux pick the RAM or soc_if.
2. **No RAM** (`BARn_RAM_KB` 0): **the whole BAR window goes out on soc_if.** Attach registers, RAM or anything else.

With `BARn_SOC_IF` 0, the default, the RAM is aliased over the whole window. soc_if is tied off, and synthesis removes it.

| `top_pkg`        | BAR0             | BAR1            | BAR2                 |
|:---------------- |:---------------- |:--------------- |:-------------------- |
| on               | `PLUS_EDUBOS5` 0 | `PLUS_BAR1_PIO` | `PLUS_BAR2_BURSTPIO` |
| window, `BARn_SIZE_BITS` | 16: 64 KB | 12: 4 KB   | 16: 64 KB            |
| `BARn_RAM_KB`    | 4                | 4               | 4                    |
| `BARn_SOC_IF`    | 0                | 0               | 0                    |
| prefetchable, 64-bit | never        | never           | `BAR2_PREFETCH` 1 and `BAR2_SOC_IF` 0 |

A TLP may not cross a 4 KB boundary (2.2.7). So with a RAM of 0 or a multiple of 4 KB, every TLP goes wholly to the RAM or wholly to soc_if, by its address. None is split.

**Prefetchable BAR2.** A BAR that is only RAM is prefetchable (`BAR2_PF` in `top_pkg`: `BAR2_PREFETCH` 1, the default, with BAR2 on and no soc_if). Its reads have no side effects and merged writes do no harm. So Linux offers user space a write-combined mapping, `resource2_wc`: 64-byte writes with no kernel driver ([measured](../8.dma/README.md#prefetchable-bar2-write-combined-writes-from-user-space)).

- **A prefetchable BAR is 64-bit** (7.5.2.1). BAR2 takes BAR3 for its upper half: the type bits read `1100b`, BAR3 is writable, and the TL compares `Address[63:32]` of a 4-DW request with it. The host may place BAR2 above 4 GB; its requests then come with 4-DW headers (2.2.4.1).
- **Never with soc_if** (`BAR2_SOC_IF` 1): the user's registers may have read side effects, or may not take merged writes.
- **BAR0 stays non-prefetchable.** It holds `msi_doorbell` (a write there sends an MSI, which merged writes would break), the DMA registers, or the firmware.
- **BAR1 stays non-prefetchable**: a 64-bit BAR1 would take BAR2's slot.

**The soc_if contract.** soc_if is eduBOS5's SOC bus ([`7.soc/soc_if.sv`](../7.soc/soc_if.sv)). `hw_pio` is the master, your logic the slave.

- One DW per transfer: `vld` with `addr`, `we` and `wdat`, held until `rdy`. The transfer is the clock with both high. `we` are the byte enables; none set means a read, and `rdat` is taken with `rdy`.
- `addr` is the DW's word address in the BAR window (byte offset / 4). Offsets inside the RAM never appear.
- The host's byte order: byte 0 of the DW, the lowest address, is `[7:0]` and `we[0]`. A 32-bit value an x86 host writes reads back as the same value.
- A MemWr's DWs come in address order; a DW with no byte enabled is skipped. A MemRd's DWs are read in order, one at a time, while its CplDs go out (the TL accepts a CplD with gaps).
- `rdy` may come a clock after `vld`, or later. Every request must be answered: a missing `rdy` stalls the BAR. The bus runs on PCLK and `core_rst_n` (the interface's `clk`, `arst_n`).

**How to attach your logic.** [`pcie_top`](../pcie_top.sv) holds the three buses, `bar0_soc` to `bar2_soc`, each with a tie-off that answers every request at once and reads 0. Replace the tie-off of your BAR with your slave, e.g. `my_regs u_regs (.bus (bar1_soc));`, and set `BARn_SOC_IF` 1. The 3-BAR test does exactly that with a memory model (`5.sim/models/soc_user_model.sv`, `SOC_USER_MODEL`).

[`msi_doorbell`](msi_doorbell.sv) (`PLUS_EDUBOS5` 0) does the rest of the firmware's job for the host. A 1-DW MemWr to BAR0 `0xF80`-`0xFFF`, with MSI Enable and Bus Master Enable set, writes that DW to the host at `BAR0_MSI_MARKER` and raises one MSI. The first MemRd to BAR0 sets `fw_pass`. It sits just above the BAR0 `hw_pio` and sends its MWr into that `hw_pio`'s TX, in `trn_bridge`'s place.

### Where each transaction ends

One picture per build ({`PLUS_EDUBOS5`, `PLUS_BAR2_BURSTPIO`, `PLUS_DMA`}), plus the 3-BAR configuration. Masters: [`0.doc/2.rtl`](../../0.doc/2.rtl) `transactions-*.drawio`.

<div align="center">
  <img alt="Build 000, the default: configuration requests end at config_space; BAR0 MemWr and MemRd at the BAR0 hw_pio, 4 KB RAM aliased over the 64 KB window; a 1-DW MemWr to BAR0 0xF80-0xFFF also at msi_doorbell, which writes the marker to the host and raises the MSI through the TL; Completions dropped; BAR1 and BAR2 not implemented: Unsupported Request at the TL" src="../../0.doc/2.rtl/transactions-000.drawio.png" width="49%">
  <img alt="Build 100: eduBOS5 and its firmware answer BAR0 through trn_bridge and the SOC's CSR window, and raise the MSI; BAR2 not implemented: Unsupported Request at the TL" src="../../0.doc/2.rtl/transactions-100.drawio.png" width="49%">
  <img alt="Build 110: BAR0 at eduBOS5 as in 100, BAR2 at its hw_pio with 4 KB of RAM, aliased over the 64 KB window" src="../../0.doc/2.rtl/transactions-110.drawio.png" width="49%">
  <img alt="Build 111, the full build: as 110, and the DMA takes 3-DW requests to BAR0 0x8000-0xFFFF (its registers) and the Completions to its own reads, and adds its MSI" src="../../0.doc/2.rtl/transactions-111.drawio.png" width="49%">
  <img alt="The 3-BAR configuration: BAR0 hw_pio with 4 KB RAM and soc_if for the rest of 64 KB, BAR1 hw_pio all soc_if (4 KB), BAR2 hw_pio with 4 KB RAM, aliased; msi_doorbell on BAR0; the user's logic on the soc_if buses" src="../../0.doc/2.rtl/transactions-3bar.drawio.png" width="49%">
</div>

## Configuration space

<div align="center"><img alt="Type 0 configuration space, 00h to FFFh: implemented registers in green (IDs, Command, Status, Class Code, Header Type, Cache Line Size, BAR0, Subsystem IDs, Capabilities Pointer, Interrupt Line; PM capability at 40h with PMCSR D0/D3hot; PCI Express capability at 50h; MSI capability at 90h; Vendor-Specific capability at A0h, revision 4, with five 16-bit link counters at A4h to ACh; AER at 100h with sticky status, fixed masks and severity, First Error Pointer); build options with a dashed orange border, reading 0 without them (BAR1: PLUS_BAR1_PIO; BAR2: PLUS_BAR2_BURSTPIO; BAR3, its upper half: BAR2_PF; Device Capabilities 2 and Device Control 2, Completion Timeout Disable: PLUS_DMA; error injection at B0h and B4h, VSC revision 5: PLUS_ERR_INJ); not implemented, reading 0, in grey (BIST, Latency Timer, BAR4-5, CardBus CIS, Expansion ROM, Max_Lat, Min_Gnt, Interrupt Pin, PM Data, Slot and Root registers, Device Status 2, Link Capabilities 2, Link Status 2, AER Header Log, unused space)" src="./0.doc/Config_Space.drawio.png" width="75%"></div>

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
| MSI (90h)                | One vector, 64-bit Message Address, no per-vector masking. MSI Enable, Multiple Message Enable, Message Address, Upper Address and Data are writable. The TL sends the MWr itself on `cfg_if.int_req` (`trn_compat`: `cfg_interrupt`), with Bus Master Enable, behind the user's posted TLPs queued before the request (2.4.1). A second source that joins a waiting request takes a new count, so the MSI waits for its TLPs too. Later ones never hold it, so a running DMA does not starve it. It never takes `cpl_gen` in the clock a request the TL answers is taken. A request while MSI Enable or Bus Master Enable is clear is taken at once (`int_rdy`): holding it would stall its user, as msi_doorbell takes no RX meanwhile. Without Bus Master Enable the MSI stays pending, like the Pending bit of a masked vector (PCI 3.0, 6.8.3.4), and goes once it is set again; later requests share it. If a posted TLP it must follow is dropped meanwhile, it is dropped too: it would report data the host never got (2.4.1). The same holds for a posted TLP dropped before the request came: that source's next request is taken at once, and no MSI goes. This is kept per source (`cfg_if.wr_drop`: the DMA's, or the rest), so a SOC drop never kills the DMA's MSI, nor the other way round. Stopping or starting the DMA Writer forgets its drop: the driver reprograms it then, so its next buffer is new data. The DMA Reader's IRQ follows no posted data: it always goes. Without MSI Enable no MSI goes, and clearing MSI Enable drops a pending one and forgets the drops: the function may not use MSI then (PCI 3.0, 6.8.1.3) |
| Vendor-Specific (A0h) | 16 bytes, revision 4 (24 bytes, revision 5, with `PLUS_ERR_INJ`): five 16-bit [link counters](../../6.test/README.md#the-a0h-register-block) ([`link_counters`](../link_counters.sv)), two a DW at A4h to ACh, that wrap; a write clears the counter under its byte enables. The last capability: Next 00h |
| AER (100h) | the [AER capability](#aer-capability-100h): sticky status, fixed masks and severities, First Error Pointer |

Each register is one 32-bit word with a write mask (and an RW1C mask where needed), merged with the configuration write's byte enables (`cfg_write_merge`, `cfg_w1c` in `tl_pkg`). The Bus and Device Number are captured from every Type 0 configuration write to function 0, before its completion is built. They serve as Completer ID and Requester ID.

## Error handling
Errors follow Figure 6-2 (6.2.5) with Advanced Error Reporting. Each error sets its Device Status bit, whatever the masks, and its AER status bit. Then, if unmasked, it updates the First Error Pointer and sends the Message its severity and the enables allow. An Advisory Non-Fatal error (6.2.3.2.4) is handled as correctable: Correctable Error Detected, UR Detected for a UR (7.8.5), and AER's Advisory Non-Fatal bit. That bit is masked by default, so it sends no Message.

| Error                                    | Severity            | Device Status            | AER status bit | Message, if enabled |
|:---------------------------------------- |:------------------- |:------------------------ |:-------------- |:------------------- |
| Malformed TLP                            | Fatal               | Fatal Error Detected     | UE 18          | ERR_FATAL           |
| Receiver Overflow                        | Fatal               | Fatal Error Detected     | UE 17          | ERR_FATAL           |
| Data Link Protocol Error (the DLL)       | Fatal               | Fatal Error Detected     | UE 4           | ERR_FATAL           |
| Unsupported Request, posted              | Non-Fatal           | Non-Fatal, UR Detected   | UE 20          | ERR_NONFATAL        |
| Unsupported Request, completion sent     | Advisory Non-Fatal  | Correctable, UR Detected | CE 13          | none (masked)       |
| Poisoned MWr to any BAR, discarded       | Non-Fatal           | Non-Fatal; Status: Detected Parity Error | UE 12 | ERR_NONFATAL |
| Other poisoned TLP (CfgWr: UR completion; CplD: to the SOC) | Advisory Non-Fatal | Correctable; Status: Detected Parity Error | CE 13 | none (masked) |
| Completion Timeout (the DMA)             | Non-Fatal           | Non-Fatal                | UE 14          | ERR_NONFATAL        |
| The DMA's read answered with Unsupported Request, Completer Abort or poisoned data | the driver's to handle | Status: Received Master Abort, Received Target Abort, or Master Data Parity Error (with Parity Error Response) | none | none |
| Unexpected Completion (the DMA; without it, every Completion) | Advisory Non-Fatal  | Correctable              | CE 13          | none (masked)       |
| Receiver Error, Bad TLP, Bad DLLP, REPLAY_NUM Rollover, Replay Timer Timeout (the DLL) | Correctable | Correctable Error Detected | CE 0, 6, 7, 8, 12 | ERR_COR |

When the messages go out:
- **ERR_FATAL**: Fatal Error Reporting Enable or SERR# Enable is set.
- **ERR_NONFATAL** for an Unsupported Request: (Unsupported Request Reporting Enable or SERR# Enable) and (Non-Fatal Error Reporting Enable or SERR# Enable). For a poisoned MWr or a Completion Timeout: Non-Fatal Error Reporting Enable or SERR# Enable.
- **ERR_COR**: Correctable Error Reporting Enable; SERR# Enable does not apply.

Sending ERR_FATAL or ERR_NONFATAL with SERR# Enable set also sets Signaled System Error. With several pending, one of each kind goes, the most severe first. The DLL reports its errors on `dll_if.dl_err` ([4.dll](../4.dll/README.md#errors-to-the-tl)).

### AER capability (100h)

[`aer_cap`](aer_cap.sv), PCIe 2.1 7.10, version 1, the only extended capability (Next 000h). Its status is sticky: it runs on the fundamental reset (`mac_rst_n`: PERST#), not on the link, so the host can read it after a link down.

| Offset | Register | Here |
|:------ |:-------- |:---- |
| 100h | Enhanced Capability Header | `00010001`: ID 0001h, version 1, Next 000h |
| 104h | Uncorrectable Error Status | RW1CS: bits 4, 12, 14, 16, 17, 18, 20 ([the table](#error-handling)); the rest 0 |
| 108h | Uncorrectable Error Mask | 0, read-only: all unmasked |
| 10Ch | Uncorrectable Error Severity | `00462030`, read-only: the spec's defaults |
| 110h | Correctable Error Status | RW1CS: bits 0, 6, 7, 8, 12, 13 |
| 114h | Correctable Error Mask | `00002000`, read-only: Advisory Non-Fatal masked |
| 118h | Advanced Error Capabilities and Control | First Error Pointer [4:0], ROS; no ECRC |
| 11Ch-128h | Header Log | 0 |

To save gates the masks and severities are fixed at their defaults, and there is no Header Log. A host that writes them sees its write ignored. With Advisory Non-Fatal masked, an Unexpected Completion never sets UE 16: it is an Advisory Non-Fatal error while its severity is Non-Fatal.

## Where it departs from PCIe 2.1

| What | Base 2.1 | Issue |
|---|---|---|
| AER: Uncorrectable Error Mask and Severity, Correctable Error Mask read-only at their defaults (RWS in the spec); no Header Log (reads 0), no ECRC | 7.10.3-7.10.8 | |
| Error Messages coalesce: while one of a kind waits to be sent, more errors of that kind send no more (Figure 6-2: one per error) | 6.2.5 | |
| No ASPM: Link Capabilities ASPM Support 00b, Reserved in Base 2.1 (L0s support required), No ASPM Support from Base 3.0 | 5.4.1, 7.8.6 | [#11](https://github.com/chili-chips/openCologne-PCIE/issues/11) |
| PM_Enter_L1 is never sent: D3hot does not take the link to L1 | 5.3.2.1 | |
| BAR1 is non-prefetchable even when it is only RAM, by choice: a prefetchable BAR is 64-bit, and BAR1's upper half would take BAR2's slot. BAR2 that is only RAM is prefetchable ([prefetchable BAR2](#hw_pio-pio-in-hardware)) | 7.5.2.1 | |

## Simulation
[`sim/tb_tl_top.sv`](sim/tb_tl_top.sv) tests `tl_top` with `trn_bridge` above it, as in `pcie_core`, through their interfaces. The test bench plays three parts:

- **the DLL** on `dll_if`: injects TLPs and DLLPs in DLL byte order, steps `dl_state` through DL_Init, and takes the TL's TLPs with the retry buffer's `tready` behaviour;
- **the Root Complex** that issues the requests;
- **a PIO application** with a memory behind BAR0, on the AXI-Stream side of `trn_bridge`.

`run-tl.sh` runs on Verilator only.

When the SOC drops `m_axis_rx.tready`, `trn_bridge` still takes two words from the TL (its output register and one more). So a two-word TLP leaves the TL and frees its credits. That is why steps 12 and 14 hold the SOC back on three-word TLPs, which stay in the TL.

```sh
cd 2.rtl/5.tlp/sim
bash run-tl.sh              # whole test, about 30 s with the Verilator build
bash run-tl.sh --seed 7     # other random sequence in step 19
bash run-tl.sh --dump       # with a waveform
```

Build products and the waveform go to `$SERDES_BUILD_DIR/tl` (default `~/.cache/opencologne-pcie`).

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
| 18   | SOC MWrs without Bus Master Enable: 30 of 128 bytes (18 beats), none sent, all dropped, each flagged on `cfg.wr_drop`, the TX buffer empty again; none sent once Bus Master Enable is set |
| 19   | 80 random memory writes and reads with random back-pressure from the SOC, credits respected as the DLL would |
| 20   | DL_Down resets the TL, transmit stops at the completion credit limit and resumes after UpdateFC |
| 21   | DL_Down in the middle of a TLP on `m_axis_rx`: `trn_bridge` is reset with the link, as in `pcie_core`; the cut TLP is gone, and the next TLP reaches the SOC whole |
| 22   | A poisoned MWr dropped (Non-Fatal), the DLL's errors: ERR_COR and ERR_FATAL by their enables and SERR#; the DMA's failed reads in Status, Device Status and ERR_NONFATAL, Transactions Pending, Completion Timeout Disable |
| 23   | MSI through `trn_compat` (`cfg_interrupt`): none while MSI Enable is clear, the request dropped (`cfg_interrupt_rdy`); none while Bus Master Enable is clear, the request taken and the MSI pending, sent once when it is set again; a pending one dropped by clearing MSI Enable, and by dropping the SOC MWr it waits behind; after a drop before the request, that source's next MSI dropped (SOC and DMA Writer apart), the Reader's and the other source's sent, Reader and Writer together sent, a Writer stop and start forgets its drop (not the SOC's), MSI Enable 0 forgets the drop; a 3DW MWr, and a 4DW one with an Upper Address, of the Message Data; never ahead of a SOC MWr handed over before it, also when the request comes 0 to 9 clocks behind the MWr's last beat |
| 24   | The SOC takes nothing while 48 CplDs of 32 DWs arrive: the P queue fills, the CplDs that do not fit are dropped whole, and each one let through is whole and its own (`tlp_queue` GUARD_FULL) |
| 25   | 30 SOC MWrs wait for credits: 27 enter, `tx_free` drops to 25 and `trn_bridge` holds the SOC back; Bus Master Enable cleared: all 30 dropped and flagged (`wr_drop`), a BAR0 read behind them answered, none sent once it is set again (S5) |

`trn_bridge` reaches the TL through `trn_compat`. On TRN RX the bench also checks `trn_rsof` on every first beat, and on every last beat `trn_rrem` against the header length and `trn_recrc_err` 0. On every clock: no TRN TX beat from `trn_bridge` finds `tready` low or the TX buffer full, `trn_tbuf_av` matches `tx_free`, and `tready` never drops inside a TLP. The BAR hit on `m_axis_rx` tuser is checked against `trn_rbar_hit`.

The other benches each test one block:

- [`sim/tb_tlp_rx.sv`](sim/tb_tlp_rx.sv): the receive side alone (`tlp_rx`, its queues, `tlp_rx_dispatch`). Random TLPs of every kind (good, malformed, past the credits, rejected by the DLL) go to a user that is ready or not. A spec model says what must come of each and in which order, and that every credit comes back.
- [`sim/tb_tlp_tx.sv`](sim/tb_tlp_tx.sv): the transmit side alone (`tlp_tx`). Both sources send random TLPs; the host returns credits late and sends DLLPs to ignore; the DLL is ready or not; Bus Master Enable comes and goes; the link drops between runs. A model checks every TLP goes out whole, in order, within the host's credits, with an exact count, and `fc_nph` every clock. Only a parked read goes out after later TLPs. Also: our Completion never passes a posted TLP the SOC queued before its request, none queued after the TL took it holds it, a request without Bus Master Enable is dropped whole (and nothing else) and flagged once (`rd_drop`, or `wr_drop` with its source), and neither source starves.

```sh
bash run-tlp-rx.sh [+seed=N] [+tlps=N]   # 20,000 TLPs, about 1 s after the build
bash run-tlp-tx.sh [+seed=N] [+tlps=N]   # 20,000 TLPs, about 1 s after the build
```

- [`sim/tb_hw_pio.sv`](sim/tb_hw_pio.sv): `hw_pio` between a TL model and the real `trn_bridge`, with a memory model on soc_if (0 to 3 clocks to answer). It fills the window, then sends random MemWr and MemRd (3DW and 4DW, byte enables, up to 128 DWs) and checks every CplD against a reference memory. With soc_if: requests right at the RAM's edge, no soc_if request below it, the host's byte order. TLPs for the SOC pass both ways unchanged, under random back-pressure. `run-pio.sh` runs three layouts: `ram` (64 KB window, 4 KB RAM aliased over it, like BAR2; requests to all of it), `mix` (64 KB window, 4 KB RAM, soc_if above) and `soc` (4 KB window, all soc_if).

```sh
bash run-pio.sh             # 3000 requests each, a few seconds
bash run-pio.sh --seed 7 --ops 10000 mix
```

- [`sim/tb_link_counters.sv`](sim/tb_link_counters.sv) (`bash run-cnt.sh`): `link_counters` against a model, every clock. The counters start near the top and must wrap from FFFFh to 0. Events and clears are random, also in the same clock (the event is not lost); 8b/10b errors count only in L0.
- [`sim/tb_msi_doorbell.sv`](sim/tb_msi_doorbell.sv) (`bash run-db.sh`): which 1-DW MemWrs ring `msi_doorbell`. Only one to BAR0 0xF80-0xFFF with First DW BE 1111, MSI Enable and Bus Master Enable on (3-DW and 4-DW headers). Each rings once, its DW goes to BAR0_MSI_MARKER, one MSI follows, and every write goes on to the hw_pio below.
- [`sim/tb_cpl_gen.sv`](sim/tb_cpl_gen.sv) (`bash run-cg.sh`): the MSI's order against the user's posted TLPs (2.4.1). The DMA asks, then the SOC joins at each clock of the wait. The MSI may not start while a TLP queued before any request it serves is still queued; a TLP queued after them never holds it.
- [`sim/tb_clk_rst_gen.sv`](sim/tb_clk_rst_gen.sv) (`bash run-rst.sh`): the EP's resets ([`clk_rst_gen`](../clk_rst_gen.sv)). PERST# and `phy_rdy` each assert `mac_rst_n` on their own; every release comes at a clock edge of its domain.

### Formal

[`formal/fv_tlp_tx.sv`](formal/fv_tlp_tx.sv) wraps the SOC's TX buffer (`tlp_queue`) and `tlp_tx` in free inputs: the SOC's TLPs, the host's requests (up to 8), `cpl_gen`'s Completions and MSIs, the DLL, any DLLP. SymbiYosys runs ABC bmc3 from reset:

| Task | Checks | Result |
|---|---|---|
| `order` | each SOC word leaves once and in order, or its whole request is dropped or parked; only the parked read goes out later; D2a for one request picked at will | ✅ no failure in 25 steps |
| `wait` | the Completion goes within 20 clocks once the writes queued before its request was taken have gone (DLL busy at most 2 clocks in a row) | ✅ no failure in 28 steps |
| `flow` | as `wait`, Bus Master Enable comes and goes: the head of the SOC's queue leaves within 10 clocks | ✅ no failure in 28 steps |
| `pass` | no NP header credit: the head leaves within 20 clocks, unless it is a read and another is parked | ✅ no failure in 28 steps |
| `gate` | the host grants 2 NP header credits, then one more now and then for a read that went; the SOC writes a read only while `fc_nph` is above 0, as `dma_tx`. `fc_nph` is exact, no read is written beyond the credits, and the head leaves within 20 clocks | ✅ no failure in 28 steps |
| `old` | `wait` on `tlp_tx` before the fix (2d63b41) | ❌ as it must: fails at step 28 |

The old trace: the SOC writes posted TLPs without pause, and `tlp_tx` holds the Completion while a posted TLP waits at the head, so it never goes. With the D2a check on, the old RTL also fails at step 9. A posted TLP is still being written when the request comes. It is not yet at the head, so the Completion passes it.

ABC pdr did not prove `order` or `wait` in an hour, so these are bounded checks.

```sh
bash formal/run-formal.sh [order|wait|flow|pass|gate|old [REV]] ...   # default: order wait flow pass gate
```

## Viewing the TL in WaveCrux

The top-level run, `make EP=rtl DUMP=1 run` in [5.sim](../../5.sim/README.md#viewing-the-ep-in-wavecrux), puts the WaveCrux Pro PCIe TLP decoder on both sides of the TL. Each instance takes both directions and pairs every completion with its request:

| Where | Signals | Decoder |
|---|---|---|
| `dll_if` | `tb.g_ep_rtl.dut.u_core.wavecrux.dll_*`, each DW in the byte order the TL reads | PCIe TLP |
| `m_axis_rx`, `s_axis_tx` of `tl_top` (`axis_if`) | `trn_*` | PCIe TLP |
| AXI-Stream of `trn_bridge` | `m_axis_rx_*`, `s_axis_tx_*`: the interface of AMD's 7 Series PCIe core (PG054), which `trn_bridge` builds on the TL's streams | Xilinx 7 Series preset |

The pictures come from an older run, with that time's DLL issues worked around (see 5.sim). We added the far-left column, each row's layer.

**Enumeration at `dll_if`.** The decoder learns the Type 0 header from the reads and names every register:

<img alt="WaveCrux Pro PCIe TLP decoder at dll_if: the configuration requests of the enumeration and their completions" src="./0.doc/wavecrux-tl-table.png" width=900 />

The host reads the IDs, class code (`0xFF000000`) and header type, then sizes the BARs (write 0xFFFFFFFF, read back). None of this reaches `m_axis_rx`: `cpl_gen` answers 11 PCLK after each request. Some values have changed since:

| | In the picture | Now |
|---|---|---|
| IDs | `0x00011234`: Device ID 0001, Vendor ID 1234 | 1397h:CC00h |
| BAR0 | `0xFFFFF000`, 4 KB of 32-bit memory | `0xFFFF0000`, 64 KB |
| BAR1 to BAR5 | 0 (the picture ends at BAR4) | BAR2 is in |

**Memory requests go on to the SOC.** The first MWr32 and MRd32 to BAR0 pass from `dll_if` to `m_axis_rx` in 7 PCLK. The MWr32 goes on to the AXI-Stream with `bar_hit` BAR0; the MRd32 only at 345 µs (below). The decoder flags the MRd32 red as a completion timeout: its CplD comes 264 µs later, past the decoder's default 50 µs:

<img alt="WaveCrux, the first MWr32 and MRd32 to BAR0, from the link to the AXI-Stream of the SOC" src="./0.doc/wavecrux-tl-mem.png" width=900 />

**Where the MRd32 waits.** `trn_bridge` takes both its beats at once, so it leaves the TL's queue and its credit goes back right away (a). It waits in `trn_bridge` with `m_axis_rx_tvalid` high until the SOC raises `tready` at 345.46 µs (b): the firmware is still clearing its PIO memory and has not yet released the MWr32. The CplD leaves the SOC 23.8 µs later (c):

<img alt="WaveCrux, the MRd32 waiting in trn_bridge for the SOC" src="./0.doc/wavecrux-tl-wait.png" width=900 />

The Pro decoders' table, filtered on BAR0 + 0x010, shows the MWr32 (tag 0x16), this MRd32 (0x17) and the last read there (0x1D) at `dll_if` (`PCIe TLP #1`), the TL's streams (`#2`) and the SOC's AXI-Stream. At the TL's streams this MRd32 takes 264.4 µs, the last read 24.4 µs. At the AXI-Stream both take 23.8 µs: the firmware alone (built without `-O` then; `-Os -flto` now). We moved the `bar_hit`, `latency` and `tag` columns next to the label:

<img alt="WaveCrux Pro PCIe TLP decoders, the requests to BAR0 + 0x010 and their completions at dll_if, the TL's streams and the SOC's AXI-Stream" src="../../0.doc/5.sim/wavecrux-ep-mrd-table.png" width=900 />

The Start column shows what the TL and `trn_bridge` add. In (the MWr32): 6 PCLK to `m_axis_rx`, 1 more to the SOC's AXI-Stream. Out (the CplD of tag 0x1D): 1 PCLK in `trn_bridge`, 7 in the TL's TX buffer, which takes a TLP whole before sending it. A host with a short completion timeout (the default range starts at 50 µs) could give up on the first read.

## References
- [PCI Express Base Specification Revision 2.1](../../0.doc/PCIE-base-spec.Rev2-1.pdf)
- [PCIe Primer by Simon Southwell](../../0.doc/pcie-primer.Simon-Southwell.pdf)
- [UG477, 7 Series FPGAs Integrated Block for PCI Express](../../0.doc/2.rtl/ug477_7Series_IntBlock_PCIe.pdf)
- [DLL - TL interface](../0.doc/260511-TL_DPLL-gatemate.pdf)
- [Data Link Layer](../4.dll/README.md)

--------------------
#### End of Document
