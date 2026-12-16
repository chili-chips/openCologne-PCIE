// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   config_space: the Type 0 configuration header, the PCI Power Management, MSI and
//   PCI Express capabilities, error status and the requests for error Messages.
//==========================================================================

module config_space
  import top_pkg::*;
  import tl_pkg::*;
  import dll_pkg::*;
(
    input  logic                         clk,
    input  logic                         rst_n,
    input  tl_cfg_acc_t                  acc,
    output logic        [          31:0] rdata,
    input  tl_id_t                       id,
    input  tl_sspl_t                     sspl,
    input  tl_err_t                      err,
    input  dl_err_t                      dl_err,        // the DLL's errors
    input  cpl_err_t                     cpl_err,       // the DMA's failed reads
    input  logic                         rd_pend,       // the DMA has reads outstanding
    output logic                         cto_dis,       // Completion Timeout Disable
    input  link_cnt_t                    link_cnt,      // the link counters
    output logic        [LINK_CNT_N-1:0] link_cnt_clr,  // a DW written: its counter to 0
    output err_inj_t                     inj,           // PLUS_ERR_INJ: the control word
    input  logic                         inj_made,      // ... a TLP went out corrupted
    output logic                         msg_cor,
    output logic                         msg_nonfatal,
    output logic                         msg_fatal,
    output tl_cfg_t                      cfg,
    output tl_msi_t                      msi
);

  // IDs and BAR0 from top_pkg
  localparam logic [15:0] VENDOR_ID = PCIE_VENDOR_ID;
  localparam logic [15:0] DEVICE_ID = PCIE_DEVICE_ID;
  localparam logic [7:0] REVISION_ID = PCIE_REVISION_ID;
  localparam logic [23:0] CLASS_CODE = PCIE_CLASS_CODE;
  localparam logic [15:0] SUBSYS_VENDOR_ID = PCIE_SUBSYS_VENDOR_ID;
  localparam logic [15:0] SUBSYS_ID = PCIE_SUBSYS_ID;

  // Link Capabilities: ASPM and its latencies, and the slot clock
  // No ASPM: the MAC has neither L0s nor L1. 00b is Reserved in Base 2.1 (7.8.6)
  // and No ASPM Support from Base 3.0: honest, and no host enables L0s
  localparam aspm_e ASPM_SUPPORT = ASPM_NONE;
  localparam logic [2:0] L0S_EXIT_LATENCY = 3'd7;
  localparam logic [2:0] L1_EXIT_LATENCY = 3'd7;
  // 64 ns, below our L0s exit latency: a host keeps L0s off on its side too
  localparam logic [2:0] L0S_ACCEPT_LAT = 3'd0;
  localparam logic [2:0] L1_ACCEPT_LAT = 3'd7;
  localparam logic SLOT_CLOCK = 1'b1;

  localparam logic [7:0] CAP_PM = 8'h40;
  localparam logic [7:0] CAP_PCIE = 8'h50;
  localparam logic [7:0] CAP_MSI = 8'h90;  // after the PCIe Capability (50h to 8Bh)
  localparam logic [7:0] CAP_VSC = 8'hA0;  // after MSI (90h to 9Fh)
  // its bytes: the header, 12 counters; with PLUS_ERR_INJ also its control word and count
  localparam logic [7:0] VSC_LEN = PLUS_ERR_INJ ? 8'h3C : 8'h34;
  // ours: the layout of link_cnt_t. 1: 8-bit counters that stop at 255, A4h to
  // AFh; 2: 32-bit counters that wrap, a DW each, A4h to D3h; 3: as 2, then
  // error injection (PLUS_ERR_INJ): its control word at D4h, its count at D8h
  localparam logic [7:0] VSC_REV = PLUS_ERR_INJ ? 8'h03 : 8'h02;
  localparam logic [15:0] PM_CAPS = 16'h0003;
  localparam logic [15:0] PCIE_CAPS = 16'h0002;

  // Command: Memory Space, Bus Master, Parity Error Response, SERR# Enable.
  // I/O Space Enable hardwired 0: we have no I/O BAR (PCI Local Bus 3.0
  // 6.2.2, Base 2.1 7.5.1.1; required)
  localparam logic [31:0] CMD_WMASK = 32'h0000_0146;
  localparam logic [31:0] CMD_W1C = 32'hF100_0000;
  localparam logic [31:0] BYTE0_WMASK = 32'h0000_00FF;
  localparam logic [31:0] BAR0_WMASK = ~((32'd1 << BAR0_SIZE_BITS) - 32'd1);
  localparam logic [31:0] BAR1_SZMASK = ~((32'd1 << BAR1_SIZE_BITS) - 32'd1);
  localparam logic [31:0] BAR1_WMASK = PLUS_BAR1_PIO ? BAR1_SZMASK : '0;
  localparam logic [31:0] BAR2_SZMASK = ~((32'd1 << BAR2_SIZE_BITS) - 32'd1);
  localparam logic [31:0] BAR2_WMASK = PLUS_BAR2_BURSTPIO ? BAR2_SZMASK : '0;
  // BAR2_PF: BAR2 prefetchable, so 64-bit (PCIe 2.1, 7.5.2.1: required of a
  // prefetchable BAR); BAR3 holds Address[63:32]. Type bits (PCI Local Bus 3.0, 6.2.5.1):
  // [3] Prefetchable, [2:1] 10b 64-bit, [0] 0 memory
  localparam logic [31:0] BAR2_TYPE = BAR2_PF ? 32'h0000_000C : '0;
  localparam logic [31:0] BAR3_WMASK = BAR2_PF ? '1 : '0;
  localparam logic [31:0] DEV_WMASK = 32'h0000_78FF;
  localparam logic [31:0] DEV_W1C = 32'h000F_0000;
  localparam logic [31:0] PM_WMASK = 32'h0000_0003;
  // Device Capabilities 2: Completion Timeout Disable Supported, which an
  // Endpoint that issues requests must have (7.8.15)
  localparam logic [31:0] DEV_CAP2 = PLUS_DMA ? 32'h0000_0010 : '0;
  localparam logic [31:0] LNK_WMASK = 32'h0000_00CB;
  localparam logic [31:0] LNK2_WMASK = 32'h0000_1FBF;
  // MSI: one vector, 64-bit address (an Endpoint must, 7.7), no per-vector
  // masking. Message Control: MSI Enable [16], Multiple Message Enable [22:20]
  localparam logic [15:0] MSI_CTL_RO = 16'h0080;  // 64 bit Address Capable
  localparam logic [31:0] MSI_CTL_WMASK = 32'h0071_0000;
  localparam logic [31:0] MSI_ADDR_WMASK = 32'hFFFF_FFFC;
  localparam logic [31:0] MSI_DATA_WMASK = 32'h0000_FFFF;


  cfg_cmd_dw_t         cmd;
  logic         [31:0] misc;
  logic         [31:0] bar0;
  logic         [31:0] bar1;
  logic         [31:0] bar2;
  logic         [31:0] bar3;
  logic         [31:0] int_reg;
  logic         [31:0] msi_ctl;
  logic         [31:0] msi_addr;
  logic         [31:0] msi_uaddr;
  logic         [31:0] msi_data;
  cfg_pm_dw_t          pm;
  cfg_dev_dw_t         dev;
  cfg_dev_dw_t         dev_rd;  // as read: Transactions Pending is live
  cfg_lnk_dw_t         lnk;
  cfg_lnk2_dw_t        lnk2;
  logic         [ 7:0] bus_number;
  logic         [ 4:0] device_number;
  logic         [ 7:0] sspl_value;
  logic         [ 1:0] sspl_scale;

  dev_cap_t            dev_cap;
  dev_ctl_t            dev_ctl_use;  // Device Control as the core uses it
  lnk_cap_t            lnk_cap;
  lnk_sta_t            lnk_sta;

  logic                wr_cmd;
  logic                wr_misc;
  logic                wr_bar0;
  logic                wr_bar1;
  logic                wr_bar2;
  logic                wr_bar3;
  logic                wr_int;
  logic                wr_pm;
  logic                wr_dev;
  logic                wr_lnk;
  logic                wr_lnk2;
  logic                wr_dev2;
  logic                wr_msi_ctl;
  logic                wr_msi_addr;
  logic                wr_msi_uaddr;
  logic                wr_msi_data;
  cfg_pm_dw_t          pm_next;

  logic                dl_cor;  // a Correctable error in the DLL
  logic                send_cor;
  logic                ur_report;  // a posted UR, its reporting enabled
  logic                send_nonfatal;
  logic                send_fatal;

  assign cfg.bus_number        = bus_number;
  assign cfg.device_number     = device_number;
  assign cfg.memory_enable     = cmd.command.mem_space & (pm.csr.power_state == PM_D0);
  // Our choice: no Request in D3hot (MSI, the DMA, the SOC's). Base 2.1
  // 5.3.1.2 and 5.3.1.3 forbid one in D1 and D2, but for PME; 5.3.1.4.1
  // does not say it of D3hot, the deeper state. The Command register keeps
  // the bit: it takes effect again in D0
  assign cfg.bus_master_enable = cmd.command.bus_master & (pm.csr.power_state == PM_D0);
  assign cfg.bar0_base         = bar0;
  assign cfg.bar1_base         = bar1 & BAR1_WMASK;  // 0, a constant, without PLUS_BAR1_PIO
  assign cfg.bar2_ubase        = bar3 & BAR3_WMASK;  // 0, a constant, without BAR2_PF
  assign cfg.bar2_base         = bar2;
  assign cfg.command           = cmd.command;
  assign cfg.ext_synch         = lnk.control.ext_synch;
  // Max_Payload_Size: software must not set more than Max_Payload_Size
  // Supported (Base 2.1, 7.8.4: its permissible values); our choice when it
  // does: the register keeps the value, the core uses MPS Supported
  always_comb begin
    dev_ctl_use = dev.control;
    if (dev.control.max_payload > dev_cap.max_payload) begin
      dev_ctl_use.max_payload = dev_cap.max_payload;
    end
  end
  assign cfg.dev_control = dev_ctl_use;

  assign msi.enable      = msi_ctl[16];
  assign msi.uaddr       = msi_uaddr;
  assign msi.addr        = msi_addr[31:2];
  assign msi.data        = msi_data[15:0];

  always_comb begin
    dev_cap                  = '0;
    dev_cap.slot_power_scale = sspl_scale;
    dev_cap.slot_power_value = sspl_value;
    dev_cap.role_based_err   = 1'b1;
    dev_cap.l1_accept_lat    = L1_ACCEPT_LAT;
    dev_cap.l0s_accept_lat   = L0S_ACCEPT_LAT;
    dev_cap.max_payload      = (PCIE_MPS_BYTES == 256) ? SZ_256B : SZ_128B;
  end

  always_comb begin
    lnk_cap              = '0;
    lnk_cap.l1_exit_lat  = L1_EXIT_LATENCY;
    lnk_cap.l0s_exit_lat = L0S_EXIT_LATENCY;
    lnk_cap.aspm_support = ASPM_SUPPORT;
    lnk_cap.max_width    = WIDTH_X1;
    lnk_cap.max_speed    = SPEED_2G5;
  end

  always_comb begin
    lnk_sta            = '0;
    lnk_sta.slot_clock = SLOT_CLOCK;
    lnk_sta.width      = WIDTH_X1;
    lnk_sta.speed      = SPEED_2G5;
  end

  // the link counters: a DW each, R_CNT_FIRST (A4h) to R_CNT_LAST (D0h)
  logic [LINK_CNT_N-1:0][31:0] cnt_dw;
  logic                        cnt_hit;  // the access is to one of them
  logic [ 3:0]                 cnt_off;  // ... which: 0 to LINK_CNT_N-1
  assign                       cnt_dw  = link_cnt;
  assign                       cnt_hit = (acc.regnum >= R_CNT_FIRST) & (acc.regnum <= R_CNT_LAST);
  assign                       cnt_off = 4'(acc.regnum - R_CNT_FIRST);

  // Error injection (PLUS_ERR_INJ): the host's control word (D4h; every [31:16],
  // mode [1:0], the rest 0), and the TLPs corrupted (D8h, read-only, 32 bits that
  // wrap: the host takes differences, as of the counters). Both 0 from DL_Down
  logic [31:0] inj_cnt;

  if (PLUS_ERR_INJ) begin : g_inj
    localparam logic [31:0] INJ_WMASK = 32'hFFFF_0003;
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        inj     <= '0;
        inj_cnt <= '0;
      end
      else begin
        if (acc.write && (acc.regnum == R_INJ_CTL)) begin
          inj <= cfg_write_merge(inj, acc.wdata, acc.be, INJ_WMASK);
        end
        if (inj_made) begin
          inj_cnt <= inj_cnt + 32'd1;
        end
      end
    end
  end
  else begin : g_no_inj
    assign inj     = '0;
    assign inj_cnt = '0;

    logic  unused;
    assign unused = inj_made;
  end

  always_comb begin
    dev_rd                      = dev;
    dev_rd.status.trans_pending = rd_pend;
  end

  always_comb begin
    rdata = 32'h0000_0000;
    unique0 case (acc.regnum)
      R_ID:        rdata = {DEVICE_ID, VENDOR_ID};
      R_CMD:       rdata = cmd;
      R_CLASS:     rdata = {CLASS_CODE, REVISION_ID};
      R_MISC:      rdata = misc;
      R_BAR0:      rdata = bar0;
      R_BAR2:      rdata = bar2 | BAR2_TYPE;
      R_SUBSYS:    rdata = {SUBSYS_ID, SUBSYS_VENDOR_ID};
      R_CAP_PTR:   rdata = {24'h00_0000, CAP_PM};
      R_INT:       rdata = int_reg;
      R_PM_CAP:    rdata = {PM_CAPS, CAP_PCIE, CAP_ID_PM};
      R_PM_CSR:    rdata = pm;
      R_PCIE_CAP:  rdata = {PCIE_CAPS, CAP_MSI, CAP_ID_PCIE};
      R_DEV_CAP:   rdata = dev_cap;
      R_DEV_CTL:   rdata = dev_rd;
      R_LNK_CAP:   rdata = lnk_cap;
      R_LNK_CTL:   rdata = lnk;
      R_LNK_CTL2:  rdata = lnk2;
      R_DEV_CAP2:  rdata = DEV_CAP2;
      R_DEV_CTL2:  rdata = {27'd0, cto_dis, 4'd0};
      R_MSI_CTL:   rdata = {msi_ctl[31:16] | MSI_CTL_RO, CAP_VSC, CAP_ID_MSI};
      R_MSI_ADDR:  rdata = msi_addr;
      R_MSI_UADDR: rdata = msi_uaddr;
      R_MSI_DATA:  rdata = msi_data;
      R_VSC:       rdata = {VSC_REV, VSC_LEN, 8'h00, CAP_ID_VSC};
    endcase
    if (cnt_hit) begin
      rdata = cnt_dw[cnt_off];
    end
    // BAR1, with a hw_pio there only (PLUS_BAR1_PIO): else no case item, as BAR3-5
    if (PLUS_BAR1_PIO && acc.regnum == R_BAR1) begin
      rdata = bar1;
    end
    // BAR3, BAR2's upper DW, with BAR2_PF only: all ones written read back all
    // ones, a window below 4 GB in size
    if (BAR2_PF && acc.regnum == R_BAR3) begin
      rdata = bar3;
    end
    // error injection, with PLUS_ERR_INJ only: else no case item, as BAR3-5
    if (PLUS_ERR_INJ && acc.regnum == R_INJ_CTL) begin
      rdata = inj;
    end
    if (PLUS_ERR_INJ && acc.regnum == R_INJ_CNT) begin
      rdata = inj_cnt;
    end
  end

  assign wr_cmd       = acc.write & (acc.regnum == R_CMD);
  assign wr_misc      = acc.write & (acc.regnum == R_MISC);
  assign wr_bar0      = acc.write & (acc.regnum == R_BAR0);
  assign wr_bar1      = acc.write & (acc.regnum == R_BAR1);
  assign wr_bar2      = acc.write & (acc.regnum == R_BAR2);
  assign wr_bar3      = acc.write & (acc.regnum == R_BAR3);
  assign wr_int       = acc.write & (acc.regnum == R_INT);
  assign wr_pm        = acc.write & (acc.regnum == R_PM_CSR);
  assign wr_dev       = acc.write & (acc.regnum == R_DEV_CTL);
  assign wr_lnk       = acc.write & (acc.regnum == R_LNK_CTL);
  assign wr_lnk2      = acc.write & (acc.regnum == R_LNK_CTL2);
  assign wr_dev2      = acc.write & (acc.regnum == R_DEV_CTL2) & PLUS_DMA;
  assign wr_msi_ctl   = acc.write & (acc.regnum == R_MSI_CTL);
  assign wr_msi_addr  = acc.write & (acc.regnum == R_MSI_ADDR);
  assign wr_msi_uaddr = acc.write & (acc.regnum == R_MSI_UADDR);
  assign wr_msi_data  = acc.write & (acc.regnum == R_MSI_DATA);
  // a write to a counter's DW, any byte: that counter to 0. The host need not
  // clear them: they wrap, and it takes differences
  always_comb begin
    for (int i = 0; i < LINK_CNT_N; i++) begin
      link_cnt_clr[i] = acc.write & (|acc.be) & cnt_hit & (cnt_off == 4'(i));
    end
  end
  assign pm_next = cfg_write_merge(pm, acc.wdata, acc.be, PM_WMASK);

  // Error signaling by Figure 6-2 (PCIe 2.1, 6.2.5), no AER. A non-posted UR
  // and a poisoned TLP whose data goes on (Detected Parity Error) are
  // Advisory Non-Fatal (6.2.3.2.4, Role-Based Error Reporting): no Message;
  // of Device Status only UR Detected, for the UR (below). A poisoned MWr
  // dropped is Non-Fatal, and so is a
  // Completion Timeout (6.2.3.2.4.4: the DMA does not try again). An
  // Unexpected Completion is Advisory (6.2.3.2.4.5), a UR or CA Completion
  // the DMA's driver's to see (6.2.3.2.5): Status bits only. A Correctable
  // error: ERR_COR only by its enable, not SERR#
  assign dl_cor = dl_err.receiver
                | dl_err.bad_tlp
                | dl_err.bad_dllp
                | dl_err.replay_rollover
                | dl_err.replay_timeout;
  assign send_cor = dl_cor & dev.control.corr_report_en;
  assign ur_report = err.ur & (dev.control.ur_report_en | cmd.command.serr_en);
  assign send_nonfatal = (err.poison_mwr | cpl_err.timeout | ur_report)
                       & (dev.control.nonfatal_report_en | cmd.command.serr_en);
  assign send_fatal = (err.malformed | err.overflow | dl_err.protocol)
                    & (dev.control.fatal_report_en | cmd.command.serr_en);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cmd                 <= '0;
      cmd.status.cap_list <= 1'b1;
    end
    else begin
      if (wr_cmd) begin
        cmd <= cfg_write_merge(cmd, acc.wdata, acc.be, CMD_WMASK)
            & ~cfg_w1c(acc.wdata, acc.be, CMD_W1C);
      end
      if (err.poisoned) begin
        cmd.status.detected_parity_err <= 1'b1;
      end
      if (cpl_err.ur) begin
        cmd.status.rcvd_master_abort <= 1'b1;
      end
      if (cpl_err.ca) begin
        cmd.status.rcvd_target_abort <= 1'b1;
      end
      if (cpl_err.poisoned && cmd.command.parity_err_resp) begin
        cmd.status.master_data_parity_err <= 1'b1;
      end
      if ((send_nonfatal || send_fatal) && cmd.command.serr_en) begin
        cmd.status.signaled_sys_err <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      dev                        <= '0;
      dev.control.max_read_req   <= SZ_512B;
      dev.control.no_snoop_en    <= 1'b1;
      dev.control.relaxed_ord_en <= 1'b1;
    end
    else begin
      if (wr_dev) begin
        dev <= cfg_write_merge(dev, acc.wdata, acc.be, DEV_WMASK)
            & ~cfg_w1c(acc.wdata, acc.be, DEV_W1C);
      end
      if (err.ur) begin
        dev.status.nonfatal_detected <= 1'b1;
        dev.status.ur_detected       <= 1'b1;
      end
      // a non-posted UR, required: UR Detected, "the Function received an
      // Unsupported Request ... regardless of whether error reporting is
      // enabled" (Base 2.1, 7.8.5 bit 3; 6.2.6: "the appropriate status bit(s)
      // must be set upon detection"). Advisory Non-Fatal (6.2.3.2.4.1) without
      // AER: no Non-Fatal or Correctable Error Detected, no Message (6.2.3.2.4:
      // "An agent without AER sends no Error Message"; Figure 6-2 sets
      // Correctable Error Detected on the AER path only)
      if (err.ur_np) begin
        dev.status.ur_detected <= 1'b1;
      end
      if (err.poison_mwr || cpl_err.timeout) begin
        dev.status.nonfatal_detected <= 1'b1;
      end
      if (err.malformed || err.overflow || dl_err.protocol) begin
        dev.status.fatal_detected <= 1'b1;
      end
      if (dl_cor) begin
        dev.status.corr_detected <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      misc                      <= '0;
      bar0                      <= '0;
      bar1                      <= '0;
      bar2                      <= '0;
      bar3                      <= '0;
      int_reg                   <= '0;
      msi_ctl                   <= '0;
      msi_addr                  <= '0;
      msi_uaddr                 <= '0;
      msi_data                  <= '0;
      cto_dis                   <= 1'b0;
      pm                        <= '0;
      pm.csr.no_soft_reset      <= 1'b1;
      pm.csr.power_state        <= PM_D0;
      lnk                       <= '0;
      lnk.status                <= lnk_sta;
      lnk2                      <= '0;
      lnk2.control.target_speed <= SPEED_2G5;
    end
    else begin
      if (wr_misc) begin
        misc <= cfg_write_merge(misc, acc.wdata, acc.be, BYTE0_WMASK);
      end
      if (wr_bar0) begin
        bar0 <= cfg_write_merge(bar0, acc.wdata, acc.be, BAR0_WMASK);
      end
      if (wr_bar1) begin
        bar1 <= cfg_write_merge(bar1, acc.wdata, acc.be, BAR1_WMASK);
      end
      if (wr_bar2) begin
        bar2 <= cfg_write_merge(bar2, acc.wdata, acc.be, BAR2_WMASK);
      end
      if (wr_bar3) begin
        bar3 <= cfg_write_merge(bar3, acc.wdata, acc.be, BAR3_WMASK);
      end
      if (wr_int) begin
        int_reg <= cfg_write_merge(int_reg, acc.wdata, acc.be, BYTE0_WMASK);
      end
      if (wr_pm && (pm_next.csr.power_state == PM_D0 || pm_next.csr.power_state == PM_D3HOT)) begin
        pm <= pm_next;
      end
      if (wr_lnk) begin
        lnk <= cfg_write_merge(lnk, acc.wdata, acc.be, LNK_WMASK);
      end
      if (wr_msi_ctl) begin
        msi_ctl <= cfg_write_merge(msi_ctl, acc.wdata, acc.be, MSI_CTL_WMASK);
      end
      if (wr_msi_addr) begin
        msi_addr <= cfg_write_merge(msi_addr, acc.wdata, acc.be, MSI_ADDR_WMASK);
      end
      if (wr_msi_uaddr) begin
        msi_uaddr <= cfg_write_merge(msi_uaddr, acc.wdata, acc.be, 32'hFFFF_FFFF);
      end
      if (wr_msi_data) begin
        msi_data <= cfg_write_merge(msi_data, acc.wdata, acc.be, MSI_DATA_WMASK);
      end
      if (wr_dev2 && acc.be[0]) begin
        cto_dis <= acc.wdata[4];
      end
      if (wr_lnk2) begin
        lnk2 <= cfg_write_merge(lnk2, acc.wdata, acc.be, LNK2_WMASK);
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      msg_cor      <= 1'b0;
      msg_nonfatal <= 1'b0;
      msg_fatal    <= 1'b0;
    end
    else begin
      msg_cor      <= send_cor;
      msg_nonfatal <= send_nonfatal;
      msg_fatal    <= send_fatal;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      bus_number    <= 8'h00;
      device_number <= 5'h00;
    end
    else if (id.capture) begin
      bus_number    <= id.bus;
      device_number <= id.device;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sspl_value <= 8'h00;
      sspl_scale <= 2'b00;
    end
    else if (sspl.capture) begin
      sspl_value <= sspl.value;
      sspl_scale <= sspl.scale;
    end
  end

endmodule : config_space

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 21, 2026
// -----------------------------------------------------------------------------
