// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   ep_wavecrux_view: simulation-only view of our EP's layer boundaries, for
//   the WaveCrux decoders (make EP=rtl DUMP=1). Bound into pcie_core as
//   "wavecrux", so it is the same with IFACE=pipe and IFACE=serial. Nothing in
//   the design reads it.
//
//   Each boundary is offered under the names the decoders auto-bind (a
//   decoder signal matches the suffix of a signal name under a shared
//   prefix), by link direction as on the host's page, tb.g_rc.u_rc
//   (dn = RC -> EP, up = EP -> RC):
//
//     PIPE         pipe_dn_*, pipe_up_* (pclk, data, datak; rxvalid and
//     PHY <-> MAC  rxstatus dn, txelecidle up): scrambled, with the ordered
//                  sets. wcx-pcie PCIe PIPE and PCIe Data Link Layer,
//                  ferrite.pcie_pipe_w64 / pcie_dll_w64
//     MAC <-> DLL  mac_dn_*, mac_up_* (pclk, data, datak): descrambled,
//                  framed packets only. wcx-pcie PCIe Data Link Layer,
//                  scrambling off
//     DLL <-> TL   dll_*: dll_if, its TLPs. WaveCrux Pro PCIe TLP, generic,
//     (dll_if)     Data Width 64: clk, rst_n, tlp_* the DLL -> TL direction,
//                  peer_* TL -> DLL, with peer_keep from tx_tlp_last_half.
//                  One instance shows both directions and pairs each
//                  Completion with its request. Each DW byte-swapped to
//                  byte 0 in [31:24], as the TL reads it (wire_byte_swap)
//     TL <->       trn_*: the same decoder: tlp_* the TL's RX stream, peer_*
//     trn_bridge   its TX stream (axis_if, DW0 in [31:0]); sop from tlast,
//                  keep from the header (the sources send tkeep all on)
//     trn_bridge   m_axis_rx_*, s_axis_tx_*, user_clk_out, user_reset_out:
//     <-> SOC      as they are, the names of the Pro decoder's Xilinx 7
//     (AXI-Stream) Series preset (PG054); m_axis_rx_tuser padded to its 22
//                  bits. tlp_view.tx_* / rx_*: one DW per clock, for our
//                  free TLP decoder (wavecrux-decoders, decoders/pcie-tlp)
//
//   and the link state as rows: ltssm_state, dl_state (enums), the same as
//   text (ltssm_name, dl_name: ASCII format), link_up.
//
//   The SOC CPU's retired instructions, for WaveCrux's RISC-V decoder, are
//   bound at the end of this file: soc_top.cpu_view.
//==========================================================================

module ep_wavecrux_view
  import tl_pkg::*;
  import dll_pkg::*;
(
    input logic rst_n,  // core_rst_n

           pipe_if.mac    pipe,
           dll_if.tl      dll,
           axis_if.slave  tl_dll,
           axis_if.slave  dll_tl,
           axis_if.slave  tl_tx,
           axis_if.master tl_rx,
           axis_if.slave  s_axis_tx,
           axis_if.master m_axis_rx,

    input logic [63:0] mac_tx_data,   // DLL -> MAC
    input logic [ 7:0] mac_tx_datak,
    input logic [63:0] mac_rx_data,   // MAC -> DLL
    input logic [ 7:0] mac_rx_datak,
    input logic [ 3:0] ltssm,
    input logic        link
);

  // ltssm, dll_top
  typedef enum logic [3:0] {
    DETECT_QUIET            = 4'd0,
    DETECT_ACTIVE           = 4'd1,
    POLLING_ACTIVE          = 4'd2,
    POLLING_CONFIG          = 4'd3,
    CONFIG_LINKWIDTH_START  = 4'd4,
    CONFIG_LINKWIDTH_ACCEPT = 4'd5,
    POLLING_P0              = 4'd6,
    CONFIG_LANENUM_ACCEPT   = 4'd7,
    CONFIG_COMPLETE         = 4'd8,
    CONFIG_IDLE             = 4'd9,
    L0                      = 4'd10,
    RECOVERY_RCVRLOCK       = 4'd11,
    RECOVERY_RCVRCFG        = 4'd12,
    RECOVERY_IDLE           = 4'd13
  } ltssm_e;

  typedef enum logic [2:0] {
    DL_INACTIVE = 3'b000,
    DL_INITFC1  = 3'b001,
    DL_INITFC2  = 3'b010,
    DL_ACTIVE   = 3'b011
  } dl_state_e;

  //------------------------------------------------------------------------
  // Rows: the link state, as enums and as text
  //------------------------------------------------------------------------
  localparam int TEXT_W = 32 * 8;  // 32 characters

  ltssm_e            ltssm_state;
  dl_state_e         dl_state;
  logic [TEXT_W-1:0] ltssm_text;
  logic [TEXT_W-1:0] dl_text;
  logic [TEXT_W-1:0] ltssm_name;
  logic [TEXT_W-1:0] dl_name;
  logic              link_up;

  // A string literal is right-justified, NULs in front, which a viewer's
  // ASCII format shows as \x00: move the text to the left, spaces after it
  function automatic logic [TEXT_W-1:0] ljust(input logic [TEXT_W-1:0] s);
    for (int i = 0; i < TEXT_W / 8; i++) begin
      if (s != '0 && s[TEXT_W-1-:8] == 8'h00) begin
        s = {s[TEXT_W-9:0], 8'h20};
      end
    end
    return s;
  endfunction

  always_comb begin
    ltssm_state = ltssm_e'(ltssm);
    dl_state    = dl_state_e'(dll.dl_state);
    link_up     = link;
    ltssm_name  = ljust(ltssm_text);
    dl_name     = ljust(dl_text);
  end

  always_comb begin
    unique0 case (ltssm_state)
      DETECT_QUIET:            ltssm_text = "Detect.Quiet";
      DETECT_ACTIVE:           ltssm_text = "Detect.Active";
      POLLING_ACTIVE:          ltssm_text = "Polling.Active";
      POLLING_CONFIG:          ltssm_text = "Polling.Configuration";
      CONFIG_LINKWIDTH_START:  ltssm_text = "Config.Linkwidth.Start";
      CONFIG_LINKWIDTH_ACCEPT: ltssm_text = "Config.Linkwidth.Accept";
      POLLING_P0:              ltssm_text = "Polling.Active, PHY to P0";
      CONFIG_LANENUM_ACCEPT:   ltssm_text = "Config.Lanenum.Accept";
      CONFIG_COMPLETE:         ltssm_text = "Config.Complete";
      CONFIG_IDLE:             ltssm_text = "Config.Idle";
      L0:                      ltssm_text = "L0";
      RECOVERY_RCVRLOCK:       ltssm_text = "Recovery.RcvrLock";
      RECOVERY_RCVRCFG:        ltssm_text = "Recovery.RcvrCfg";
      RECOVERY_IDLE:           ltssm_text = "Recovery.Idle";
      default:                 ltssm_text = "?";
    endcase
  end

  always_comb begin
    unique0 case (dl_state)
      DL_INACTIVE: dl_text = "DL_Inactive";
      DL_INITFC1:  dl_text = "DL_Init FC1";
      DL_INITFC2:  dl_text = "DL_Init FC2";
      DL_ACTIVE:   dl_text = "DL_Active";
      default:     dl_text = "?";
    endcase
  end

  //------------------------------------------------------------------------
  // PIPE, PHY <-> MAC: wcx-pcie PIPE and Data Link Layer decoders
  //------------------------------------------------------------------------
  logic        pipe_dn_pclk;
  logic [63:0] pipe_dn_data;
  logic [ 7:0] pipe_dn_datak;
  logic        pipe_dn_rxvalid;
  logic [ 2:0] pipe_dn_rxstatus;
  logic        pipe_up_pclk;
  logic [63:0] pipe_up_data;
  logic [ 7:0] pipe_up_datak;
  logic        pipe_up_txelecidle;

  always_comb begin
    pipe_dn_pclk       = pipe.pclk;
    pipe_dn_data       = pipe.rx.data;
    pipe_dn_datak      = pipe.rx.kcode;
    pipe_dn_rxvalid    = pipe.rx_valid;
    pipe_dn_rxstatus   = pipe.rx_status;
    pipe_up_pclk       = pipe.pclk;
    pipe_up_data       = pipe.tx.data;
    pipe_up_datak      = pipe.tx.kcode;
    pipe_up_txelecidle = pipe.tx_elec_idle;
  end

  //------------------------------------------------------------------------
  // MAC <-> DLL: wcx-pcie Data Link Layer decoder, scrambling off
  //------------------------------------------------------------------------
  logic        mac_dn_pclk;
  logic [63:0] mac_dn_data;
  logic [ 7:0] mac_dn_datak;
  logic        mac_up_pclk;
  logic [63:0] mac_up_data;
  logic [ 7:0] mac_up_datak;

  always_comb begin
    mac_dn_pclk  = pipe.pclk;
    mac_dn_data  = mac_rx_data;
    mac_dn_datak = mac_rx_datak;
    mac_up_pclk  = pipe.pclk;
    mac_up_data  = mac_tx_data;
    mac_up_datak = mac_tx_datak;
  end

  //------------------------------------------------------------------------
  // DLL <-> TL (axis_if dll_tl, tl_dll): WaveCrux Pro PCIe TLP decoder,
  // generic, Data Width 64
  //------------------------------------------------------------------------
  logic        dll_clk;
  logic        dll_rst_n;
  logic [63:0] dll_tlp_data;
  logic        dll_tlp_sop;
  logic        dll_tlp_eop;
  logic        dll_tlp_valid;
  logic [63:0] dll_peer_data;
  logic        dll_peer_sop;
  logic        dll_peer_eop;
  logic        dll_peer_valid;
  logic [ 7:0] dll_peer_keep;

  // The first beat after tlast starts a TLP. RX beats move with tvalid
  // (no ready); TX: tready gates only the first beat (dll_top)
  bit dll_rx_mid;
  bit dll_tx_mid;

  always_ff @(posedge pipe.pclk or negedge rst_n) begin
    if (!rst_n) begin
      dll_rx_mid <= 1'b0;
      dll_tx_mid <= 1'b0;
    end
    else begin
      if (dll_tlp_valid) begin
        dll_rx_mid <= !dll_tl.tlast;
      end
      if (dll_peer_valid) begin
        dll_tx_mid <= !tl_dll.tlast;
      end
    end
  end

  always_comb begin
    dll_clk        = pipe.pclk;
    dll_rst_n      = rst_n;
    dll_tlp_data   = wire_byte_swap(dll_tl.tdata);
    dll_tlp_sop    = !dll_rx_mid;
    dll_tlp_eop    = dll_tl.tlast;
    dll_tlp_valid  = dll_tl.tvalid;
    dll_peer_data  = wire_byte_swap(tl_dll.tdata);
    dll_peer_sop   = !dll_tx_mid;
    dll_peer_eop   = tl_dll.tlast;
    dll_peer_valid = tl_dll.tvalid && (tl_dll.tready || dll_tx_mid);
    dll_peer_keep  = tl_dll.tlast && keep_to_half(tl_dll.tkeep) ? 8'h0F : 8'hFF;
  end

  //------------------------------------------------------------------------
  // TL <-> trn_bridge (axis_if): the same decoder. tlp is the TL's RX
  // stream, peer its TX stream; a beat moves when tvalid and tready are high
  //------------------------------------------------------------------------
  logic        trn_clk;
  logic        trn_rst_n;
  logic [63:0] trn_tlp_data;
  logic        trn_tlp_sop;
  logic        trn_tlp_eop;
  logic        trn_tlp_valid;
  logic        trn_tlp_ready;
  logic [ 7:0] trn_tlp_keep;
  logic [63:0] trn_peer_data;
  logic        trn_peer_sop;
  logic        trn_peer_eop;
  logic        trn_peer_valid;
  logic        trn_peer_ready;
  logic [ 7:0] trn_peer_keep;

  // The first beat after tlast starts a TLP; its header gives the DWs of
  // its last beat
  bit   trn_rx_mid;
  bit   trn_tx_mid;
  dw0_t trn_rx_hdr0;
  dw0_t trn_tx_hdr0;
  dw0_t trn_rx_dw0;
  dw0_t trn_tx_dw0;

  always_ff @(posedge pipe.pclk or negedge rst_n) begin
    if (!rst_n) begin
      trn_rx_mid  <= 1'b0;
      trn_tx_mid  <= 1'b0;
      trn_rx_hdr0 <= '0;
      trn_tx_hdr0 <= '0;
    end
    else begin
      if (tl_rx.tvalid && tl_rx.tready) begin
        trn_rx_mid <= !tl_rx.tlast;
        if (!trn_rx_mid) begin
          trn_rx_hdr0 <= trn_rx_dw0;
        end
      end
      if (tl_tx.tvalid && tl_tx.tready) begin
        trn_tx_mid <= !tl_tx.tlast;
        if (!trn_tx_mid) begin
          trn_tx_hdr0 <= trn_tx_dw0;
        end
      end
    end
  end

  assign trn_rx_dw0 = trn_rx_mid ? trn_rx_hdr0 : dw0_t'(tl_rx.tdata[31:0]);
  assign trn_tx_dw0 = trn_tx_mid ? trn_tx_hdr0 : dw0_t'(tl_tx.tdata[31:0]);

  always_comb begin
    trn_clk        = pipe.pclk;
    trn_rst_n      = rst_n;
    trn_tlp_data   = tl_rx.tdata;
    trn_tlp_sop    = !trn_rx_mid;
    trn_tlp_eop    = tl_rx.tlast;
    trn_tlp_valid  = tl_rx.tvalid;
    trn_tlp_ready  = tl_rx.tready;
    trn_tlp_keep   = tl_rx.tlast && tlp_last_half(trn_rx_dw0) ? 8'h0F : 8'hFF;
    trn_peer_data  = tl_tx.tdata;
    trn_peer_sop   = !trn_tx_mid;
    trn_peer_eop   = tl_tx.tlast;
    trn_peer_valid = tl_tx.tvalid;
    trn_peer_ready = tl_tx.tready;
    trn_peer_keep  = tl_tx.tlast && tlp_last_half(trn_tx_dw0) ? 8'h0F : 8'hFF;
  end

  //------------------------------------------------------------------------
  // trn_bridge <-> SOC (AXI-Stream): the Pro decoder's Xilinx 7 Series
  // preset, under PG054's names
  //------------------------------------------------------------------------
  logic        user_clk_out;
  logic        user_reset_out;

  logic [63:0] m_axis_rx_tdata;
  logic [ 7:0] m_axis_rx_tkeep;
  logic        m_axis_rx_tlast;
  logic        m_axis_rx_tvalid;
  logic        m_axis_rx_tready;
  logic [21:0] m_axis_rx_tuser;

  logic [63:0] s_axis_tx_tdata;
  logic [ 7:0] s_axis_tx_tkeep;
  logic        s_axis_tx_tlast;
  logic        s_axis_tx_tvalid;
  logic        s_axis_tx_tready;
  logic [ 3:0] s_axis_tx_tuser;

  always_comb begin
    user_clk_out     = pipe.pclk;
    user_reset_out   = !rst_n;

    m_axis_rx_tdata  = m_axis_rx.tdata;
    m_axis_rx_tkeep  = m_axis_rx.tkeep;
    m_axis_rx_tlast  = m_axis_rx.tlast;
    m_axis_rx_tvalid = m_axis_rx.tvalid;
    m_axis_rx_tready = m_axis_rx.tready;
    m_axis_rx_tuser  = 22'(m_axis_rx.tuser);

    s_axis_tx_tdata  = s_axis_tx.tdata;
    s_axis_tx_tkeep  = s_axis_tx.tkeep;
    s_axis_tx_tlast  = s_axis_tx.tlast;
    s_axis_tx_tvalid = s_axis_tx.tvalid;
    s_axis_tx_tready = s_axis_tx.tready;
    s_axis_tx_tuser  = s_axis_tx.tuser;
  end

  //------------------------------------------------------------------------
  // trn_bridge <-> SOC, one DW per clock, for our free TLP decoder:
  // tlp_view.tx_* (RC -> EP, m_axis_rx), tlp_view.rx_* (EP -> RC, s_axis_tx)
  //------------------------------------------------------------------------
  tlp_dw_if dw_dn (.clk(pipe.pclk));
  tlp_dw_if dw_up (.clk(pipe.pclk));

  tlp_dw_monitor u_mon_dn (
      .axis_tdata (m_axis_rx.tdata),
      .axis_tkeep (m_axis_rx.tkeep),
      .axis_tlast (m_axis_rx.tlast),
      .axis_tvalid(m_axis_rx.tvalid),
      .axis_tready(m_axis_rx.tready),
      .dw         (dw_dn)
  );

  tlp_dw_monitor u_mon_up (
      .axis_tdata (s_axis_tx.tdata),
      .axis_tkeep (s_axis_tx.tkeep),
      .axis_tlast (s_axis_tx.tlast),
      .axis_tvalid(s_axis_tx.tvalid),
      .axis_tready(s_axis_tx.tready),
      .dw         (dw_up)
  );

  tlp_wavecrux_view tlp_view (
      .tx(dw_dn),
      .rx(dw_up)
  );

endmodule : ep_wavecrux_view

bind pcie_core ep_wavecrux_view wavecrux (
    .rst_n       (core_rst_n),
    .pipe        (pipe),
    .dll         (dll),
    .tl_dll      (tl_dll),
    .dll_tl      (dll_tl),
    .tl_tx       (tl_tx),
    .tl_rx       (tl_rx),
    .s_axis_tx   (s_axis_tx),
    .m_axis_rx   (m_axis_rx),
    .mac_tx_data (mac.tx.data),
    .mac_tx_datak(mac.tx.kcode),
    .mac_rx_data (mac.rx.data),
    .mac_rx_datak(mac.rx.kcode),
    .ltssm       (mac.ltssm_state),
    .link        (dll_up)
);

// The SOC CPU's retired instructions under the RVFI names, for WaveCrux's
// RISC-V decoder and RVFI Commit Inspector (CPU.eduBOS5/wavecrux). eduBOS5
// drives rvfi with RISCV_FORMAL, which the make file adds with DUMP=1
bind soc_top soc_cpu_view cpu_view (
    .clk      (clk),
    .valid    (rvfi.rvfi_valid),
    .order    (rvfi.rvfi_order),
    .insn     (rvfi.rvfi_insn),
    .trap     (rvfi.rvfi_trap),
    .halt     (rvfi.rvfi_halt),
    .intr     (rvfi.rvfi_intr),
    .rs1_addr (rvfi.rvfi_rs1_addr),
    .rs2_addr (rvfi.rvfi_rs2_addr),
    .rs1_rdata(rvfi.rvfi_rs1_rdata),
    .rs2_rdata(rvfi.rvfi_rs2_rdata),
    .rd_addr  (rvfi.rvfi_rd_addr),
    .rd_wdata (rvfi.rvfi_rd_wdata),
    .pc_rdata (rvfi.rvfi_pc_rdata),
    .pc_wdata (rvfi.rvfi_pc_wdata),
    .mem_addr (rvfi.rvfi_mem_addr),
    .mem_rmask(rvfi.rvfi_mem_rmask),
    .mem_wmask(rvfi.rvfi_mem_wmask),
    .mem_rdata(rvfi.rvfi_mem_rdata),
    .mem_wdata(rvfi.rvfi_mem_wdata)
);

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 23, 2026
// -----------------------------------------------------------------------------
