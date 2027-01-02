// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tl_pkg: every TLP header and sideband bit position, here only; the RTL
//   uses these types' members. Then the TL's own types, codes, header
//   decoder and receive queue depths.
//
//   A TLP on the 64-bit bus (as openPCIE's PCIE_2_1 AXI side, UG477 tables
//   2-9 / 2-10): header DW0 in [31:0], DW1 in [63:32], DW2 and DW3 in the
//   next beat. Header fields as in the Base Specification; reserved bits are
//   rsvd0, rsvd1, ... so each struct spans its full width.
//==========================================================================

package tl_pkg;

  import top_pkg::*;  // PLUS_DMA, DMA_TAGS, DMA_RD_BUF_DW, DMA_RD_MAX_DW: the receive queues' depth
  import dll_pkg::*;  // dl_state_e, dllp_type_e, fc_class_e
  import trn_pkg::*;  // TRN_DATA_W

  // ---- TLP header codes, named so a waveform viewer shows them --------------

  // Fmt[1:0]: [0] 4-DW header, [1] with data
  typedef enum logic [1:0] {
    TLP_FMT_3DW      = 2'd0,
    TLP_FMT_4DW      = 2'd1,
    TLP_FMT_3DW_DATA = 2'd2,
    TLP_FMT_4DW_DATA = 2'd3
  } tlp_fmt_e;

  // Type[4:0]
  typedef enum logic [4:0] {
    TLP_TYPE_MEM        = 5'd0,
    TLP_TYPE_MEM_LK     = 5'd1,
    TLP_TYPE_IO         = 5'd2,
    TLP_TYPE_CFG0       = 5'd4,
    TLP_TYPE_CFG1       = 5'd5,
    TLP_TYPE_CPL        = 5'd10,  // Completion (Cpl, CplD)
    TLP_TYPE_CPL_LK     = 5'd11,
    TLP_TYPE_FETCH_ADD  = 5'd12,
    TLP_TYPE_SWAP       = 5'd13,
    TLP_TYPE_CAS        = 5'd14,
    TLP_TYPE_MSG_RC     = 5'd16,  // Message, routed to the Root Complex
    TLP_TYPE_MSG_ADDR   = 5'd17,
    TLP_TYPE_MSG_ID     = 5'd18,
    TLP_TYPE_MSG_BCAST  = 5'd19,
    TLP_TYPE_MSG_LOCAL  = 5'd20,
    TLP_TYPE_MSG_GATHER = 5'd21
  } tlp_type_e;

  // Parts of Type[4:0] the decoder matches on
  localparam logic [3:0] TLP_TYPE_CFG = 4'd2;  // Type[4:1]: Configuration; Type[0]: 0 or 1
  localparam logic [1:0] TLP_TYPE_MSG = 2'd2;  // Type[4:3]: Message; Type[2:0]: routing

  // Message codes
  typedef enum logic [7:0] {
    MSG_UNLOCK         = 8'd0,
    MSG_PM_ASPM_NAK    = 8'd20,
    MSG_PM_PME         = 8'd24,
    MSG_PME_TURN_OFF   = 8'd25,
    MSG_PME_TO_ACK     = 8'd27,
    MSG_ERR_COR        = 8'd48,
    MSG_ERR_NONFATAL   = 8'd49,
    MSG_ERR_FATAL      = 8'd51,
    MSG_IGNORED_FIRST  = 8'd64,  // the Ignored Messages, up to MSG_IGNORED_LAST
    MSG_IGNORED_LAST   = 8'd72,
    MSG_SET_SLOT_POWER = 8'd80,
    MSG_VENDOR_TYPE1   = 8'd127
  } msg_code_e;

  // Message routing, Type[2:0]
  typedef enum logic [2:0] {
    MSG_ROUTE_TO_RC  = 3'd0,
    MSG_ROUTE_GATHER = 3'd5
  } msg_route_e;

  // Completion status
  typedef enum logic [2:0] {
    CPL_SC = 3'd0,  // successful
    CPL_UR = 3'd1,  // unsupported request
    CPL_CA = 3'd4   // completer abort
  } cpl_status_e;

  // ---- TLP header -----------------------------------------------------------

  // TLP sizes
  typedef logic [9:0] tlp_len_t;  // the Length field: payload DWs, 0 = 1024

  typedef logic [10:0] tlp_dw_cnt_t;  // payload DWs, 1 .. 1024

  typedef logic [11:0] tlp_dws_t;  // the whole TLP in DWs: header, payload, digest

  typedef logic [10:0] tlp_words_t;  // the whole TLP in 64-bit words

  typedef logic [7:0] tlp_tag_t;  // the Tag: tells a requester's requests apart (2.2.6.2)

  // DW0, common to all TLPs
  typedef struct packed {
    logic       rsvd0;     // [31]
    tlp_fmt_e   fmt;       // [30:29]
    tlp_type_e  tlp_type;  // [28:24]
    logic       rsvd1;     // [23]
    logic [2:0] tc;        // [22:20] traffic class
    logic [3:0] rsvd2;     // [19:16]
    logic       td;        // [15]   TLP digest (ECRC) present
    logic       ep;        // [14]   poisoned
    logic [1:0] attr;      // [13:12]
    logic [1:0] rsvd3;     // [11:10]
    tlp_len_t   length;    // [9:0]  payload length in DW, 0 = 1024
  } dw0_t;

  // A PCIe function: Requester ID, Completer ID, the Core ID
  typedef struct packed {
    logic [7:0] bus;     // [15:8]
    logic [4:0] device;  // [7:3]
    logic [2:0] func;    // [2:0]
  } pcie_id_t;

  // Completion DW1
  typedef struct packed {
    pcie_id_t    completer_id;  // [31:16]
    cpl_status_e cpl_status;    // [15:13]
    logic        bcm;           // [12]
    logic [11:0] byte_count;    // [11:0]
  } dw1_cpl_t;

  // Completion DW2
  typedef struct packed {
    pcie_id_t   requester_id;  // [31:16]
    tlp_tag_t   tag;           // [15:8]
    logic       rsvd0;         // [7]
    logic [6:0] lower_addr;    // [6:0]
  } dw2_cpl_t;

  // Configuration request DW2
  typedef struct packed {
    pcie_id_t   id;       // [31:16] the target function
    logic [3:0] rsvd0;    // [15:12]
    logic [3:0] ext_reg;  // [11:8]
    logic [5:0] reg_num;  // [7:2]
    logic [1:0] rsvd1;    // [1:0]
  } dw2_cfg_t;

  typedef struct packed {
    pcie_id_t   requester_id;  // [31:16]
    tlp_tag_t   tag;           // [15:8]
    logic [3:0] last_be;       // [7:4]
    logic [3:0] first_be;      // [3:0]
  } dw1_req_t;

  typedef struct packed {
    pcie_id_t  requester_id;  // [31:16]
    tlp_tag_t  tag;           // [15:8]
    msg_code_e msg_code;      // [7:0]
  } dw1_msg_t;

  typedef struct packed {
    logic [29:0] addr;   // [31:2]
    logic [1:0]  rsvd0;  // [1:0]
  } dw_addr_lo_t;

  // Header words whose layout depends on the TLP kind. The low address word
  // (Address[31:2]) is DW2 in a 3DW header, DW3 in a 4DW one, where DW2 holds
  // Address[63:32]
  typedef union packed {
    dw1_req_t req;  // [31:0] requests
    dw1_cpl_t cpl;  // [31:0] completions
    dw1_msg_t msg;  // [31:0] messages
  } dw1_t;

  typedef union packed {
    dw2_cpl_t    cpl;      // [31:0] completions
    dw2_cfg_t    cfg;      // [31:0] configuration requests
    dw_addr_lo_t addr_lo;  // [31:0] memory and IO requests, 3DW header
    logic [31:0] addr_hi;  // [31:0] memory requests, 4DW header: Address[63:32]
  } dw2_t;

  typedef union packed {
    dw_addr_lo_t addr_lo;  // [31:0] memory requests, 4DW header
    logic [31:0] data;     // [31:0] 3DW header with data: the first payload DW
  } dw3_t;

  // First beat of a TLP on the 64-bit bus
  typedef struct packed {
    dw1_t dw1;  // [63:32]
    dw0_t dw0;  // [31:0]
  } hdr_dw01_t;

  typedef struct packed {
    dw3_t dw3;  // [63:32]
    dw2_t dw2;  // [31:0]
  } hdr_dw23_t;

  typedef logic [3:0][7:0] dw_bytes_t;

  function automatic logic [31:0] dw_byte_swap(input dw_bytes_t dw);
    return {dw[0], dw[1], dw[2], dw[3]};
  endfunction

  // the DLL <-> TL byte order of a word: byte 0 of each DW in [31:24]
  function automatic logic [TRN_DATA_W-1:0] wire_byte_swap(
      input dw_bytes_t [TRN_DATA_W/32-1:0] beat
  );
    logic [TRN_DATA_W/32-1:0][31:0] swapped;
    for (int i = 0; i < TRN_DATA_W / 32; i++) begin
      swapped[i] = dw_byte_swap(beat[i]);
    end
    return swapped;
  endfunction

  typedef enum logic [3:0] {
    K_MRD     = 4'd0,
    K_MRDLK   = 4'd1,
    K_MWR     = 4'd2,
    K_IORD    = 4'd3,
    K_IOWR    = 4'd4,
    K_CFGRD0  = 4'd5,
    K_CFGWR0  = 4'd6,
    K_CFGRD1  = 4'd7,
    K_CFGWR1  = 4'd8,
    K_MSG     = 4'd9,
    K_MSGD    = 4'd10,
    K_CPL     = 4'd11,
    K_CPLD    = 4'd12,
    K_ATOMIC  = 4'd13,
    K_UNKNOWN = 4'd15
  } tlp_kind_e;

  function automatic logic [2:0] tlp_fmt(input dw0_t hdr_dw0);
    return {hdr_dw0.rsvd0, hdr_dw0.fmt};
  endfunction

  function automatic tlp_kind_e tlp_kind(input dw0_t hdr_dw0);
    tlp_kind_e       kind;
    logic      [2:0] fmt;
    fmt  = tlp_fmt(hdr_dw0);
    kind = K_UNKNOWN;
    if (hdr_dw0.tlp_type[4:3] == TLP_TYPE_MSG && hdr_dw0.tlp_type[2:0] <= 3'b101) begin
      if (fmt == {1'b0, TLP_FMT_4DW}) begin
        kind = K_MSG;
      end
      else if (fmt == {1'b0, TLP_FMT_4DW_DATA}) begin
        kind = K_MSGD;
      end
    end
    unique0 case ({
      fmt, hdr_dw0.tlp_type
    })
      {1'b0, TLP_FMT_3DW, TLP_TYPE_MEM}, {1'b0, TLP_FMT_4DW, TLP_TYPE_MEM} : kind = K_MRD;
      {1'b0, TLP_FMT_3DW, TLP_TYPE_MEM_LK}, {1'b0, TLP_FMT_4DW, TLP_TYPE_MEM_LK} : kind = K_MRDLK;
      {1'b0, TLP_FMT_3DW_DATA, TLP_TYPE_MEM}, {1'b0, TLP_FMT_4DW_DATA, TLP_TYPE_MEM} : kind = K_MWR;
      {1'b0, TLP_FMT_3DW, TLP_TYPE_IO} : kind = K_IORD;
      {1'b0, TLP_FMT_3DW_DATA, TLP_TYPE_IO} : kind = K_IOWR;
      {1'b0, TLP_FMT_3DW, TLP_TYPE_CFG, 1'b0} : kind = K_CFGRD0;
      {1'b0, TLP_FMT_3DW_DATA, TLP_TYPE_CFG, 1'b0} : kind = K_CFGWR0;
      {1'b0, TLP_FMT_3DW, TLP_TYPE_CFG, 1'b1} : kind = K_CFGRD1;
      {1'b0, TLP_FMT_3DW_DATA, TLP_TYPE_CFG, 1'b1} : kind = K_CFGWR1;
      {1'b0, TLP_FMT_3DW, TLP_TYPE_CPL}, {1'b0, TLP_FMT_3DW, TLP_TYPE_CPL_LK} : kind = K_CPL;
      {
        1'b0, TLP_FMT_3DW_DATA, TLP_TYPE_CPL
      }, {
        1'b0, TLP_FMT_3DW_DATA, TLP_TYPE_CPL_LK
      } :
      kind = K_CPLD;
      {
        1'b0, TLP_FMT_3DW_DATA, TLP_TYPE_FETCH_ADD
      }, {
        1'b0, TLP_FMT_4DW_DATA, TLP_TYPE_FETCH_ADD
      }, {
        1'b0, TLP_FMT_3DW_DATA, TLP_TYPE_SWAP
      }, {
        1'b0, TLP_FMT_4DW_DATA, TLP_TYPE_SWAP
      }, {
        1'b0, TLP_FMT_3DW_DATA, TLP_TYPE_CAS
      }, {
        1'b0, TLP_FMT_4DW_DATA, TLP_TYPE_CAS
      } :
      kind = K_ATOMIC;
    endcase
    return kind;
  endfunction

  // A TLP's credit class. K_UNKNOWN is FC_P by choice, and never counts:
  // tlp_rx drops it as Malformed with no credit taken (known), so its class
  // only picks the queue it passes through. tlp_tx sends one of the user's
  // under posted credits.
  function automatic fc_class_e tlp_class(input tlp_kind_e kind);
    fc_class_e fc_class;
    fc_class = FC_NP;
    if (kind == K_CPL || kind == K_CPLD) begin
      fc_class = FC_CPL;
    end
    else if (kind == K_MWR || kind == K_MSG || kind == K_MSGD || kind == K_UNKNOWN) begin
      fc_class = FC_P;
    end
    return fc_class;
  endfunction

  function automatic logic tlp_has_data(input dw0_t hdr_dw0);
    return hdr_dw0.fmt[1];
  endfunction

  function automatic logic tlp_4dw(input dw0_t hdr_dw0);
    return hdr_dw0.fmt[0];
  endfunction

  function automatic tlp_dw_cnt_t tlp_length_dw(input dw0_t hdr_dw0);
    return (hdr_dw0.length == 10'd0) ? 11'd1024 : {1'b0, hdr_dw0.length};
  endfunction

  function automatic fc_data_t tlp_data_credits(input dw0_t hdr_dw0);
    return tlp_has_data(hdr_dw0) ? ({1'b0, tlp_length_dw(hdr_dw0)} + 12'd3) >> 2 : 12'd0;
  endfunction

  // header and payload DWs: the TLP without its digest
  function automatic tlp_dws_t tlp_body_dw(input dw0_t hdr_dw0);
    return (tlp_4dw(hdr_dw0) ? 12'd4 : 12'd3)
         + (tlp_has_data(hdr_dw0) ? {1'b0, tlp_length_dw(hdr_dw0)} : 12'd0);
  endfunction

  // the whole TLP: header, payload and digest
  function automatic tlp_dws_t tlp_total_dw(input dw0_t hdr_dw0);
    return tlp_body_dw(hdr_dw0) + {11'd0, hdr_dw0.td};
  endfunction

  function automatic tlp_words_t tlp_words(input dw0_t hdr_dw0);
    return 11'((tlp_total_dw(hdr_dw0) + 12'd1) >> 1);
  endfunction

  function automatic logic tlp_last_half(input dw0_t hdr_dw0);
    return tlp_total_dw(hdr_dw0) % 12'd2 == 12'd1;
  endfunction

  // ---- The TL's inner TLP streams: axis_if, a 64-bit word a beat ----------------
  // tlast ends a TLP. tkeep is TLP_KEEP_ALL (dll_pkg): a TLP's flags ride
  // in tuser, the structs here and tl_txq_user_t (below).

  // tuser of a received TLP to the user (tlp_rx_dispatch), on all its beats
  typedef struct packed {
    pio_hit_t hit;      // [2]   MWr/MRd to BAR2 [0], BAR1 [1] ([3:2] with PLUS_BAR1_PIO)
    logic     cpl;      // [1]   a Completion
    logic     dma_csr;  // [0]   a 3-DW MWr or MRd to BAR0 0x8000-0xFFFF (PLUS_DMA)
  } tl_app_user_t;

  // tuser of cpl_gen's TLPs to tlp_tx. half to data_credits are the TLP's:
  // tlp_tx takes them at its first beat. first stays a flag: the arbiter's
  // verdict, a clock late, reads it inside a TLP too.
  typedef struct packed {
    logic      first;         // [15]
    logic      half;          // [14]   the last word has one DW
    fc_class_e fc_class;      // [13:12]
    fc_data_t  data_credits;  // [11:0]
  } tl_src_user_t;

  // What is to be done with a received TLP
  typedef enum logic [2:0] {
    A_APP     = 3'd0,  // to the user
    A_CFG_RD  = 3'd1,
    A_CFG_WR  = 3'd2,
    A_UR_CPL  = 3'd3,  // an Unsupported Request, with a Completion that says so
    A_UR_DROP = 3'd4,  // ... a posted one
    A_DROP    = 3'd5,
    A_PME     = 3'd6,  // PME_Turn_Off: PME_TO_Ack
    A_SSPL    = 3'd7   // Set_Slot_Power_Limit
  } tl_act_e;

  function automatic tl_act_e tlp_action(input tlp_kind_e kind, input logic poisoned,
                                         input logic hit,  // the address is in a BAR
                                         input logic func0,
                                         input logic      [7:0] code       // a Message's
  );
    tl_act_e act;
    act = A_UR_CPL;  // if/else: Icarus takes no ?: of enum values (#18)
    unique case (kind)
      K_MRD: begin
        if (hit) begin
          act = A_APP;
        end
      end
      // A poisoned MWr to a BAR (memory, no control registers): dropped, a
      // Poisoned TLP Received (2.7.2.2); Non-Fatal, not Advisory, as the data
      // is lost (6.2.3.2.4.3); not an Unsupported Request
      K_MWR: begin
        if (!hit) begin
          act = A_UR_DROP;
        end
        else if (poisoned) begin
          act = A_DROP;
        end
        else begin
          act = A_APP;
        end
      end
      K_CFGRD0: begin
        if (func0) begin
          act = A_CFG_RD;
        end
      end
      K_CFGWR0: begin
        if (func0 && !poisoned) begin
          act = A_CFG_WR;
        end
      end
      K_CPL, K_CPLD: act = A_APP;
      K_MSG, K_MSGD: begin
        act = A_UR_DROP;
        if (code == MSG_VENDOR_TYPE1 || code == MSG_UNLOCK || code == MSG_PM_ASPM_NAK ||
            (code >= MSG_IGNORED_FIRST && code <= MSG_IGNORED_LAST)) begin
          act = A_DROP;
        end
        else if (kind == K_MSG && code == MSG_PME_TURN_OFF) begin
          act = A_PME;
        end
        else if (kind == K_MSGD && code == MSG_SET_SLOT_POWER && !poisoned) begin
          act = A_SSPL;
        end
      end
      default:       act = A_UR_CPL;  // MRdLk, IO, CfgRd1/CfgWr1, AtomicOp, unknown
    endcase
    return act;
  endfunction

  // Bytes off before the first, and after the last one that is on
  function automatic logic [1:0] be_first_on(input logic [2:0] be);
    return be[0] ? 2'd0 : be[1] ? 2'd1 : be[2] ? 2'd2 : 2'd3;
  endfunction

  function automatic logic [1:0] be_last_on(input logic [3:1] be);
    return be[3] ? 2'd0 : be[2] ? 2'd1 : be[1] ? 2'd2 : 2'd3;
  endfunction

  // a TLP's data credits in the receive queues: at most PCIE_MPS_BYTES / 16
  typedef logic [$clog2(PCIE_MPS_BYTES / 16 + 1)-1:0] tl_rxq_cred_t;

  // A word in the receive queues; a block RAM's has 80 bits. All but last and
  // data is the TLP's, in its first word. Bits at MPS 256 without
  // PLUS_BAR1_PIO; each of PLUS_BAR1_PIO and PLUS_MPS512B adds one
  typedef struct packed {
    logic                  last;     // [75]
    tl_act_e               act;      // [74:72]
    pio_hit_t              hit;      // [71]   it is for BAR2 ([0]) or BAR1 ([1])
    logic                  dma_csr;  // [70]   it is for LitePCIe's registers (8.dma)
    logic                  is_cpl;   // [69]   a Completion: infinite credits
    tl_rxq_cred_t          credits;  // [68:64] data credits
    logic [TRN_DATA_W-1:0] data;     // [63:0]
  } tl_rxq_t;

  // ... and in the transmit queue: the beat of its stream to tlp_tx (tuser,
  // tlast, tdata). dma to credits is the TLP's, in its first word
  typedef struct packed {
    logic       dma;       // [14]   the DMA's (core_tx_user_t): whose a drop is
    fc_class_e  fc_class;  // [13:12]
    logic       req;       // [11]   a request: it waits for Bus Master Enable
    logic       half;      // [10]   its last word has one DW
    logic [8:0] credits;   // [9:1]  data credits, at most 256
    logic       first;     // [0]
  } tl_txq_user_t;

  typedef struct packed {
    tl_txq_user_t          user;  // [79:65]
    logic                  last;  // [64]
    logic [TRN_DATA_W-1:0] data;  // [63:0]
  } tl_txq_t;

  // a count of TLPs in the transmit queue: each has a word at least
  typedef logic [TRN_TX_ADDR_W-1:0] p_cnt_t;

  // The user's posted TLPs by source: whose a drop at Bus Master Enable 0
  // is (cfg_if wr_drop). The DMA's are the Writer's MemWr.
  typedef struct packed {
    logic dma;  // [1]   the DMA's (dma_tx)
    logic soc;  // [0]   the rest: the SOC, msi_doorbell, a hw_pio
  } tx_src_t;

  // Who asks for the MSI on cfg_if int_req (cpl_gen), by the data it reports
  typedef struct packed {
    logic rd;          // [3]   the DMA Reader: no posted data of its own
    logic wr;          // [2]   the DMA Writer: after its MemWr (tx_src_t dma)
    logic wr_restart;  // [1]   a pulse: the Writer stopped or started, no request
    logic soc;         // [0]   the SOC or msi_doorbell (tx_src_t soc)
  } msi_src_t;

  typedef struct packed {
    logic      valid;     // [14]
    fc_class_e fc_class;  // [13:12]
    fc_data_t  data;      // [11:0]
  } fc_rel_t;

  typedef struct packed {
    fc_cred_t limit;     // [42:23]
    fc_cred_t consumed;  // [22:3]
    logic     inf_hdr;   // [2]
    logic     inf_data;  // [1]
    logic     init;      // [0]
  } fc_tx_t;

  typedef struct packed {
    logic        is_msg;        // [96]
    logic        with_data;     // [95]
    logic        locked;        // [94]
    logic [2:0]  tc;            // [93:91]
    logic [1:0]  attr;          // [90:89]
    pcie_id_t    requester_id;  // [88:73]
    tlp_tag_t    tag;           // [72:65]
    cpl_status_e status;        // [64:62]
    logic [11:0] byte_count;    // [61:50]
    logic [6:0]  lower_addr;    // [49:43]
    logic [31:0] data;          // [42:11]
    msg_code_e   msg_code;      // [10:3]
    msg_route_e  msg_route;     // [2:0]
  } tl_cpl_t;

  // Configuration Space registers, by DW number (byte offset / 4)
  typedef enum logic [9:0] {
    R_ID        = 10'h000,
    R_CMD       = 10'h001,
    R_CLASS     = 10'h002,
    R_MISC      = 10'h003,
    R_BAR0      = 10'h004,
    R_BAR1      = 10'h005,
    R_BAR2      = 10'h006,
    R_BAR3      = 10'h007,  // BAR2's upper DW, with BAR2_PF
    R_SUBSYS    = 10'h00B,
    R_CAP_PTR   = 10'h00D,
    R_INT       = 10'h00F,
    R_PM_CAP    = 10'h010,
    R_PM_CSR    = 10'h011,
    R_PCIE_CAP  = 10'h014,
    R_DEV_CAP   = 10'h015,
    R_DEV_CTL   = 10'h016,
    R_LNK_CAP   = 10'h017,
    R_LNK_CTL   = 10'h018,
    R_DEV_CAP2  = 10'h01D,
    R_DEV_CTL2  = 10'h01E,
    R_LNK_CTL2  = 10'h020,
    R_MSI_CTL   = 10'h024,  // MSI capability, 90h: ID, next, Message Control
    R_MSI_ADDR  = 10'h025,  // Message Address [31:2]
    R_MSI_UADDR = 10'h026,  // Message Upper Address
    R_MSI_DATA  = 10'h027,  // Message Data [15:0]
    R_VSC       = 10'h028,  // Vendor-Specific Capability, A0h: the link counters
    R_CNT0      = 10'h029,  // ... A4h to ACh: the counters, two a DW, link_cnt_t
    R_CNT1      = 10'h02A,
    R_CNT2      = 10'h02B,
    R_INJ_CTL   = 10'h02C,  // error injection (PLUS_ERR_INJ, revision 5), B0h: its control word
    R_INJ_CNT   = 10'h02D,  // ... B4h: the TLPs corrupted, read-only
    // AER, the Advanced Error Reporting Extended Capability at 100h (7.10)
    R_AER       = 10'h040,  // 100h: its header
    R_AER_UE    = 10'h041,  // 104h: Uncorrectable Error Status
    R_AER_UE_M  = 10'h042,  // 108h: ... Mask
    R_AER_UE_S  = 10'h043,  // 10Ch: ... Severity
    R_AER_CE    = 10'h044,  // 110h: Correctable Error Status
    R_AER_CE_M  = 10'h045,  // 114h: ... Mask
    R_AER_CTL   = 10'h046   // 118h: Capabilities and Control. 11Ch-128h: Header Log, 0
  } cfg_reg_e;

  // Max_Payload_Size, Max_Read_Request_Size (PCIe 2.1 7.8.3, 7.8.4); 6, 7 reserved
  typedef enum logic [2:0] {
    SZ_128B  = 3'd0,
    SZ_256B  = 3'd1,
    SZ_512B  = 3'd2,
    SZ_1024B = 3'd3,
    SZ_2048B = 3'd4,
    SZ_4096B = 3'd5
  } pcie_size_e;

  // a size in bytes; 6 and 7 (reserved) as 4096
  function automatic logic [12:0] pcie_size_bytes(input pcie_size_e sz);
    return (sz > SZ_4096B) ? 13'd4096 : 13'd128 << sz;
  endfunction

  // Max_Payload_Size Supported (DevCap): PCIE_MPS_BYTES, 128 to 512. Enum
  // members, not a cast (iverilog#2288)
  localparam pcie_size_e PCIE_MPS_SZ = (PCIE_MPS_BYTES == 512) ? SZ_512B :
                                       (PCIE_MPS_BYTES == 256) ? SZ_256B : SZ_128B;

  // The host's Max_Payload_Size, at most ours. The config space caps it too
  // (dev_ctl_use); this keeps a block safe on its own. if, not ?: (iverilog#1048)
  function automatic pcie_size_e pcie_mps_cap(input pcie_size_e max_payload);
    if (max_payload > PCIE_MPS_SZ) begin
      return PCIE_MPS_SZ;
    end
    return max_payload;
  endfunction

  // ... for the DLL's REPLAY_TIMER
  function automatic dll_mps_e pcie_mps_dll(input pcie_size_e max_payload);
    dll_mps_e mps;
    if ((max_payload == SZ_128B) || (PCIE_MPS_SZ == SZ_128B)) begin
      mps = DLL_MPS_128;
    end
    else if ((max_payload == SZ_256B) || (PCIE_MPS_SZ == SZ_256B)) begin
      mps = DLL_MPS_256;
    end
    else begin
      mps = DLL_MPS_512;
    end
    return mps;
  endfunction

  typedef struct packed {
    logic        write;   // [46]
    cfg_reg_e    regnum;  // [45:36]
    logic [3:0]  be;      // [35:32]
    logic [31:0] wdata;   // [31:0]
  } tl_cfg_acc_t;

  // PMCSR PowerState (PCI PM 1.2)
  typedef enum logic [1:0] {
    PM_D0    = 2'd0,
    PM_D1    = 2'd1,
    PM_D2    = 2'd2,
    PM_D3HOT = 2'd3
  } pm_dstate_e;

  // Capability IDs
  typedef enum logic [7:0] {
    CAP_ID_PM   = 8'h01,
    CAP_ID_MSI  = 8'h05,
    CAP_ID_VSC  = 8'h09,
    CAP_ID_PCIE = 8'h10
  } cap_id_e;

  // Link speed: Max Link Speed, Current Link Speed, Target Link Speed
  typedef enum logic [3:0] {
    SPEED_2G5 = 4'd1,
    SPEED_5G  = 4'd2
  } link_speed_e;

  // Link width: Maximum Link Width, Negotiated Link Width
  typedef enum logic [5:0] {
    WIDTH_X1 = 6'd1,
    WIDTH_X4 = 6'd4
  } link_width_e;

  // ASPM Support, ASPM Control
  typedef enum logic [1:0] {
    ASPM_NONE   = 2'd0,
    ASPM_L0S    = 2'd1,
    ASPM_L1     = 2'd2,
    ASPM_L0S_L1 = 2'd3
  } aspm_e;

  // a Type 0 configuration write's target: our ID, to capture
  typedef struct packed {
    logic     capture;  // [16]
    pcie_id_t target;   // [15:0]
  } tl_id_t;

  typedef struct packed {
    logic       capture;  // [10]
    logic [1:0] scale;    // [9:8]
    logic [7:0] value;    // [7:0]
  } tl_sspl_t;

  typedef struct packed {
    logic ur_np;       // [5]   a non-posted UR, answered with a UR Completion: Advisory
    logic ur;          // [4]   a posted UR, dropped
    logic poison_mwr;  // [3]   a poisoned MWr to a BAR dropped: Non-Fatal Poisoned TLP Received
    logic malformed;   // [2]
    logic overflow;    // [1]
    logic poisoned;    // [0]
  } tl_err_t;

  // A requester's (the DMA's) failed reads, a pulse each
  typedef struct packed {
    logic unexpected;  // [4]   an Unexpected Completion: it fits no request, dropped
    logic timeout;     // [3]   Completion Timeout (2.8)
    logic ur;          // [2]   a Completion with Unsupported Request status
    logic ca;          // [1]   ... with Completer Abort
    logic poisoned;    // [0]   a poisoned CplD
  } cpl_err_t;

  // AER: the Uncorrectable Error registers, bit for bit (7.10.2). Status,
  // Mask and Severity share it. We detect 7 of these; the rest read 0.
  typedef struct packed {
    logic [5:0] rsvd26;          // [31:26]
    logic       prefix_blocked;  // [25]   TLP Prefix Blocked
    logic       atomic_blocked;  // [24]   AtomicOp Egress Blocked
    logic       mc_blocked;      // [23]   MC Blocked TLP
    logic       internal;        // [22]   Uncorrectable Internal Error
    logic       acs;             // [21]   ACS Violation
    logic       ur;              // [20]   Unsupported Request
    logic       ecrc;            // [19]   ECRC Error
    logic       malformed;       // [18]   Malformed TLP
    logic       overflow;        // [17]   Receiver Overflow
    logic       unexp_cpl;       // [16]   Unexpected Completion
    logic       ca;              // [15]   Completer Abort
    logic       cpl_timeout;     // [14]   Completion Timeout
    logic       fc_protocol;     // [13]   Flow Control Protocol Error
    logic       poisoned;        // [12]   Poisoned TLP
    logic [5:0] rsvd6;           // [11:6]
    logic       surprise_down;   // [5]
    logic       dl_protocol;     // [4]    Data Link Protocol Error
    logic [3:0] rsvd0;           // [3:0]
  } aer_ue_t;

  // ... and the Correctable Error registers (7.10.5)
  typedef struct packed {
    logic [15:0] rsvd16;           // [31:16]
    logic        hdr_overflow;     // [15]   Header Log Overflow
    logic        internal;         // [14]   Corrected Internal Error
    logic        advisory;         // [13]   Advisory Non-Fatal Error
    logic        replay_timeout;   // [12]   Replay Timer Timeout
    logic [2:0]  rsvd9;            // [11:9]
    logic        replay_rollover;  // [8]    REPLAY_NUM Rollover
    logic        bad_dllp;         // [7]
    logic        bad_tlp;          // [6]
    logic [4:0]  rsvd1;            // [5:1]
    logic        receiver;         // [0]    Receiver Error
  } aer_ce_t;

  // MSI, from its capability (6.1.4, 7.7): what an interrupt sends
  typedef struct packed {
    logic        enable;  // [78]   MSI Enable
    logic [31:0] uaddr;   // [77:46] Message Upper Address; 0: a 3DW MWr
    logic [29:0] addr;    // [45:16] Message Address [31:2]
    logic [15:0] data;    // [15:0] Message Data
  } tl_msi_t;

  typedef struct packed {
    logic [4:0] rsvd0;            // [15:11]
    logic       int_disable;      // [10]
    logic       fast_b2b;         // [9]
    logic       serr_en;          // [8]
    logic       idsel_stepping;   // [7]
    logic       parity_err_resp;  // [6]
    logic       vga_snoop;        // [5]
    logic       mwi_en;           // [4]
    logic       special_cycles;   // [3]
    logic       bus_master;       // [2]
    logic       mem_space;        // [1]
    logic       io_space;         // [0]
  } command_t;

  typedef struct packed {
    logic       detected_parity_err;     // [15]
    logic       signaled_sys_err;        // [14]
    logic       rcvd_master_abort;       // [13]
    logic       rcvd_target_abort;       // [12]
    logic       signaled_target_abort;   // [11]
    logic [1:0] devsel_timing;           // [10:9]
    logic       master_data_parity_err;  // [8]
    logic       fast_b2b_capable;        // [7]
    logic       rsvd0;                   // [6]
    logic       capable_66mhz;           // [5]
    logic       cap_list;                // [4]
    logic       int_status;              // [3]
    logic [2:0] rsvd1;                   // [2:0]
  } status_t;

  typedef struct packed {
    status_t  status;   // [31:16]
    command_t command;  // [15:0]
  } cfg_cmd_dw_t;

  typedef struct packed {
    logic       pme_status;     // [15]
    logic [1:0] data_scale;     // [14:13]
    logic [3:0] data_select;    // [12:9]
    logic       pme_en;         // [8]
    logic [3:0] rsvd0;          // [7:4]
    logic       no_soft_reset;  // [3]
    logic       rsvd1;          // [2]
    pm_dstate_e power_state;    // [1:0]
  } pm_csr_t;

  typedef struct packed {
    logic [15:0] bse_data;  // [31:16]
    pm_csr_t     csr;       // [15:0]
  } cfg_pm_dw_t;

  typedef struct packed {
    logic [2:0] rsvd0;             // [31:29]
    logic       flr_capable;       // [28]
    logic [1:0] slot_power_scale;  // [27:26]
    logic [7:0] slot_power_value;  // [25:18]
    logic [1:0] rsvd1;             // [17:16]
    logic       role_based_err;    // [15]
    logic [2:0] rsvd2;             // [14:12]
    logic [2:0] l1_accept_lat;     // [11:9]
    logic [2:0] l0s_accept_lat;    // [8:6]
    logic       ext_tag;           // [5]
    logic [1:0] phantom_func;      // [4:3]
    pcie_size_e max_payload;       // [2:0]
  } dev_cap_t;

  typedef struct packed {
    logic       initiate_flr;        // [15]
    pcie_size_e max_read_req;        // [14:12]
    logic       no_snoop_en;         // [11]
    logic       aux_power_en;        // [10]
    logic       phantom_func_en;     // [9]
    logic       ext_tag_en;          // [8]
    pcie_size_e max_payload;         // [7:5]
    logic       relaxed_ord_en;      // [4]
    logic       ur_report_en;        // [3]
    logic       fatal_report_en;     // [2]
    logic       nonfatal_report_en;  // [1]
    logic       corr_report_en;      // [0]
  } dev_ctl_t;

  // Device Control 2 (7.8.16): only Completion Timeout Disable is ours
  typedef struct packed {
    logic [10:0] rsvd;         // [15:5]
    logic        cto_dis;      // [4]    Completion Timeout Disable (PLUS_DMA)
    logic [3:0]  cpl_timeout;  // [3:0]  Completion Timeout Value: 0, the default range
  } dev_ctl2_t;

  // MSI capability (6.8.1): its first DW, the address and the data
  typedef struct packed {
    logic [8:0]  rsvd;    // [31:23] [23] 64 bit Address Capable reads 1 (config_space)
    logic [2:0]  mme;     // [22:20] Multiple Message Enable
    logic [2:0]  mmc;     // [19:17] Multiple Message Capable: 0, one vector
    logic        enable;  // [16]   MSI Enable
    logic [15:0] head;    // [15:0] next pointer, capability ID: constants, read as such
  } msi_ctl_t;

  typedef struct packed {
    logic [29:0] addr;  // [31:2]
    logic [1:0]  rsvd;  // [1:0]
  } msi_addr_t;

  typedef struct packed {
    logic [15:0] rsvd;  // [31:16]
    logic [15:0] data;  // [15:0]
  } msi_data_t;

  // an error a severity: the Messages to send (2.2.8.3), config_space to
  // cpl_gen, a pulse each; or the Device Status bits to set (aer_cap)
  typedef struct packed {
    logic fatal;     // [2]   ERR_FATAL
    logic nonfatal;  // [1]   ERR_NONFATAL
    logic cor;       // [0]   ERR_COR
  } err_msg_t;

  typedef struct packed {
    logic [9:0] rsvd0;              // [15:6]
    logic       trans_pending;      // [5]
    logic       aux_power;          // [4]
    logic       ur_detected;        // [3]
    logic       fatal_detected;     // [2]
    logic       nonfatal_detected;  // [1]
    logic       corr_detected;      // [0]
  } dev_sta_t;

  typedef struct packed {
    dev_sta_t status;   // [31:16]
    dev_ctl_t control;  // [15:0]
  } cfg_dev_dw_t;

  // What the configuration space tells the rest of the core
  typedef struct packed {
    logic        ext_synch;          // [178]   Link Control: Extended Synch, to the LTSSM
    pcie_id_t    id;                 // [177:162] our ID: the bus and device captured, function 0
    logic        memory_enable;      // [161]
    logic        bus_master_enable;  // [160]
    logic [31:0] bar0_base;          // [159:128]
    logic [31:0] bar1_base;          // [127:96] 0 without PLUS_BAR1_PIO
    logic [31:0] bar2_ubase;         // [95:64] BAR2's Address[63:32] (BAR3); 0 without BAR2_PF
    logic [31:0] bar2_base;          // [63:32] 0 without PLUS_BAR2_BURSTPIO
    command_t    command;            // [31:16] Command register (UG477 cfg_command)
    dev_ctl_t    dev_control;        // [15:0]  Device Control (UG477 cfg_dcommand): MPS, MRRS
  } tl_cfg_t;

  // The link counters (link_counters), as the host reads them: 16 bits
  // each, two to a DW from A4h
  typedef struct packed {
    logic [15:0] rsvd;            // [95:80] ACh [31:16], reads 0
    logic [15:0] link_down;       // [79:64] ACh [15:0]
    logic [15:0] replay_timeout;  // [63:48] A8h [31:16]
    logic [15:0] recovery;        // [47:32] A8h [15:0]
    logic [15:0] nak_rcvd;        // [31:16] A4h [31:16]
    logic [15:0] code_err;        // [15:0] A4h [15:0]
  } link_cnt_t;

  localparam int LINK_CNT_N = 5;  // the counters, a clear bit each: [0] code_err

  typedef struct packed {
    logic [7:0]  port_number;            // [31:24]
    logic [1:0]  rsvd0;                  // [23:22]
    logic        bw_notify_cap;          // [21]
    logic        dll_active_report_cap;  // [20]
    logic        surprise_down_cap;      // [19]
    logic        clock_pm;               // [18]
    logic [2:0]  l1_exit_lat;            // [17:15]
    logic [2:0]  l0s_exit_lat;           // [14:12]
    aspm_e       aspm_support;           // [11:10]
    link_width_e max_width;              // [9:4]
    link_speed_e max_speed;              // [3:0]
  } lnk_cap_t;

  typedef struct packed {
    logic [6:0] rsvd0;         // [15:9]
    logic       clock_pm_en;   // [8]
    logic       ext_synch;     // [7]
    logic       common_clock;  // [6]
    logic       retrain;       // [5]
    logic       link_disable;  // [4]
    logic       rcb;           // [3]
    logic       rsvd1;         // [2]
    aspm_e      aspm_ctl;      // [1:0]
  } lnk_ctl_t;

  typedef struct packed {
    logic [1:0]  rsvd0;       // [15:14]
    logic        dll_active;  // [13]
    logic        slot_clock;  // [12]
    logic        training;    // [11]
    logic        rsvd1;       // [10]
    link_width_e width;       // [9:4]
    link_speed_e speed;       // [3:0]
  } lnk_sta_t;

  typedef struct packed {
    lnk_sta_t status;   // [31:16]
    lnk_ctl_t control;  // [15:0]
  } cfg_lnk_dw_t;

  typedef struct packed {
    logic [2:0]  rsvd0;                 // [15:13]
    logic        compliance_deemph;     // [12]
    logic        compliance_sos;        // [11]
    logic        enter_mod_compliance;  // [10]
    logic [2:0]  tx_margin;             // [9:7]
    logic        sel_deemph;            // [6]
    logic        hw_auto_speed_dis;     // [5]
    logic        enter_compliance;      // [4]
    link_speed_e target_speed;          // [3:0]
  } lnk_ctl2_t;

  typedef struct packed {
    logic [15:0] status;   // [31:16] Link Status 2
    lnk_ctl2_t   control;  // [15:0]
  } cfg_lnk2_dw_t;

  function automatic logic [31:0] cfg_write_merge(
      input logic [31:0] old,
      input logic [31:0] wdata,
      input logic [3:0]  be,
      input logic [31:0] wmask
  );
    logic [3:0][7:0] be_mask;
    for (int i = 0; i < 4; i++) begin
      be_mask[i] = {8{be[i]}};
    end
    return (old & ~(wmask & be_mask)) | (wdata & wmask & be_mask);
  endfunction

  function automatic logic [31:0] cfg_w1c(
      input logic [31:0] wdata,
      input logic [3:0]  be,
      input logic [31:0] w1c_mask
  );
    logic [3:0][7:0] be_mask;
    for (int i = 0; i < 4; i++) begin
      be_mask[i] = {8{be[i]}};
    end
    return wdata & w1c_mask & be_mask;
  endfunction

  // ---- The receive queues' depth (Base 2.1, 2.6.1) -----------------------------------
  // Worked out, not set: tl_top's two queues (2^N x 64 bit) hold all that may
  // arrive, so a TLP is never dropped for want of room.
  // - A TLP takes ceil((5 + Length) / 2) words at most: 4 header DWs and an
  //   ECRC digest (TD 1), which the queue keeps. INIT_xH TLPs with INIT_xD
  //   data credits (4 DWs each) take (6 xH + 4 xD) / 2 words.
  // - NP: our credits (dll_pkg INIT_NPH, INIT_NPD).
  // - P: our credits (INIT_PH, INIT_PD), plus the Completions (infinite
  //   credits): all the Reader's slots at once (dma_tags: one read each, of
  //   MRRS), at the MRRS that needs most. A read of N DWs ends on an N-DW
  //   boundary (dma_table), so at an RCB of 64 bytes it comes in N / 16
  //   CplDs at most, of 3 header DWs and a pad each. Then a reserve for the
  //   other requesters on TRN (the SOC, the user; 5.tlp/README.md). At least
  //   9 bits: 7 to 9 take one block RAM. Default, 2 KB of slots: 152 + 320 +
  //   28 = 500 of 511 words (8 of 256 bytes or 4 of 512: 320).
  localparam int TL_P_CREDIT_WORDS  = (6 * int'(INIT_PH) + 4 * int'(INIT_PD)) / 2;
  localparam int TL_NP_CREDIT_WORDS = (6 * int'(INIT_NPH) + 4 * int'(INIT_NPD)) / 2;

  // all slots' CplDs at an MRRS of n DWs (32 to DMA_RD_MAX_DW)
  function automatic int tl_dma_cpl_words(input int n);
    int slots;
    slots = DMA_RD_BUF_DW / n;
    if (slots > DMA_TAGS) begin
      slots = DMA_TAGS;
    end
    return slots * (4 * (n / 16) + n) / 2;
  endfunction

  function automatic int tl_dma_cpl_max();
    int w;
    w = 0;
    for (int n = 32; n <= DMA_RD_MAX_DW; n = n * 2) begin
      if (tl_dma_cpl_words(n) > w) begin
        w = tl_dma_cpl_words(n);
      end
    end
    return w;
  endfunction

  localparam int TL_DMA_CPL_WORDS = PLUS_DMA ? tl_dma_cpl_max() : 0;
  localparam int TL_RD_RESERVE_WORDS = 28;  // e.g. nine 1-DW reads (3 words a CplD)
  localparam int TL_P_NEED_WORDS = TL_P_CREDIT_WORDS + TL_DMA_CPL_WORDS + TL_RD_RESERVE_WORDS;
  localparam int TL_P_ADDR_W = ($clog2(TL_P_NEED_WORDS + 1) > 9) ? $clog2(TL_P_NEED_WORDS + 1) : 9;
  localparam int TL_NP_ADDR_W = $clog2(TL_NP_CREDIT_WORDS + 1);

endpackage : tl_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
