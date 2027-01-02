// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_tl_top: tl_top with trn_bridge above it, as in pcie_core. The bench plays the
//   DLL and the host below, the SOC above.
//
//   No `timescale: 1ns/10ps from the simulator command line (run-tl.sh); every
//   delay carries its unit.
//==========================================================================

module tb_tl_top
  import pipe_pkg::*;
  import rnd_pkg::*;
;

    import top_pkg::*;
    import tl_pkg::*;

    import axis_pkg::*;

    import trn_pkg::*;
    import dll_pkg::*;

    localparam CLK_PERIOD     = 10;
    localparam VENDOR_ID      = PCIE_VENDOR_ID;  // top_pkg
    localparam DEVICE_ID      = PCIE_DEVICE_ID;
    localparam RC_ID          = 16'h0010;
    // TLPs the app side keeps, a ring; Step 24 needs a P queue's worth
    localparam int APP_SLOTS  = 128;
    // Step 24: enough 32-DW CplDs (18 words) to overflow the P queue,
    // whatever its depth (tl_pkg works it out from DMA_TAGS)
    localparam int Q_FILL     = ((1 << TL_P_ADDR_W) - 1) / 18 + 8 > 48 ? ((1 << TL_P_ADDR_W) - 1) / 18 + 8 : 48;
    localparam BAR0           = 32'hF000_0000;
    localparam BAR0_END       = BAR0 + (32'd1 << BAR0_SIZE_BITS);  // the first address past BAR0

    reg                   clk;
    reg                   reset;
    reg                   dl_up;
    reg             [2:0] dl_state;

    pipe_data_t  tl_tx_data;
    wire                  tl_tx_tlp_valid;
    wire                  tl_tx_tlp_first;
    wire                  tl_tx_tlp_last;
    wire                  tl_tx_tlp_half;
    reg                   tl_tx_tlp_ready;
    reg                   tl_tx_sop = 1'b1;

    pipe_data_t  tl_rx_data;
    reg                   tl_rx_tlp_valid;
    reg                   tl_rx_tlp_last;
    reg                   tl_rx_tlp_half = 1'b0;  // the last word is one DW
    reg                   tl_rx_tlp_ok = 1'b0;  // the DLL's verdict

    reg             [7:0] tl_rx_hdr_credit;
    reg            [11:0] tl_rx_data_credit;
    reg             [1:0] tl_rx_update_type;
    reg             [1:0] tl_rx_packet_type;
    reg                   tl_rx_dllp_valid;
    dl_err_t              tl_dl_err;  // the DLL's errors

    pipe_data_t  app_rx_data;
    wire                  app_rx_valid;
    wire                  app_rx_last;
    reg                   app_rx_ready;
    reg                   app_rx_mid;
    wire                  app_rx_first;

    pipe_data_t  app_tx_data;
    reg                   app_tx_valid;
    reg                   app_tx_last;
    reg             [7:0] app_tx_keep;
    wire                  app_tx_ready;

    wire            [7:0] cfg_bus_number;
    wire            [4:0] cfg_device_number;
    wire                  cfg_memory_enable;
    wire                  cfg_bus_master_enable;
    wire            [1:0] cfg_power_state;

    dll_if dll ();
    axis_if #(.USER_W(1)) tl_dll ();  // TLPs to the DLL ...
    axis_if #(.USER_W(1)) dll_tl ();  // ... and from it: tuser ok
    axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(tx_tuser_t))) s_axis_tx ();
    axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(rx_tuser_t))) m_axis_rx ();
    axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) tl_tx ();  // the TL's TX: trn_compat's, ...
    axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) compat_tx ();
    logic tx_dma = 1'b0;  // ... its TLPs marked the DMA's (dma_tx does that in pcie_core)
    assign tl_tx.tdata     = compat_tx.tdata;
    assign tl_tx.tkeep     = compat_tx.tkeep;
    assign tl_tx.tuser     = core_tx_user_t'{dma: tx_dma};
    assign tl_tx.tlast     = compat_tx.tlast;
    assign tl_tx.tvalid    = compat_tx.tvalid;
    assign compat_tx.tready = tl_tx.tready;
    axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(core_rx_user_t))) tl_rx ();
    axis_if #(.DATA_W(TRN_DATA_W), .USER_W(CORE_TX_USER_W)) bridge_tx ();  // trn_bridge's side, through trn_compat
    axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(core_rx_user_t))) bridge_rx ();
    trn_words_t tl_free;  // the TL's free TX beats
    cfg_if cfg ();
    msi_src_t int_src;  // who asks for the MSI, as pcie_core tells the TL (below)
    cpl_err_t cpl_err = '0;  // the DMA's, as dma_top drives them
    logic     rd_pend = 1'b0;
    // link_counters': fixed values, to read back
    localparam link_cnt_t LINK_CNT = '{rsvd: 16'h0000, link_down: 16'h0506, replay_timeout: 16'h0708,
                                       recovery: 16'h090A, nak_rcvd: 16'h0B0C, code_err: 16'h0D0E};
    link_cnt_t link_cnt = LINK_CNT;
    logic [LINK_CNT_N-1:0] link_cnt_clr;
    logic [LINK_CNT_N-1:0] clr_seen = '0;
    always @(posedge clk) clr_seen <= clr_seen | link_cnt_clr;

    tl_top dut (
        .clk(clk),
        .rst_n(!reset),
        .dll(dll),
        .m_axis_tlp(tl_dll),
        .s_axis_tlp(dll_tl),
        .s_axis_tx(tl_tx),
        .m_axis_rx(tl_rx),
        .tx_free(tl_free),
        .cpl_err(cpl_err),
        .rd_pend(rd_pend),
        .int_src(int_src),
        .link_cnt(link_cnt),
        .link_cnt_clr(link_cnt_clr),
        .cfg(cfg)
    );

    // as in pcie_core: trn_bridge is reset while the data link is down
    reg bridge_rst_n;
    always @(posedge clk or posedge reset) begin
        if (reset) bridge_rst_n <= 1'b0;
        else       bridge_rst_n <= (dl_state == DL_ACTIVE);
    end

    trn_top u_trn_bridge (
        .s_axis_tx(s_axis_tx),
        .m_axis_rx(m_axis_rx),
        .tx_tl(bridge_tx),
        .rx_tl(bridge_rx),
        .tx_free(tl_free),  // UG477 has no count of free beats
        .clk(clk),
        .core_rst_n(bridge_rst_n)
    );

    // trn_bridge reaches the TL through trn_compat, as user logic written for
    // the TRN of PCIE_2_1 would; the steps check what trn_compat rebuilds
    wire [63:0] trn_td;
    wire        trn_tsof;
    wire        trn_teof;
    wire        trn_tsrc_rdy;
    wire        trn_tdst_rdy;
    wire  [5:0] trn_tbuf_av;
    wire [63:0] trn_rd;
    wire        trn_rrem;
    wire        trn_rsof;
    wire        trn_reof;
    wire        trn_rsrc_rdy;
    wire        trn_rdst_rdy;
    wire        trn_rsrc_dsc;
    wire        trn_rerrfwd;
    wire        trn_recrc_err;
    wire  [6:0] trn_rbar_hit;
    wire        trn_lnk_up;
    wire  [7:0] compat_bus;
    wire  [4:0] compat_device;
    wire  [2:0] compat_func;
    wire [15:0] compat_command;
    wire [15:0] compat_dcommand;
    wire        cfg_interrupt_rdy;
    wire        cfg_interrupt_msienable;
    reg         msi_req = 1'b0;  // the user's MSI request, held until cfg_interrupt_rdy
    logic [1:0] dma_msi = '0;  // the DMA's, as dma_csr asks: [0] Reader, [1] Writer
    logic       wr_restart = 1'b0;  // a pulse: the Writer stopped or started (dma_top)
    assign int_src = '{rd: dma_msi[0], wr: dma_msi[1], wr_restart: wr_restart, soc: msi_req};

    trn_compat u_trn_compat (
        .tl_tx        (compat_tx),
        .tl_rx        (tl_rx),
        .tx_free      (tl_free),
        .cfg          (cfg),
        .trn_td       (trn_td),
        .trn_tsof     (trn_tsof),
        .trn_teof     (trn_teof),
        .trn_tsrc_rdy (trn_tsrc_rdy),
        .trn_tdst_rdy (trn_tdst_rdy),
        .trn_tbuf_av  (trn_tbuf_av),
        .trn_trem     (1'b1),
        .trn_tsrc_dsc (1'b0),
        .trn_terrfwd  (1'b0),
        .trn_tstr     (1'b0),
        .trn_tecrc_gen(1'b0),
        .trn_rd       (trn_rd),
        .trn_rrem     (trn_rrem),
        .trn_rsof     (trn_rsof),
        .trn_reof     (trn_reof),
        .trn_rsrc_rdy (trn_rsrc_rdy),
        .trn_rdst_rdy (trn_rdst_rdy),
        .trn_rsrc_dsc (trn_rsrc_dsc),
        .trn_rerrfwd  (trn_rerrfwd),
        .trn_recrc_err(trn_recrc_err),
        .trn_rbar_hit (trn_rbar_hit),
        .trn_lnk_up   (trn_lnk_up),
        .dll_up       (dl_state == DL_ACTIVE),
        .clk          (clk),
        .cfg_bus_number          (compat_bus),
        .cfg_device_number       (compat_device),
        .cfg_function_number     (compat_func),
        .cfg_command             (compat_command),
        .cfg_dcommand            (compat_dcommand),
        .cfg_interrupt           (msi_req | (dma_msi != '0)),  // the requests joined, as in pcie_core
        .cfg_interrupt_rdy       (cfg_interrupt_rdy),
        .cfg_interrupt_msienable (cfg_interrupt_msienable),
        .rst_n        (bridge_rst_n)
    );

    // trn_bridge's AXI-Stream to TRN and back: DW0 in [31:0] there, [63:32] on TRN
    reg         bridge_tx_mid;  // a TLP from trn_bridge: first beat taken, tlast not yet
    always @(posedge clk) begin
        if (!bridge_rst_n) bridge_tx_mid <= 1'b0;
        else if (bridge_tx.tvalid && bridge_tx.tready) bridge_tx_mid <= !bridge_tx.tlast;
    end

    assign trn_td               = trn_dw_swap(bridge_tx.tdata);
    assign trn_tsof             = bridge_tx.tvalid & !bridge_tx_mid;
    assign trn_teof             = bridge_tx.tlast;
    assign trn_tsrc_rdy         = bridge_tx.tvalid;
    assign bridge_tx.tready     = trn_tdst_rdy;
    assign bridge_rx.tdata      = trn_dw_swap(trn_rd);
    assign bridge_rx.tkeep      = '1;
    assign bridge_rx.tuser      = {2'b00, trn_rbar_hit};  // dma_csr, cpl: trn_bridge reads only the BAR hit
    assign bridge_rx.tlast      = trn_reof;
    assign bridge_rx.tvalid     = trn_rsrc_rdy;
    assign trn_rdst_rdy         = bridge_rx.tready;

    assign tl_tx_data           = tl_dll.tdata;
    assign tl_tx_tlp_valid      = tl_dll.tvalid;
    assign tl_tx_tlp_first      = tl_tx_sop;
    assign tl_tx_tlp_last       = tl_dll.tlast;
    assign tl_tx_tlp_half       = tl_dll.tlast & keep_to_half(tl_dll.tkeep);
    assign tl_dll.tready        = tl_tx_tlp_ready;
    // as the DLL: a TLP's first beat is the one after tlast
    always @(posedge clk) begin
        if (reset || !dl_up) tl_tx_sop <= 1'b1;
        else if (tl_tx_tlp_valid) tl_tx_sop <= tl_tx_tlp_last;
    end

    assign dll_tl.tdata         = tl_rx_data;
    assign dll_tl.tvalid        = tl_rx_tlp_valid;
    assign dll_tl.tlast         = tl_rx_tlp_last;
    assign dll_tl.tkeep         = half_to_keep(tl_rx_tlp_half);
    assign dll_tl.tuser         = tl_rx_tlp_ok;
    assign dll.rx_dllp = {tl_rx_dllp_valid, dllp_type_e'(tl_rx_packet_type), fc_class_e'(tl_rx_update_type),
                          tl_rx_hdr_credit, tl_rx_data_credit};
    assign dll.dl_state         = dl_state_e'(dl_state);
    assign dll.dl_err           = tl_dl_err;

    assign app_rx_data          = wire_byte_swap(m_axis_rx.tdata);
    assign app_rx_valid         = m_axis_rx.tvalid;
    assign app_rx_last          = m_axis_rx.tlast;
    assign app_rx_first         = !app_rx_mid;
    assign m_axis_rx.tready     = app_rx_ready;

    assign s_axis_tx.tdata      = wire_byte_swap(app_tx_data);
    assign s_axis_tx.tvalid     = app_tx_valid;
    assign s_axis_tx.tlast      = app_tx_last;
    assign s_axis_tx.tkeep      = app_tx_keep;
    assign s_axis_tx.tuser      = '0;
    assign app_tx_ready         = s_axis_tx.tready;

    // MSI requests through trn_compat: held until cfg_interrupt_rdy
    integer msi_rdys = 0;
    always @(posedge clk) begin
        if (cfg_interrupt_rdy) begin
            msi_req  <= 1'b0;
            dma_msi  <= '0;
            msi_rdys = msi_rdys + 1;
        end
    end

    // the SOC's MemWrs the TL dropped without Bus Master Enable (cfg.wr_drop),
    // and those marked the DMA's
    integer wr_drops = 0, wr_drops_dma = 0;
    always @(posedge clk) begin
        if (cfg.wr_drop.soc) wr_drops = wr_drops + 1;
        if (cfg.wr_drop.dma) wr_drops_dma = wr_drops_dma + 1;
    end

    assign cfg_bus_number        = cfg.id.bus;
    assign cfg_device_number     = cfg.id.device;
    assign cfg_memory_enable     = dut.tl_cfg.memory_enable;
    assign cfg_bus_master_enable = dut.tl_cfg.bus_master_enable;
    assign cfg_power_state       = dut.u_cfg_space.pm.csr.power_state;

    always @(posedge clk) begin
        if (reset) begin
            app_rx_mid <= 1'b0;
        end else if (app_rx_valid && app_rx_ready) begin
            app_rx_mid <= !app_rx_last;
        end
    end

    initial clk = 1'b0;
    always #(CLK_PERIOD/2 * 1ns) clk = ~clk;

    integer errors;

    function [31:0] dw0;
        input [2:0] fmt;
        input [4:0] tlp_type;
        input [2:0] tc;
        input       td;
        input       ep;
        input [1:0] attr;
        input [9:0] len;
        begin
            dw0 = {len[7:0], td, ep, attr, 2'b00, len[9:8], 1'b0, tc, 4'b0000, fmt, tlp_type};
        end
    endfunction

    function [31:0] dw_req;
        input [15:0] rid;
        input  [7:0] tag;
        input  [3:0] lbe;
        input  [3:0] fbe;
        begin
            dw_req = {lbe, fbe, tag, rid[7:0], rid[15:8]};
        end
    endfunction

    function [31:0] dw_addr;
        input [31:0] addr;
        begin
            dw_addr = {addr[7:2], 2'b00, addr[15:8], addr[23:16], addr[31:24]};
        end
    endfunction

    function [31:0] dw_cfg;
        input [7:0] bus;
        input [4:0] dev;
        input [2:0] func;
        input [9:0] regnum;
        begin
            dw_cfg = {regnum[5:0], 2'b00, 4'b0000, regnum[9:6], dev, func, bus};
        end
    endfunction

    pipe_data_t  rx_words [0:519];  // up to the largest TLP: 4-DW header, 1024 DWs
    integer              rx_len;

    reg           [31:0] tlp_dw [0:1031];
    integer              tlp_ndw;

    task pack_tlp;
        integer i;
        begin
            rx_len = (tlp_ndw + 1) / 2;
            for (i = 0; i < rx_len; i = i + 1) begin
                rx_words[i][31:0]  = tlp_dw[2*i];
                rx_words[i][63:32] = (2*i+1 < tlp_ndw) ? tlp_dw[2*i+1] : 32'h0000_0000;
            end
        end
    endtask

    integer exp_p_hdr;
    integer exp_p_data;
    integer exp_np_hdr;
    integer exp_np_data;
    reg     rx_no_count;

    task count_credits;
        reg  [2:0] f;
        reg  [4:0] t;
        reg [10:0] l;
        integer    c;
        begin
            f = tlp_dw[0][7:5];
            t = tlp_dw[0][4:0];
            l = ({tlp_dw[0][17:16], tlp_dw[0][31:24]} == 10'd0) ? 11'd1024 : {tlp_dw[0][17:16], tlp_dw[0][31:24]};
            c = f[1] ? (l + 3) / 4 : 0;
            if (!rx_no_count) begin
                if ((t == 5'b00000 && f[2:1] == 2'b01) || (t[4:3] == 2'b10 && f[0] && t[2:0] <= 3'd5)) begin
                    exp_p_hdr  = exp_p_hdr + 1;
                    exp_p_data = exp_p_data + c;
                end else if ((t == 5'b00000 || t == 5'b00001) && f[2:1] == 2'b00 ||
                             t == 5'b00010 || t == 5'b00100 || t == 5'b00101 ||
                             t == 5'b01100 || t == 5'b01101 || t == 5'b01110) begin
                    exp_np_hdr  = exp_np_hdr + 1;
                    exp_np_data = exp_np_data + c;
                end
            end
        end
    endtask

    // the UpdateFC values seen on the DLLP TX side (the always block further down)
    reg  [7:0] upd_hdr  [0:1];
    reg [11:0] upd_data [0:1];
    integer    upd_cnt  [0:1];

    task check_updatefc;
        begin
            check("UpdateFC PH",  upd_hdr[FC_P],   exp_p_hdr % 256);
            check("UpdateFC PD",  upd_data[FC_P],  exp_p_data % 4096);
            check("UpdateFC NPH", upd_hdr[FC_NP],  exp_np_hdr % 256);
            check("UpdateFC NPD", upd_data[FC_NP], exp_np_data % 4096);
        end
    endtask

    bit ok_now = 1;
    task rx_send;
        integer i;
        integer n_bad;
        begin
            count_credits;
            pack_tlp;
            @(posedge clk); #1ns;
            // now and then a TLP the DLL does not find good, any words: it must not count
            if (urnd() % 4 == 0) begin
                n_bad = 1 + urnd() % 20;
                for (i = 0; i < n_bad; i = i + 1) begin
                    tl_rx_data      = {urnd(), urnd()};
                    tl_rx_tlp_valid = 1'b1;
                    // the DLL ends each with tlast, one cut short too
                    tl_rx_tlp_last  = (urnd() % 8 == 0) || (i == n_bad - 1);
                    tl_rx_tlp_half  = tl_rx_tlp_last && (urnd() % 2 == 0);
                    @(posedge clk); #1ns;
                    if (tl_rx_tlp_last) i = 100;
                end
                tl_rx_tlp_half  = 1'b0;
                tl_rx_tlp_valid = 1'b0;
                repeat (urnd() % 3) begin @(posedge clk); #1ns; end
            end
            for (i = 0; i < rx_len; i = i + 1) begin
                tl_rx_data      = rx_words[i];
                tl_rx_tlp_valid = 1'b1;
                tl_rx_tlp_last  = (i == rx_len - 1);
                tl_rx_tlp_half  = (i == rx_len - 1) && (tlp_ndw % 2 == 1);
                tl_rx_tlp_ok    = (i == rx_len - 1) && ok_now;
                @(posedge clk); #1ns;
            end
            tl_rx_tlp_ok    = ~ok_now;  // END in byte 7: a clock behind the last word
            tl_rx_data      = {DATA_WIDTH{1'b0}};
            tl_rx_tlp_valid = 1'b0;
            tl_rx_tlp_half  = 1'b0;
            tl_rx_tlp_last  = 1'b0;
            if (!ok_now) begin
                @(posedge clk); #1ns;
            end
            tl_rx_tlp_ok = 1'b0;
            ok_now       = (urnd() % 2 == 0);
        end
    endtask

    // The DLL reports errors: a one-PCLK pulse of dl_err_t bits
    // a pulse on cpl_err: {unexpected, timeout, ur, ca, poisoned}
    task cpl_error(input [4:0] e);
        begin
            @(negedge clk);
            cpl_err = cpl_err_t'(e);
            @(negedge clk);
            cpl_err = '0;
        end
    endtask

    task dl_error(input dl_err_t bits);
        begin
            @(posedge clk); #1ns;
            tl_dl_err = bits;
            @(posedge clk); #1ns;
            tl_dl_err = '0;
        end
    endtask

    task rx_dllp(input [1:0] ptype, input [1:0] utype, input [7:0] hdr, input [11:0] data);
        begin
            @(posedge clk); #1ns;
            tl_rx_packet_type = ptype;
            tl_rx_update_type = utype;
            tl_rx_hdr_credit  = hdr;
            tl_rx_data_credit = data;
            tl_rx_dllp_valid  = 1'b1;
            @(posedge clk); #1ns;
            tl_rx_dllp_valid  = 1'b0;
        end
    endtask

    task cfg_rd(input [7:0] bus, input [2:0] func, input [9:0] regnum, input [7:0] tag);
        begin
            tlp_dw[0] = dw0(3'b000, 5'b00100, 3'd0, 1'b0, 1'b0, 2'b00, 10'd1);
            tlp_dw[1] = dw_req(RC_ID, tag, 4'b0000, 4'b1111);
            tlp_dw[2] = dw_cfg(bus, 5'd0, func, regnum);
            tlp_ndw   = 3;
            rx_send;
        end
    endtask

    task cfg_wr(input [7:0] bus, input [2:0] func, input [9:0] regnum, input [3:0] be, input [31:0] data, input [7:0] tag);
        begin
            tlp_dw[0] = dw0(3'b010, 5'b00100, 3'd0, 1'b0, 1'b0, 2'b00, 10'd1);
            tlp_dw[1] = dw_req(RC_ID, tag, 4'b0000, be);
            tlp_dw[2] = dw_cfg(bus, 5'd0, func, regnum);
            tlp_dw[3] = data;
            tlp_ndw   = 4;
            rx_send;
        end
    endtask

    task mem_wr(input [31:0] addr, input integer ndw, input [31:0] seed);
        integer i;
        begin
            tlp_dw[0] = dw0(3'b010, 5'b00000, 3'd0, 1'b0, 1'b0, 2'b00, ndw[9:0]);
            tlp_dw[1] = dw_req(RC_ID, 8'h00, (ndw == 1) ? 4'b0000 : 4'b1111, 4'b1111);
            tlp_dw[2] = dw_addr(addr);
            for (i = 0; i < ndw; i = i + 1) begin
                tlp_dw[3+i] = seed + i * 32'h0101_0101;
            end
            tlp_ndw = 3 + ndw;
            rx_send;
        end
    endtask

    task mem_rd(input [31:0] addr, input integer ndw, input [7:0] tag, input [3:0] fbe, input [3:0] lbe);
        begin
            tlp_dw[0] = dw0(3'b000, 5'b00000, 3'd0, 1'b0, 1'b0, 2'b00, ndw[9:0]);
            tlp_dw[1] = dw_req(RC_ID, tag, lbe, fbe);
            tlp_dw[2] = dw_addr(addr);
            tlp_ndw   = 3;
            rx_send;
        end
    endtask

    task mem_rd64(input [31:0] addr, input integer ndw, input [7:0] tag);
        begin
            tlp_dw[0] = dw0(3'b001, 5'b00000, 3'd0, 1'b0, 1'b0, 2'b00, ndw[9:0]);
            tlp_dw[1] = dw_req(RC_ID, tag, (ndw == 1) ? 4'b0000 : 4'b1111, 4'b1111);
            tlp_dw[2] = 32'h0000_0000;
            tlp_dw[3] = dw_addr(addr);
            tlp_ndw   = 4;
            rx_send;
        end
    endtask

    task msg(input [7:0] code, input [2:0] route, input with_data, input [31:0] data);
        begin
            tlp_dw[0] = dw0(with_data ? 3'b011 : 3'b001, {2'b10, route}, 3'd0, 1'b0, 1'b0, 2'b00, with_data ? 10'd1 : 10'd0);
            tlp_dw[1] = {code, 8'h00, RC_ID[7:0], RC_ID[15:8]};
            tlp_dw[2] = 32'h0000_0000;
            tlp_dw[3] = 32'h0000_0000;
            tlp_dw[4] = data;
            tlp_ndw   = with_data ? 5 : 4;
            rx_send;
        end
    endtask

    pipe_data_t  tx_fifo_words [0:63][0:17];  // up to the largest TLP, 18 beats
    integer              tx_fifo_len   [0:63];
    reg                  tx_fifo_half  [0:63];
    integer              tx_wr;
    integer              tx_rd;
    integer              tx_cur;

    always @(posedge clk) begin
        if (reset) begin
            tx_wr     <= 0;
            tx_cur    <= 0;
        end else if (tl_tx_tlp_valid) begin
            if (tl_tx_tlp_first) begin
                tx_fifo_words[tx_wr % 64][0] <= tl_tx_data;
                tx_cur <= 1;
            end else begin
                tx_fifo_words[tx_wr % 64][tx_cur] <= tl_tx_data;
                tx_cur <= tx_cur + 1;
            end
            if (tl_tx_tlp_last) begin
                tx_fifo_len[tx_wr % 64]  <= tl_tx_tlp_first ? 1 : tx_cur + 1;
                tx_fifo_half[tx_wr % 64] <= tl_tx_tlp_half;
                tx_wr <= tx_wr + 1;
            end
        end
    end

    integer ready_cnt;
    integer ack_delay;
    reg     ack_hold;
    reg     tx_busy;

    always @(posedge clk) begin
        if (reset) begin
            tl_tx_tlp_ready <= 1'b0;
            tx_busy         <= 1'b0;
            ready_cnt       <= 0;
        end else begin
            if (tl_tx_tlp_valid && tl_tx_tlp_first) begin
                tx_busy   <= 1'b1;
                ready_cnt <= 0;
            end else if (tx_busy) begin
                // the partner Acks a TLP once it has all of it: while beats
                // still come, the count stays below ack_delay
                ready_cnt <= (tl_tx_tlp_valid && ready_cnt > 2) ? 3 : ready_cnt + 1;
                if (ready_cnt == 2) begin
                    tl_tx_tlp_ready <= 1'b0;
                end
                if (ready_cnt >= ack_delay && !ack_hold) begin
                    tx_busy         <= 1'b0;
                    tl_tx_tlp_ready <= dl_up;
                end
            end else begin
                tl_tx_tlp_ready <= dl_up;
            end
        end
    end

    integer    k;

    always @(posedge clk) begin
        if (reset) begin
            for (k = 0; k < 2; k = k + 1) begin
                upd_hdr[k]  <= 8'd0;
                upd_data[k] <= 12'd0;
                upd_cnt[k]  <= 0;
            end
        end else begin
            for (k = 0; k < 2; k = k + 1) begin  // FC_P, FC_NP
                if (dll.credits_new[k]) begin
                    upd_hdr[k]  <= dll.credits[k].hdr;
                    upd_data[k] <= dll.credits[k].data;
                    upd_cnt[k]  <= upd_cnt[k] + 1;
                end
            end
        end
    end

    pipe_data_t  app_words [0:APP_SLOTS-1][0:39];
    integer              app_len   [0:APP_SLOTS-1];
    reg            [5:0] app_bar   [0:APP_SLOTS-1];
    reg                  app_fwd   [0:APP_SLOTS-1];
    reg            [6:0] app_tuser_bar [0:APP_SLOTS-1];  // the BAR hit on m_axis_rx tuser
    integer              app_wr;
    integer              app_cur;
    reg           [31:0] app_mem   [0:1023];
    reg                  app_auto;

    // The SOC's TX queue, one AXI-Stream beat per entry
    typedef struct packed {
        pipe_data_t data;
        logic [7:0] keep;
        logic       last;
    } atx_beat_t;

    atx_beat_t           atx [0:1023];
    integer              atx_wr;
    integer              atx_rd;

    task automatic atx_push(input pipe_data_t data, input logic [7:0] keep, input logic last);
        atx[atx_wr % 1024] = '{data, keep, last};
        atx_wr             = atx_wr + 1;
    endtask

    // A 32-DW MWr from the SOC (18 beats): payload DW1 is dw1, DW 2n-1 and
    // 2n are base + 2n-1 and base + 2n
    task automatic atx_mwr32(input [31:0] addr, input [31:0] dw1, input [31:0] base);
        atx_push({dw_req(16'h0300, 8'h00, 4'b1111, 4'b1111), dw0(3'b010, 5'b00000, 3'd0, 1'b0, 1'b0, 2'b00, 10'd32)},
                 8'hFF, 1'b0);
        atx_push({dw1, dw_addr(addr)}, 8'hFF, 1'b0);
        for (int n = 2; n < 18; n++) begin
            atx_push({base + 2 * n, base + 2 * n - 1}, (n == 17) ? 8'h0F : 8'hFF, n == 17);
        end
    endtask

    always @(posedge clk) begin
        if (reset) begin
            app_wr  <= 0;
            app_cur <= 0;
        end else if (app_rx_valid && app_rx_ready) begin
            if (app_rx_first) begin
                app_words[app_wr % APP_SLOTS][0] <= app_rx_data;
                app_tuser_bar[app_wr % APP_SLOTS] <= rx_tuser_t'(m_axis_rx.tuser).bar_hit;
                app_cur <= 1;
            end else begin
                app_words[app_wr % APP_SLOTS][app_cur] <= app_rx_data;
                app_cur <= app_cur + 1;
            end
            if (app_rx_last) begin
                app_len[app_wr % APP_SLOTS] <= app_rx_first ? 1 : app_cur + 1;
                app_wr <= app_wr + 1;
            end
        end
    end

    function rx_half;
        input [31:0] h0;
        integer      n;
        begin
            n = (h0[5] ? 4 : 3) + h0[23] + (h0[6] ? (({h0[17:16], h0[31:24]} == 10'd0) ? 1024 : {h0[17:16], h0[31:24]}) : 0);
            rx_half = n[0];
        end
    endfunction

    // BAR hit, poisoned, rsof and rrem as trn_compat rebuilds them on TRN RX
    // (trn_bridge does not forward them). app_bar / app_fwd are indexed by the
    // TLP count on TRN, the same as the SOC's as long as no TLP is cut (step 21)
    integer              trn_rx_n;
    reg                  trn_rx_mid;  // a TLP on TRN RX: first beat taken, reof not yet
    reg           [31:0] trn_hdr0;
    wire          [63:0] trn_rx_word = wire_byte_swap(trn_dw_swap(trn_rd));  // as the SOC sees it
    wire          [31:0] trn_rx_hdr0 = trn_rx_word[31:0];
    always @(posedge clk) begin
        if (!reset && trn_lnk_up !== (dl_state == DL_ACTIVE)) begin
            errors = errors + 1;
            $display("[%0t] ERROR: trn_compat lnk_up %b, DL_Active %b", $time, trn_lnk_up, dl_state == DL_ACTIVE);
        end
        if (!reset && trn_rsrc_dsc !== 1'b0) begin  // never set: no TLP is discontinued
            errors = errors + 1;
            $display("[%0t] ERROR: trn_compat rsrc_dsc set", $time);
        end
    end

    always @(posedge clk) begin
        if (reset) begin
            trn_rx_n   <= 0;
            trn_rx_mid <= 1'b0;
        end else if (!bridge_rst_n) begin
            trn_rx_mid <= 1'b0;  // DL_Down, as trn_compat and trn_bridge
        end else if (trn_rsrc_rdy && trn_rdst_rdy) begin
            trn_rx_mid <= !trn_reof;
            if (trn_rsof !== !trn_rx_mid) begin
                errors = errors + 1;
                $display("[%0t] ERROR: trn_compat rsof %b, first beat %b", $time, trn_rsof, !trn_rx_mid);
            end
            if (trn_rsof) begin
                app_bar[trn_rx_n % APP_SLOTS] <= trn_rbar_hit[5:0];
                app_fwd[trn_rx_n % APP_SLOTS] <= trn_rerrfwd;
                trn_hdr0               <= trn_rx_hdr0;
            end
            if (trn_reof) begin
                trn_rx_n <= trn_rx_n + 1;
                if (trn_rrem !== !rx_half(trn_rsof ? trn_rx_hdr0 : trn_hdr0)) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: trn rrem %b on the last word, header DW0 %h, rsof %b",
                             $time, trn_rrem, trn_rsof ? trn_rx_hdr0 : trn_hdr0, trn_rsof);
                end
                if (trn_recrc_err !== 1'b0) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: trn recrc_err set", $time);
                end
            end
        end
    end

    function [31:0] word_dw;
        input integer slot;
        input integer idx;
        begin
            word_dw = idx[0] ? app_words[slot][idx/2][63:32] : app_words[slot][idx/2][31:0];
        end
    endfunction

    integer app_seen;
    integer ai;
    integer a_slot;
    reg [31:0] a_dw0;
    reg [31:0] a_dw1;
    reg [31:0] a_addr;
    integer    a_len;
    integer    a_hdr;
    reg [31:0] a_cpl [0:APP_SLOTS-1];
    integer    a_cnt;
    reg [11:0] a_bc;

    always @(posedge clk) begin
        if (reset) begin
            app_seen <= 0;
        end else if (app_auto && app_seen < app_wr) begin
            a_slot = app_seen % APP_SLOTS;
            a_dw0  = word_dw(a_slot, 0);
            a_dw1  = word_dw(a_slot, 1);
            a_hdr  = a_dw0[5] ? 4 : 3;
            a_addr = a_dw0[5] ? word_dw(a_slot, 3) : word_dw(a_slot, 2);
            a_addr = {a_addr[7:0], a_addr[15:8], a_addr[23:16], a_addr[31:24]};
            a_len  = {a_dw0[17:16], a_dw0[31:24]};
            if (a_dw0[4:0] == 5'b00000 && a_dw0[7:6] == 2'b01) begin
                for (ai = 0; ai < a_len; ai = ai + 1) begin
                    app_mem[(a_addr[11:2] + ai) % 1024] = word_dw(a_slot, a_hdr + ai);
                end
            end else if (a_dw0[4:0] == 5'b00000 && a_dw0[7:6] == 2'b00) begin
                a_cpl[0] = dw0(3'b010, 5'b01010, a_dw0[14:12], 1'b0, 1'b0, a_dw0[21:20], a_len[9:0]);
                a_bc     = a_len * 4;
                a_cpl[1] = {a_bc[7:0], 3'b000, 1'b0, a_bc[11:8], cfg_device_number, 3'b000, cfg_bus_number};
                a_cpl[2] = {1'b0, a_addr[6:0], a_dw1[23:16], a_dw1[15:0]};
                for (ai = 0; ai < a_len; ai = ai + 1) begin
                    a_cpl[3+ai] = app_mem[(a_addr[11:2] + ai) % 1024];
                end
                a_cnt = 3 + a_len;
                for (ai = 0; ai < (a_cnt + 1) / 2; ai = ai + 1) begin
                    atx_push({(2*ai+1 < a_cnt) ? a_cpl[2*ai+1] : 32'h0, a_cpl[2*ai]},
                             (2*ai+1 < a_cnt) ? 8'hFF : 8'h0F, ai == (a_cnt + 1) / 2 - 1);
                end
            end
            app_seen <= app_seen + 1;
        end
    end

    always @(posedge clk) begin
        if (reset) begin
            app_tx_valid <= 1'b0;
            app_tx_last  <= 1'b0;
            app_tx_keep  <= 8'h00;
            app_tx_data  <= {DATA_WIDTH{1'b0}};
            atx_rd       = 0;
        end else begin
            if (app_tx_valid && app_tx_ready) begin
                atx_rd = atx_rd + 1;
            end
            if (atx_rd < atx_wr) begin
                app_tx_valid <= 1'b1;
                app_tx_data  <= atx[atx_rd % 1024].data;
                app_tx_last  <= atx[atx_rd % 1024].last;
                app_tx_keep  <= atx[atx_rd % 1024].keep;
            end else begin
                app_tx_valid <= 1'b0;
                app_tx_last  <= 1'b0;
                app_tx_keep  <= 8'h00;
            end
        end
    end

    always @(posedge clk) begin
        if (!reset && bridge_rst_n && tl_tx.tvalid && !tl_tx.tready) begin
            errors = errors + 1;
            $display("[%0t] ERROR: TRN TX beat from trn_bridge lost, tready low", $time);
        end
        if (!reset && tl_tx.tvalid && tl_tx.tready && dut.u_app_queue.full) begin
            errors = errors + 1;
            $display("[%0t] ERROR: TRN TX word from trn_bridge lost, the TX buffer is full", $time);
        end
        if (!reset && trn_tbuf_av !== trn_tlps_fit(tl_free)) begin
            errors = errors + 1;
            $display("[%0t] ERROR: trn_compat tbuf_av %0d, tx_free %0d", $time, trn_tbuf_av, tl_free);
        end
        if (!reset && dl_state == DL_ACTIVE && dut.app_q_mid && !tl_tx.tready) begin
            errors = errors + 1;
            $display("[%0t] ERROR: TRN TX tdst_rdy low inside a TLP", $time);
        end
    end

    pipe_data_t  t0;
    pipe_data_t  t1;
    pipe_data_t  t2;
    integer              t_len;
    reg                  t_half;
    reg                  cpl_lk = 1'b0;

    task tx_wait(input integer limit, output reg got);
        integer t;
        begin
            t = 0;
            while (tx_rd >= tx_wr && t < limit) begin
                @(posedge clk);
                t = t + 1;
            end
            got = (tx_rd < tx_wr);
            if (got) begin
                t0     = tx_fifo_words[tx_rd % 64][0];
                t1     = tx_fifo_words[tx_rd % 64][1];
                t2     = tx_fifo_words[tx_rd % 64][2];
                t_len  = tx_fifo_len[tx_rd % 64];
                t_half = tx_fifo_half[tx_rd % 64];
                tx_rd  = tx_rd + 1;
            end
        end
    endtask

    task expect_cpl(input [7:0] tag, input [2:0] status, input with_data, input [31:0] data,
                    input [11:0] byte_count, input [6:0] lower_addr, input [15:0] completer);
        reg got;
        begin
            tx_wait(2000, got);
            if (!got) begin
                errors = errors + 1;
                $display("[%0t] ERROR: no completion for tag %h", $time, tag);
            end else begin
                if (t0[7:0] != ((with_data ? 8'h4A : 8'h0A) | {7'd0, cpl_lk})) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: tag %h fmt/type %h", $time, tag, t0[7:0]);
                end
                if (t1[23:16] != tag) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: tag %h got %h", $time, tag, t1[23:16]);
                end
                if ({t1[7:0], t1[15:8]} != RC_ID) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: tag %h requester id %h", $time, tag, {t1[7:0], t1[15:8]});
                end
                if (t0[55:53] != status) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: tag %h status %b expected %b", $time, tag, t0[55:53], status);
                end
                if ({t0[51:48], t0[63:56]} != byte_count) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: tag %h byte count %0d expected %0d", $time, tag, {t0[51:48], t0[63:56]}, byte_count);
                end
                if (t1[30:24] != lower_addr) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: tag %h lower address %h expected %h", $time, tag, t1[30:24], lower_addr);
                end
                if ({t0[39:32], t0[47:40]} != completer) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: tag %h completer id %h expected %h", $time, tag, {t0[39:32], t0[47:40]}, completer);
                end
                if (with_data && t1[63:32] != data) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: tag %h data %h expected %h", $time, tag, t1[63:32], data);
                end
                if (t_len != 2 || t_half != !with_data) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: tag %h completion length %0d half %b", $time, tag, t_len, t_half);
                end
            end
        end
    endtask

    task expect_msg(input [7:0] code, input [2:0] route, input [15:0] requester);
        reg got;
        begin
            tx_wait(2000, got);
            if (!got) begin
                errors = errors + 1;
                $display("[%0t] ERROR: no message %h", $time, code);
            end else begin
                if (t0[7:0] != {3'b001, 2'b10, route} || t0[63:56] != code ||
                    {t0[39:32], t0[47:40]} != requester || t_len != 2 || t_half) begin
                    errors = errors + 1;
                    $display("[%0t] ERROR: message %h got %h", $time, code, t0);
                end else begin
                    $display("[%0t]   message %h sent, requester %h", $time, code, requester);
                end
            end
        end
    endtask

    task expect_no_tx(input integer cycles);
        reg got;
        begin
            tx_wait(cycles, got);
            if (got) begin
                errors = errors + 1;
                $display("[%0t] ERROR: unexpected TLP %h", $time, t0);
            end
        end
    endtask

    reg [31:0] rd_val;

    task cfg_read(input [9:0] regnum, output [31:0] value);
        reg got;
        begin
            cfg_rd(8'd3, 3'd0, regnum, 8'h55);
            tx_wait(2000, got);
            if (!got || t0[7:0] != 8'h4A) begin
                errors = errors + 1;
                $display("[%0t] ERROR: config read %h failed", $time, regnum);
                value = 32'hxxxx_xxxx;
            end else begin
                value = t1[63:32];
            end
        end
    endtask

    task cfg_write(input [9:0] regnum, input [3:0] be, input [31:0] data);
        reg got;
        begin
            cfg_wr(8'd3, 3'd0, regnum, be, data, 8'h66);
            tx_wait(2000, got);
            if (!got || t0[7:0] != 8'h0A || t0[55:53] != 3'b000) begin
                errors = errors + 1;
                $display("[%0t] ERROR: config write %h failed", $time, regnum);
            end
        end
    endtask

    task check(input [255:0] what, input [31:0] got, input [31:0] expected);
        begin
            if (got !== expected) begin
                errors = errors + 1;
                $display("[%0t] ERROR: %0s = %h, expected %h", $time, what, got, expected);
            end
        end
    endtask

    // AER (100h): Uncorrectable (104h) and Correctable Error Status (110h)
    task aer_check(input [255:0] what, input [31:0] ue, input [31:0] ce);
        reg [31:0] v;
        begin
            cfg_read(10'h041, v);
            if (v !== ue) begin
                errors = errors + 1;
                $display("[%0t] ERROR: %0s: Uncorrectable Error Status %h, expected %h", $time, what, v, ue);
            end
            cfg_read(10'h044, v);
            if (v !== ce) begin
                errors = errors + 1;
                $display("[%0t] ERROR: %0s: Correctable Error Status %h, expected %h", $time, what, v, ce);
            end
        end
    endtask

    // ... both cleared: a 1 written to every bit (RW1C)
    task aer_clear;
        begin
            cfg_write(10'h041, 4'b1111, 32'hFFFF_FFFF);
            cfg_write(10'h044, 4'b1111, 32'hFFFF_FFFF);
        end
    endtask

    task wait_cycles(input integer n);
        begin
            repeat (n) @(posedge clk);
        end
    endtask

    task wait_app(input integer count, input integer limit);
        integer t;
        begin
            t = 0;
            while ((app_wr < count || app_seen < app_wr) && t < limit) begin
                @(posedge clk);
                t = t + 1;
            end
        end
    endtask

    task wait_credit(input is_np, input integer need_data);
        integer lim_h;
        integer lim_d;
        integer con_h;
        integer con_d;
        integer t;
        reg     ok;
        begin
            t  = 0;
            ok = 1'b0;
            while (!ok && t < 20000) begin
                if (is_np) begin
                    lim_h = (upd_cnt[FC_NP] > 0) ? upd_hdr[FC_NP]  : INIT_NPH;
                    lim_d = (upd_cnt[FC_NP] > 0) ? upd_data[FC_NP] : INIT_NPD;
                    con_h = exp_np_hdr  - INIT_NPH;
                    con_d = exp_np_data - INIT_NPD;
                end else begin
                    lim_h = (upd_cnt[FC_P] > 0) ? upd_hdr[FC_P]  : INIT_PH;
                    lim_d = (upd_cnt[FC_P] > 0) ? upd_data[FC_P] : INIT_PD;
                    con_h = exp_p_hdr  - INIT_PH;
                    con_d = exp_p_data - INIT_PD;
                end
                ok = (((lim_h - con_h) % 256 + 256) % 256 >= 1) &&
                     (((lim_d - con_d) % 4096 + 4096) % 4096 >= need_data);
                if (!ok) begin
                    @(posedge clk);
                    t = t + 1;
                end
            end
            if (!ok) begin
                errors = errors + 1;
                $display("[%0t] ERROR: no receive credits advertised by the TL", $time);
            end
        end
    endtask

    task link_up(input [7:0] cplh, input [11:0] cpld);
        begin
            #1ns dl_state = DL_INITFC1;
            rx_dllp(DLLP_INITFC1, FC_P,   8'd32, 12'd256);
            rx_dllp(DLLP_INITFC1, FC_NP,  8'd16, 12'd16);
            rx_dllp(DLLP_INITFC1, FC_CPL, cplh,  cpld);
            wait_cycles(4);
            #1ns dl_up = 1'b1;
            dl_state = DL_INITFC2;
            rx_dllp(DLLP_INITFC2, FC_P,   8'd32, 12'd256);
            rx_dllp(DLLP_INITFC2, FC_NP,  8'd16, 12'd16);
            rx_dllp(DLLP_INITFC2, FC_CPL, cplh,  cpld);
            #1ns dl_state = DL_ACTIVE;
            wait_cycles(4);
        end
    endtask

    integer n;
    integer m;
    integer walk;     // Step 3: the extended capabilities
    reg [31:0] aer_ue_seen;  // Step 20: AER's status before DL_Down
    reg [31:0] aer_ce_seen;
    integer seed;
    reg [31:0] rnd_main;
    reg [31:0] rnd_ready;

    function [31:0] xorshift;
        input [31:0] x;
        reg   [31:0] y;
        begin
            y = x ^ (x << 13);
            y = y ^ (y >> 17);
            xorshift = y ^ (y << 5);
        end
    endfunction
    integer op_len;
    integer op_addr;
    integer rd_cnt;
    integer cpl_ok;
    reg     stress;
    integer q_kept;  // Step 24
    integer q_bad;
    integer q_last;

    // after the declarations it reads (IEEE 1800-2023 6.5)
    always @(posedge clk) begin
        if (stress) begin
            rnd_ready    = xorshift(rnd_ready);
            app_rx_ready <= (rnd_ready % 3) != 0;
        end
    end

    reg [31:0] shadow    [0:1023];
    reg [31:0] exp_rd    [0:127][0:7];
    integer    exp_rdlen [0:127];
    integer    exp_rdaddr [0:127];
    integer    rd_done;
    integer    overlap;
    integer    kk;
    integer    bad_dw;

    task collect_reads;
        reg rgot;
        begin
            while (rd_done < rd_cnt) begin
                tx_wait(5000, rgot);
                if (rgot && t0[7:0] == 8'h4A && t1[23:16] == 8'h80 + rd_done && t0[31:24] == exp_rdlen[rd_done]) begin
                    bad_dw = 0;
                    for (kk = 0; kk < exp_rdlen[rd_done]; kk = kk + 1) begin
                        if (((kk + 3) % 2 ? tx_fifo_words[(tx_rd - 1) % 64][(kk + 3) / 2][63:32]
                                          : tx_fifo_words[(tx_rd - 1) % 64][(kk + 3) / 2][31:0]) != exp_rd[rd_done][kk]) begin
                            bad_dw = bad_dw + 1;
                        end
                    end
                    if (bad_dw == 0) cpl_ok = cpl_ok + 1;
                    else $display("[%0t] ERROR: read %0d returned %0d wrong DWs", $time, rd_done, bad_dw);
                end else begin
                    $display("[%0t] ERROR: read %0d completion missing or wrong header %h %h", $time, rd_done, t0, t1);
                end
                rd_done = rd_done + 1;
            end
        end
    endtask
    integer seen_mwr;
    integer seen_cpl;
    integer base_app;
    reg     got;

    initial begin
        errors            = 0;
        reset             = 1'b1;
        dl_up             = 1'b0;
        dl_state          = DL_INACTIVE;
        tl_rx_data        = {DATA_WIDTH{1'b0}};
        tl_rx_tlp_valid   = 1'b0;
        tl_rx_tlp_last    = 1'b0;
        tl_rx_hdr_credit  = 8'd0;
        tl_rx_data_credit = 12'd0;
        tl_dl_err         = '0;
        tl_rx_update_type = 2'd0;
        tl_rx_packet_type = 2'd0;
        tl_rx_dllp_valid  = 1'b0;
        app_rx_ready      = 1'b1;
        app_auto          = 1'b1;
        ack_delay         = 12;
        ack_hold          = 1'b0;
        tx_rd             = 0;
        atx_wr            = 0;
        rx_no_count       = 1'b0;
        stress            = 1'b0;
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        rnd_main          = 32'h9E37_79B9 ^ seed;
        rnd_ready         = 32'h85EB_CA6B ^ seed;
        exp_p_hdr         = INIT_PH;
        exp_p_data        = INIT_PD;
        exp_np_hdr        = INIT_NPH;
        exp_np_data       = INIT_NPD;
        for (n = 0; n < 1024; n = n + 1) app_mem[n] = 32'h0;
        repeat (5) @(posedge clk);
        reset = 1'b0;
        repeat (5) @(posedge clk);

        $display("=== Step 1: flow control init and first configuration read ===");
        link_up(8'd0, 12'd0);
        cfg_rd(8'd0, 3'd0, 10'h000, 8'h01);
        expect_cpl(8'h01, 3'b000, 1'b1, {DEVICE_ID, VENDOR_ID}, 12'd4, 7'd0, 16'h0000);

        $display("=== Step 2: bus number capture, BAR0 sizing and assignment ===");
        cfg_wr(8'd3, 3'd0, 10'h004, 4'b1111, 32'hFFFF_FFFF, 8'h02);
        expect_cpl(8'h02, 3'b000, 1'b0, 32'h0, 12'd4, 7'd0, 16'h0300);
        check("cfg_bus_number", cfg_bus_number, 32'd3);
        cfg_read(10'h004, rd_val);
        check("BAR0 size mask", rd_val, ~((32'd1 << BAR0_SIZE_BITS) - 32'd1));
        cfg_write(10'h004, 4'b1111, BAR0);
        cfg_read(10'h004, rd_val);
        check("BAR0", rd_val, BAR0);
        // BAR2 and BAR3: 64-bit prefetchable with BAR2_PF (type bits 1100b), else
        // BAR2 32-bit or 0 and BAR3 0. Left at 0
        cfg_write(10'h006, 4'b1111, 32'hFFFF_FFFF);
        cfg_read(10'h006, rd_val);
        check("BAR2 size mask", rd_val, PLUS_BAR2_BURSTPIO ? ~((32'd1 << BAR2_SIZE_BITS) - 32'd1) | (BAR2_PF ? 32'hC : 32'h0) : 32'h0);
        cfg_write(10'h007, 4'b1111, 32'hFFFF_FFFF);
        cfg_read(10'h007, rd_val);
        check("BAR3 size mask", rd_val, BAR2_PF ? 32'hFFFF_FFFF : 32'h0);
        cfg_write(10'h006, 4'b1111, 32'h0);
        cfg_write(10'h007, 4'b1111, 32'h0);

        $display("=== Step 3: capability list ===");
        cfg_read(10'h001, rd_val);
        check("Status.CapList", rd_val[20], 1'b1);
        cfg_read(10'h00D, rd_val);
        check("Capabilities Pointer", rd_val[7:0], 8'h40);
        cfg_read(10'h010, rd_val);
        check("PM cap id/next", rd_val[15:0], 16'h5001);
        check("PM version", rd_val[18:16], 3'b011);
        cfg_read(10'h014, rd_val);
        check("PCIe cap id/next", rd_val[15:0], 16'h9010);
        check("PCIe cap version/type", rd_val[23:16], 8'h02);
        cfg_read(10'h024, rd_val);
        check("MSI cap id/next, 64-bit, 1 vector, off", rd_val, 32'h0080_A005);
        cfg_read(10'h028, rd_val);
        // revision 4, 16 bytes; 5 and 24 bytes with the error injection's 2 DWs
        check("Vendor-Specific cap: revision, length, last, id", rd_val,
              PLUS_ERR_INJ ? 32'h0518_0009 : 32'h0410_0009);
        // the link counters, two a DW at A4h to ACh (regnum 29h to 2Bh)
        for (int i = 0; i < 3; i++) begin
            cfg_read(10'(10'h029 + i), rd_val);
            check("link counters: a DW", rd_val, LINK_CNT[32*i+:32]);
        end
        cfg_read(10'h02C, rd_val);
        check("link counters: nothing past them", rd_val, 32'h0);  // or injection off
        check("link counters: none cleared by a read", clr_seen, 5'b00000);
        cfg_write(10'h029, 4'b0010, 32'h0);
        check("link counters: A4h [15:0], Code", clr_seen, 5'b00001);
        cfg_write(10'h028, 4'b1111, 32'h0);
        cfg_write(10'h02E, 4'b1111, 32'h0);
        check("link counters: a write past them or to the header clears none", clr_seen, 5'b00001);
        cfg_write(10'h02A, 4'b1000, 32'h0);
        check("link counters: A8h [31:16], Replay timeouts", clr_seen, 5'b01001);
        cfg_write(10'h02B, 4'b1100, 32'h0);
        check("link counters: ACh [31:16] holds none", clr_seen, 5'b01001);
        cfg_write(10'h02B, 4'b0001, 32'h0);
        cfg_write(10'h029, 4'b1000, 32'h0);
        cfg_write(10'h02A, 4'b0001, 32'h0);
        check("link counters: each one", clr_seen, 5'b11111);
        cfg_read(10'h015, rd_val);
        check("DevCap MPS", rd_val[2:0], 3'(PCIE_MPS_SZ));
        check("DevCap RBER", rd_val[15], 1'b1);
        cfg_read(10'h016, rd_val);
        check("DevCtl reset value", rd_val[15:0], 16'h2810);
        // Device Control through trn_compat, as LitePCIe's DMA reads it:
        // MRRS 1024 ([14:12] 011), MPS 256 ([7:5] 001), then back
        check("trn_compat cfg_dcommand reset", compat_dcommand, 16'h2810);
        cfg_write(10'h016, 4'b0011, 32'h0000_3830);
        check("trn_compat cfg_dcommand MRRS, MPS", {compat_dcommand[14:12], compat_dcommand[7:5]}, 6'b011_001);
        cfg_write(10'h016, 4'b0011, 32'h0000_2810);
        check("trn_compat cfg_dcommand back", compat_dcommand, 16'h2810);
        // MPS 512, more than we support at 256: the register keeps it, the core uses ours (U2)
        cfg_write(10'h016, 4'b0011, 32'h0000_2850);
        cfg_read(10'h016, rd_val);
        check("DevCtl MPS 512 written", rd_val[7:5], 3'b010);
        check("MPS 512: the core's is MPS Supported (U2)", compat_dcommand[7:5], 3'(pcie_mps_cap(SZ_512B)));
        cfg_write(10'h016, 4'b0011, 32'h0000_2810);
        cfg_read(10'h017, rd_val);
        check("LinkCap speed/width", rd_val[9:0], 10'h011);
        check("LinkCap ASPM", rd_val[11:10], 2'b00);
        cfg_read(10'h018, rd_val);
        check("LinkSta speed/width", rd_val[25:16], 10'h011);
        // the extended capability list, walked as Linux does (pci_find_ext_capability):
        // AER at 100h, the last one
        walk = 0;
        for (n = 10'h040; n != 0 && walk < 8; walk = walk + 1) begin
            cfg_read(10'(n), rd_val);
            if (rd_val[15:0] == 16'h0001) break;
            n = rd_val[31:22];
        end
        check("AER found at 100h", n, 10'h040);
        check("AER header: ID 0001h, version 1h, next 000h", rd_val, 32'h0001_0001);
        aer_check("AER: no error yet", 32'h0, 32'h0);

        $display("=== Step 4: memory read while Memory Space is disabled ===");
        mem_rd(BAR0 + 32'h10, 1, 8'h04, 4'b1111, 4'b0000);
        expect_cpl(8'h04, 3'b001, 1'b0, 32'h0, 12'd4, 7'h10, 16'h0300);
        // a non-posted UR: Advisory Non-Fatal (6.2.3.2.4.1), the correctable
        // way with AER (Figure 6-2): UR Detected and Correctable Error Detected,
        // no Non-Fatal. AER: Advisory Non-Fatal; it is masked, so no UR bit
        cfg_read(10'h016, rd_val);
        check("DevSta after advisory UR", rd_val[19:16], 4'b1001);
        aer_check("advisory UR", 32'h0, 32'h0000_2000);
        cfg_write(10'h016, 4'b0100, 32'h0009_0000);
        cfg_read(10'h016, rd_val);
        check("DevSta UR, Correctable cleared", rd_val[19:16], 4'b0000);

        $display("=== Step 5: memory writes and reads through the application ===");
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        check("cfg_memory_enable", cfg_memory_enable, 1'b1);
        check("cfg_bus_master_enable", cfg_bus_master_enable, 1'b1);
        check("trn_compat cfg_command", compat_command[2:0], 3'b110);
        base_app = app_wr;
        mem_wr(BAR0 + 32'h10, 1, 32'hDEAD_BEEF);
        wait_app(base_app + 1, 200);
        check("app MWr received", app_wr, base_app + 1);
        check("app BAR hit", app_bar[base_app % APP_SLOTS], 6'b000001);
        check("app BAR hit on m_axis_rx tuser", app_tuser_bar[base_app % APP_SLOTS], 7'b0000001);
        check("app MWr not poisoned", app_fwd[base_app % APP_SLOTS], 1'b0);
        check("app memory", app_mem[4], 32'hDEAD_BEEF);
        mem_rd(BAR0 + 32'h10, 1, 8'h05, 4'b1111, 4'b0000);
        tx_wait(2000, got);
        check("CplD from app", got, 1'b1);
        check("CplD fmt/type", t0[7:0], 8'h4A);
        check("CplD tag", t1[23:16], 8'h05);
        check("CplD data", t1[63:32], 32'hDEAD_BEEF);
        check("CplD length", t_len, 2);
        mem_wr(BAR0 + 32'h20, 4, 32'h1122_3344);
        mem_rd(BAR0 + 32'h20, 4, 8'h06, 4'b1111, 4'b1111);
        tx_wait(2000, got);
        check("CplD 4DW", got, 1'b1);
        check("CplD 4DW length field", t0[31:24], 8'd4);
        check("CplD 4DW data0", t1[63:32], 32'h1122_3344);
        check("CplD 4DW data1", t2[31:0], 32'h1223_3445);
        check("CplD 4DW data2", t2[63:32], 32'h1324_3546);
        check("CplD 4DW words/half", {t_len[3:0], t_half}, {4'd4, 1'b1});
        mem_rd64(BAR0 + 32'h10, 1, 8'h07);
        tx_wait(2000, got);
        check("CplD for 64-bit MRd", got, 1'b1);
        check("CplD for 64-bit MRd data", t1[63:32], 32'hDEAD_BEEF);

        $display("=== Step 6: unsupported requests that need a completion ===");
        mem_rd(BAR0_END + 32'h4, 2, 8'h08, 4'b1110, 4'b0011);
        expect_cpl(8'h08, 3'b001, 1'b0, 32'h0, 12'd5, 7'h05, 16'h0300);
        cfg_rd(8'd3, 3'd1, 10'h000, 8'h09);
        expect_cpl(8'h09, 3'b001, 1'b0, 32'h0, 12'd4, 7'd0, 16'h0300);
        tlp_dw[0] = dw0(3'b000, 5'b00101, 3'd0, 1'b0, 1'b0, 2'b00, 10'd1);
        tlp_dw[1] = dw_req(RC_ID, 8'h0A, 4'b0000, 4'b1111);
        tlp_dw[2] = dw_cfg(8'd4, 5'd0, 3'd0, 10'h000);
        tlp_ndw   = 3;
        rx_send;
        expect_cpl(8'h0A, 3'b001, 1'b0, 32'h0, 12'd4, 7'd0, 16'h0300);
        tlp_dw[0] = dw0(3'b000, 5'b00010, 3'd0, 1'b0, 1'b0, 2'b00, 10'd1);
        tlp_dw[1] = dw_req(RC_ID, 8'h0B, 4'b0000, 4'b1111);
        tlp_dw[2] = dw_addr(32'h0000_1000);
        tlp_ndw   = 3;
        rx_send;
        expect_cpl(8'h0B, 3'b001, 1'b0, 32'h0, 12'd4, 7'd0, 16'h0300);
        tlp_dw[0] = dw0(3'b000, 5'b00001, 3'd0, 1'b0, 1'b0, 2'b00, 10'd1);
        tlp_dw[1] = dw_req(RC_ID, 8'h0C, 4'b0000, 4'b1111);
        tlp_dw[2] = dw_addr(BAR0 + 32'h10);
        tlp_ndw   = 3;
        rx_send;
        cpl_lk = 1'b1;
        expect_cpl(8'h0C, 3'b001, 1'b0, 32'h0, 12'd4, 7'h10, 16'h0300);
        cpl_lk = 1'b0;
        tlp_dw[0] = dw0(3'b010, 5'b01100, 3'd0, 1'b0, 1'b0, 2'b00, 10'd1);
        tlp_dw[1] = dw_req(RC_ID, 8'h0D, 4'b0000, 4'b1111);
        tlp_dw[2] = dw_addr(BAR0 + 32'h10);
        tlp_dw[3] = 32'h0000_0001;
        tlp_ndw   = 4;
        rx_send;
        expect_cpl(8'h0D, 3'b001, 1'b0, 32'h0, 12'd4, 7'd0, 16'h0300);
        cfg_read(10'h016, rd_val);
        check("DevSta after advisory URs", rd_val[19:16], 4'b1001);
        cfg_write(10'h016, 4'b0100, 32'h0009_0000);

        $display("=== Step 7: posted unsupported requests and ERR_NONFATAL ===");
        base_app = app_wr;
        mem_wr(BAR0_END, 1, 32'h0BAD_0BAD);
        expect_no_tx(100);
        check("app untouched by MWr miss", app_wr, base_app);
        cfg_read(10'h016, rd_val);
        check("DevSta UR+NonFatal", rd_val[19:16], 4'b1010);
        // AER: the UR bit; the first error since power-up (First Error Pointer)
        aer_check("posted UR", 32'h0010_0000, 32'h0000_2000);
        cfg_read(10'h046, rd_val);
        check("AER First Error Pointer: UR", rd_val, 32'd20);
        cfg_write(10'h016, 4'b0001, 32'h0000_000A);
        mem_wr(BAR0_END, 1, 32'h0BAD_0BAD);
        expect_msg(8'h31, 3'b000, 16'h0300);
        cfg_write(10'h016, 4'b0100, 32'h000F_0000);
        cfg_read(10'h016, rd_val);
        check("DevSta cleared", rd_val[19:16], 4'b0000);

        $display("=== Step 8: malformed TLPs and ERR_FATAL ===");
        tlp_dw[0] = dw0(3'b000, 5'b00100, 3'd0, 1'b0, 1'b0, 2'b00, 10'd2);
        tlp_dw[1] = dw_req(RC_ID, 8'h0E, 4'b1111, 4'b1111);
        tlp_dw[2] = dw_cfg(8'd3, 5'd0, 3'd0, 10'h000);
        tlp_ndw   = 3;
        rx_send;
        expect_no_tx(100);
        cfg_read(10'h016, rd_val);
        check("DevSta Fatal", rd_val[19:16], 4'b0100);
        cfg_write(10'h016, 4'b0101, 32'h0004_000E);
        tlp_dw[0] = dw0(3'b010, 5'b00000, 3'd0, 1'b0, 1'b0, 2'b00, 10'd2);
        tlp_dw[1] = dw_req(RC_ID, 8'h00, 4'b1111, 4'b1111);
        tlp_dw[2] = dw_addr(BAR0 + 32'h40);
        tlp_dw[3] = 32'h1111_1111;
        tlp_ndw   = 4;
        rx_send;
        expect_msg(8'h33, 3'b000, 16'h0300);
        tlp_dw[0] = dw0(3'b000, 5'b11011, 3'd0, 1'b0, 1'b0, 2'b00, 10'd1);
        tlp_dw[1] = dw_req(RC_ID, 8'h0F, 4'b0000, 4'b1111);
        tlp_dw[2] = 32'h0;
        tlp_ndw   = 3;
        rx_send;
        expect_msg(8'h33, 3'b000, 16'h0300);
        // over Max_Payload_Size 128: Malformed; the same MWr at 256: to the SOC
        mem_wr(BAR0 + 32'h400, 64, 32'h2560_0000);
        expect_msg(8'h33, 3'b000, 16'h0300);
        cfg_write(10'h016, 4'b0101, 32'h0004_0020);
        base_app = app_wr;
        mem_wr(BAR0 + 32'h400, 64, 32'h2560_0000);
        wait_app(base_app + 1, 500);
        check("256-byte MWr delivered", app_wr, base_app + 1);
        wait_cycles(100);
        check("256-byte MWr, first DW", app_mem[10'h100], 32'h2560_0000);
        check("256-byte MWr, last DW", app_mem[10'h13F], 32'h649F_3F3F);
        cfg_read(10'h016, rd_val);
        check("DevSta after the 256-byte MWr", rd_val[19:16], 4'b0000);
        // longer than any TLP we take, as the DLL now hands on any with a good
        // LCRC (3.5.3.1): a MWr of Length 2 with 600 bytes on the wire, and one
        // of 1024 DWs (4 KB, past our credits too): Malformed or Receiver
        // Overflow, Fatal, dropped (2.2.2, 2.3, 2.6.1.2); then one that fits
        // still gets through
        base_app  = app_wr;
        tlp_dw[0] = dw0(3'b010, 5'b00000, 3'd0, 1'b0, 1'b0, 2'b00, 10'd2);
        tlp_dw[1] = dw_req(RC_ID, 8'h00, 4'b1111, 4'b1111);
        tlp_dw[2] = dw_addr(BAR0 + 32'h40);
        for (n = 3; n < 153; n = n + 1) tlp_dw[n] = 32'h600B_0000 + n;
        tlp_ndw   = 153;
        rx_send;
        expect_no_tx(100);  // Fatal Error Reporting Enable is off now: no message
        cfg_read(10'h016, rd_val);
        check("DevSta Fatal after a 600-byte MWr of Length 2", rd_val[19:16], 4'b0100);
        cfg_write(10'h016, 4'b0101, 32'h0004_0000);
        tlp_dw[0] = dw0(3'b010, 5'b00000, 3'd0, 1'b0, 1'b0, 2'b00, 10'd0);  // 1024 DWs
        for (n = 3; n < 1027; n = n + 1) tlp_dw[n] = 32'h4096_0000 + n;
        tlp_ndw   = 1027;
        rx_no_count = 1'b1;  // past the credits: Receiver Overflow, not counted
        rx_send;
        rx_no_count = 1'b0;
        expect_no_tx(100);
        cfg_read(10'h016, rd_val);
        check("DevSta Fatal after a 4 KB MWr", rd_val[19:16], 4'b0100);
        cfg_write(10'h016, 4'b0101, 32'h0004_0000);
        check("the long MWrs not delivered", app_wr, base_app);
        check("... nor written", (app_mem[10'h010] == 32'h600B_0003 || app_mem[10'h010] == 32'h4096_0003) ? 1 : 0, 0);
        mem_wr(BAR0 + 32'h40, 1, 32'h0600_0B0B);
        wait_app(base_app + 1, 500);
        check("a MWr after them delivered", app_wr, base_app + 1);

        $display("=== Step 9: messages ===");
        msg(8'h19, 3'b011, 1'b0, 32'h0);
        expect_msg(8'h1B, 3'b101, 16'h0300);
        msg(8'h50, 3'b100, 1'b1, 32'h0000_01FA);
        wait_cycles(20);
        cfg_read(10'h015, rd_val);
        check("Captured Slot Power Limit", rd_val[27:18], 10'h1FA);
        msg(8'h7F, 3'b100, 1'b0, 32'h0);
        msg(8'h00, 3'b011, 1'b0, 32'h0);
        expect_no_tx(100);
        cfg_read(10'h016, rd_val);
        check("DevSta after ignored messages", rd_val[19:16], 4'b0000);
        msg(8'h7E, 3'b100, 1'b0, 32'h0);
        wait_cycles(20);
        cfg_read(10'h016, rd_val);
        check("DevSta after Vendor_Defined Type 0", rd_val[19:16], 4'b1010);
        cfg_write(10'h016, 4'b0100, 32'h000F_0000);

        $display("=== Step 10: poisoned configuration write ===");
        cfg_read(10'h00F, rd_val);
        check("Interrupt Line before", rd_val[7:0], 8'h00);
        tlp_dw[0] = dw0(3'b010, 5'b00100, 3'd0, 1'b0, 1'b1, 2'b00, 10'd1);
        tlp_dw[1] = dw_req(RC_ID, 8'h10, 4'b0000, 4'b0001);
        tlp_dw[2] = dw_cfg(8'd5, 5'd0, 3'd0, 10'h00F);  // another bus: not taken
        tlp_dw[3] = 32'h0000_00AA;
        tlp_ndw   = 4;
        rx_send;
        expect_cpl(8'h10, 3'b001, 1'b0, 32'h0, 12'd4, 7'd0, 16'h0300);
        check("poisoned CfgWr: bus kept", cfg_bus_number, 32'd3);
        cfg_read(10'h00F, rd_val);
        check("Interrupt Line not written", rd_val[7:0], 8'h00);
        cfg_read(10'h001, rd_val);
        check("Status.DetectedParityError", rd_val[31], 1'b1);
        cfg_write(10'h001, 4'b1000, 32'h8000_0000);
        cfg_read(10'h001, rd_val);
        check("Status.DetectedParityError cleared", rd_val[31], 1'b0);

        $display("=== Step 11: UpdateFC for received credits ===");
        wait_cycles(20);
        check_updatefc;

        $display("=== Step 12: ordering, non-posted waits for earlier posted ===");
        app_rx_ready <= 1'b0;
        base_app = app_wr;
        mem_wr(BAR0 + 32'h80, 2, 32'h5555_AAAA);
        cfg_rd(8'd3, 3'd0, 10'h000, 8'h11);
        expect_no_tx(200);
        app_rx_ready <= 1'b1;
        expect_cpl(8'h11, 3'b000, 1'b1, {DEVICE_ID, VENDOR_ID}, 12'd4, 7'd0, 16'h0300);
        check("posted delivered before the read completed", app_wr, base_app + 1);

        $display("=== Step 13: ordering, posted passes a blocked non-posted ===");
        app_rx_ready <= 1'b0;
        base_app = app_wr;
        mem_rd(BAR0 + 32'h80, 1, 8'h12, 4'b1111, 4'b0000);
        msg(8'h50, 3'b100, 1'b1, 32'h0000_0123);
        wait_cycles(50);
        check("posted message passed the blocked read", dut.u_cfg_space.sspl_value, 8'h23);
        check("read still waiting for the application", app_wr, base_app);
        app_rx_ready <= 1'b1;
        tx_wait(2000, got);
        check("CplD for the blocked read", t1[63:32], 32'h5555_AAAA);

        $display("=== Step 14: receiver overflow ===");
        app_rx_ready <= 1'b0;
        base_app = app_wr;
        // 8 DWs: 6 beats, more than the TL's output and trn_compat hold, so no
        // MemWr leaves the queue while the user is not ready
        for (n = 0; n < INIT_PH + 1; n = n + 1) begin
            rx_no_count = (n == INIT_PH);
            mem_wr(BAR0 + 32'h100 + n * 32, 8, 32'hC000_0000 + n);
        end
        rx_no_count = 1'b0;
        wait_cycles(20);
        app_rx_ready <= 1'b1;
        wait_app(base_app + INIT_PH, 500);
        wait_cycles(50);
        check("posted TLPs accepted up to the credit limit", app_wr - base_app, INIT_PH);
        cfg_read(10'h016, rd_val);
        check("DevSta Fatal after overflow", rd_val[18], 1'b1);
        cfg_write(10'h016, 4'b0100, 32'h000F_0000);

        $display("=== Step 15: TLP with digest ===");
        tlp_dw[0] = dw0(3'b000, 5'b00100, 3'd0, 1'b1, 1'b0, 2'b00, 10'd1);
        tlp_dw[1] = dw_req(RC_ID, 8'h13, 4'b0000, 4'b1111);
        tlp_dw[2] = dw_cfg(8'd3, 5'd0, 3'd0, 10'h000);
        tlp_dw[3] = 32'h1234_5678;
        tlp_ndw   = 4;
        rx_send;
        expect_cpl(8'h13, 3'b000, 1'b1, {DEVICE_ID, VENDOR_ID}, 12'd4, 7'd0, 16'h0300);

        $display("=== Step 16: completion forwarded to the application ===");
        base_app = app_wr;
        tlp_dw[0] = dw0(3'b010, 5'b01010, 3'd0, 1'b0, 1'b0, 2'b00, 10'd1);
        tlp_dw[1] = {8'h04, 8'h00, RC_ID[7:0], RC_ID[15:8]};
        tlp_dw[2] = {8'h00, 8'h21, 8'h00, 8'h03};
        tlp_dw[3] = 32'hCAFE_0001;
        tlp_ndw   = 4;
        rx_send;
        wait_app(base_app + 1, 200);
        check("completion delivered to the application", app_wr, base_app + 1);
        check("completion bar hit", app_bar[base_app % APP_SLOTS], 6'b000000);
        check("completion bar hit on m_axis_rx tuser", app_tuser_bar[base_app % APP_SLOTS], 7'b0000000);
        check("completion not poisoned", app_fwd[base_app % APP_SLOTS], 1'b0);
        tlp_dw[0] = dw0(3'b010, 5'b01010, 3'd0, 1'b0, 1'b1, 2'b00, 10'd1);
        tlp_dw[1] = {8'h04, 8'h00, RC_ID[7:0], RC_ID[15:8]};
        tlp_dw[2] = {8'h00, 8'h22, 8'h00, 8'h03};
        tlp_dw[3] = 32'hCAFE_0002;
        tlp_ndw   = 4;
        rx_send;
        wait_app(base_app + 2, 200);
        check("poisoned completion delivered to the application", app_wr, base_app + 2);
        check("poisoned completion: trn_rerrfwd 0, not supported", app_fwd[(base_app + 1) % APP_SLOTS], 1'b0);
        wait_cycles(5);

        $display("=== Step 17: D3hot disables memory space and bus mastering ===");
        cfg_write(10'h001, 4'b0011, 32'h0000_0007);
        cfg_read(10'h001, rd_val);
        check("I/O Space Enable hardwired 0 (nit 5)", rd_val[2:0], 3'b110);
        check("D0: Bus Master Enable in effect", cfg_bus_master_enable, 1'b1);
        cfg_write(10'h011, 4'b0001, 32'h0000_0003);
        check("cfg_power_state", cfg_power_state, 2'b11);
        check("D3hot: no Bus Master Enable in effect (U1)", cfg_bus_master_enable, 1'b0);
        cfg_read(10'h001, rd_val);
        check("D3hot: the Command register keeps Bus Master Enable", rd_val[2], 1'b1);
        mem_rd(BAR0 + 32'h10, 1, 8'h14, 4'b1111, 4'b0000);
        expect_cpl(8'h14, 3'b001, 1'b0, 32'h0, 12'd4, 7'h10, 16'h0300);
        cfg_write(10'h011, 4'b0001, 32'h0000_0002);
        check("D2 write ignored", cfg_power_state, 2'b11);
        cfg_write(10'h011, 4'b0001, 32'h0000_0000);
        check("back in D0", cfg_power_state, 2'b00);
        check("D0: Bus Master Enable in effect again", cfg_bus_master_enable, 1'b1);

        $display("=== Step 18: application request needs Bus Master Enable ===");
        // Without it a Posted Request of the SOC is not sent (7.5.1.1): it is
        // dropped at the head of the TX buffer, not held (S5: held, it held
        // the Completions behind it). 30 MWrs of 128 bytes (18 beats): none
        // goes out, the buffer drains, trn_bridge never holds the SOC back
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        n = wr_drops;
        for (m = 0; m < 30; m = m + 1) begin
            atx_mwr32(32'h8000_0000 + 128 * m, 32'h0000_0042 + m, 32'h4200_0000);
        end
        expect_no_tx(1500);
        check("MWrs without Bus Master Enable: all taken from the SOC", atx_rd, atx_wr);
        check("... and dropped: tx_free", tl_free, 9'd511);
        check("... each one flagged: wr_drop", wr_drops - n, 30);
        check("... trn_compat tbuf_av", trn_tbuf_av, 6'(511 / TRN_TLP_MAX_BEATS));
        cfg_wr(8'd3, 3'd0, 10'h001, 4'b0011, 32'h0000_0006, 8'h15);
        seen_mwr = 0;
        seen_cpl = 0;
        for (n = 0; n < 2; n = n + 1) begin
            tx_wait(500, got);
            if (got && t0[7:0] == 8'h40) seen_mwr = seen_mwr + 1;
            if (got && t0[7:0] == 8'h0A && t1[23:16] == 8'h15) seen_cpl = seen_cpl + 1;
        end
        check("no dropped MWr sent once Bus Master Enable is set", seen_mwr, 0);
        check("completion of the Command write", seen_cpl, 1);

        $display("=== Step 19: random traffic with application back-pressure ===");
        for (n = 0; n < 1024; n = n + 1) shadow[n] = app_mem[n];
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        tx_rd  = tx_wr;
        rd_cnt = 0;
        cpl_ok = 0;
        stress = 1'b1;
        rd_done = 0;
        for (n = 0; n < 80; n = n + 1) begin
            rnd_main = xorshift(rnd_main);
            op_len   = 1 + rnd_main % 8;
            rnd_main = xorshift(rnd_main);
            op_addr  = 32'h200 + 4 * (rnd_main % 120);
            rnd_main = xorshift(rnd_main);
            if (rnd_main[16]) begin
                overlap = 0;
                for (m = rd_done; m < rd_cnt; m = m + 1) begin
                    if (op_addr < exp_rdaddr[m] + 4 * exp_rdlen[m] && exp_rdaddr[m] < op_addr + 4 * op_len) overlap = 1;
                end
                if (overlap) collect_reads;
                wait_credit(1'b0, (op_len + 3) / 4);
                tlp_dw[0] = dw0(3'b010, 5'b00000, 3'd0, 1'b0, 1'b0, 2'b00, op_len[9:0]);
                tlp_dw[1] = dw_req(RC_ID, 8'h00, (op_len == 1) ? 4'b0000 : 4'b1111, 4'b1111);
                tlp_dw[2] = dw_addr(BAR0 + op_addr);
                for (m = 0; m < op_len; m = m + 1) begin
                    rnd_main = xorshift(rnd_main);
                    tlp_dw[3+m] = rnd_main;
                    shadow[(op_addr / 4 + m) % 1024] = tlp_dw[3+m];
                end
                tlp_ndw = 3 + op_len;
                rx_send;
            end else begin
                wait_credit(1'b1, 0);
                for (m = 0; m < op_len; m = m + 1) begin
                    exp_rd[rd_cnt][m] = shadow[(op_addr / 4 + m) % 1024];
                end
                exp_rdlen[rd_cnt]  = op_len;
                exp_rdaddr[rd_cnt] = op_addr;
                mem_rd(BAR0 + op_addr, op_len, 8'h80 + rd_cnt, 4'b1111, (op_len == 1) ? 4'b0000 : 4'b1111);
                rd_cnt = rd_cnt + 1;
            end
        end
        collect_reads;
        stress = 1'b0;
        app_rx_ready <= 1'b1;
        wait_cycles(50);
        check("random reads completed with the right data", cpl_ok, rd_cnt);
        m = 0;
        for (n = 0; n < 1024; n = n + 1) begin
            if (app_mem[n] !== shadow[n]) m = m + 1;
        end
        check("application memory matches all random writes", m, 0);
        $display("        %0d writes and %0d reads", 80 - rd_cnt, rd_cnt);

        wait_cycles(20);
        check_updatefc;

        $display("=== Step 20: DL_Down resets the TL, finite completion credits ===");
        // AER's status so far: Steps 7-14 made URs, Malformed TLPs and a
        // Receiver Overflow; the advisory URs set Advisory Non-Fatal
        cfg_read(10'h041, aer_ue_seen);
        cfg_read(10'h044, aer_ce_seen);
        check("AER before DL_Down: UR, Malformed, Receiver Overflow", aer_ue_seen & 32'h0016_0000, 32'h0016_0000);
        check("AER before DL_Down: Advisory Non-Fatal", aer_ce_seen, 32'h0000_2000);
        @(posedge clk);
        #1ns dl_up = 1'b0;
        dl_state = DL_INACTIVE;
        wait_cycles(10);
        exp_p_hdr   = INIT_PH;
        exp_p_data  = INIT_PD;
        exp_np_hdr  = INIT_NPH;
        exp_np_data = INIT_NPD;
        check("BAR0 reset by DL_Down", dut.tl_cfg.bar0_base, 32'h0);
        check("bus number reset by DL_Down", cfg_bus_number, 8'd0);
        link_up(8'd2, 12'd2);
        cfg_rd(8'd3, 3'd0, 10'h000, 8'h21);
        cfg_rd(8'd3, 3'd0, 10'h002, 8'h22);
        cfg_rd(8'd3, 3'd0, 10'h003, 8'h23);
        expect_cpl(8'h21, 3'b000, 1'b1, {DEVICE_ID, VENDOR_ID}, 12'd4, 7'd0, 16'h0000);
        expect_cpl(8'h22, 3'b000, 1'b1, 32'hFF00_0000, 12'd4, 7'd0, 16'h0000);
        expect_no_tx(300);
        rx_dllp(DLLP_UPDATEFC, FC_CPL, 8'd3, 12'd3);
        expect_cpl(8'h23, 3'b000, 1'b1, 32'h0000_0000, 12'd4, 7'd0, 16'h0000);
        wait_cycles(20);
        check("UpdateFC NPH after DL_Down", upd_hdr[FC_NP], exp_np_hdr % 256);
        check("UpdateFC NPD after DL_Down", upd_data[FC_NP], exp_np_data % 4096);

        $display("=== Step 21: DL_Down in the middle of a TLP on TRN RX ===");
        @(posedge clk);
        #1ns dl_up = 1'b0;
        dl_state = DL_INACTIVE;
        wait_cycles(10);
        link_up(8'd0, 12'd0);
        cfg_wr(8'd3, 3'd0, 10'h004, 4'b1111, BAR0, 8'h31);
        expect_cpl(8'h31, 3'b000, 1'b0, 32'h0, 12'd4, 7'd0, 16'h0300);
        cfg_wr(8'd3, 3'd0, 10'h001, 4'b0011, 32'h0000_0006, 8'h32);
        expect_cpl(8'h32, 3'b000, 1'b0, 32'h0, 12'd4, 7'd0, 16'h0300);
        base_app = app_wr;
        app_rx_ready <= 1'b0;
        mem_wr(BAR0 + 32'h200, 4, 32'h7777_0000);
        wait_cycles(30);
        check("TLP cut on TRN RX", trn_rx_mid, 1'b1);
        @(posedge clk);
        #1ns dl_up = 1'b0;
        dl_state = DL_INACTIVE;
        wait_cycles(10);
        app_rx_ready <= 1'b1;
        wait_cycles(30);
        link_up(8'd0, 12'd0);
        cfg_wr(8'd3, 3'd0, 10'h004, 4'b1111, BAR0, 8'h33);
        expect_cpl(8'h33, 3'b000, 1'b0, 32'h0, 12'd4, 7'd0, 16'h0300);
        cfg_wr(8'd3, 3'd0, 10'h001, 4'b0011, 32'h0000_0006, 8'h34);
        expect_cpl(8'h34, 3'b000, 1'b0, 32'h0, 12'd4, 7'd0, 16'h0300);
        mem_wr(BAR0 + 32'h300, 2, 32'h1111_2222);
        wait_app(base_app + 2, 300);
        check("SOC TLPs: the cut one gone, the next one", app_wr - base_app, 1);
        check("next TLP whole", app_len[base_app % APP_SLOTS], 3);
        check("next TLP data", word_dw(base_app % APP_SLOTS, 3), 32'h1111_2222);
        // AER is sticky (RW1CS, ROS): three DL_Downs since Step 20 kept it all
        aer_check("AER after DL_Down: sticky", aer_ue_seen, aer_ce_seen);
        cfg_read(10'h046, rd_val);
        check("FEP after DL_Down: sticky", rd_val, 32'd20);
        cfg_read(10'h016, rd_val);
        check("DevSta after DL_Down: cleared", rd_val[19:16], 4'b0000);
        // RW1C: a 0 keeps a bit, a 1 clears it, only under its byte enable
        cfg_write(10'h041, 4'b1011, 32'hFFFF_FFFF);
        cfg_write(10'h044, 4'b1101, 32'hFFFF_FFFF);
        aer_check("AER RW1C by byte enable", aer_ue_seen & 32'h00FF_0000, 32'h0000_2000);
        cfg_write(10'h041, 4'b1111, 32'hFFEF_FFFF);
        aer_check("AER RW1C: a 0 keeps", 32'h0010_0000 & aer_ue_seen, 32'h0000_2000);
        aer_clear;
        aer_check("AER cleared", 32'h0, 32'h0);

        // #13: Figure 6-2 (PCIe 2.1, 6.2.5) with AER
        $display("=== Step 22: poisoned MWr, DLL errors, ERR_COR and ERR_FATAL ===");
        aer_check("AER before Step 22", 32'h0, 32'h0);
        base_app  = app_wr;
        cfg_write(10'h016, 4'b0001, 32'h0000_0008);  // UR Reporting Enable only
        // a poisoned MWr to BAR0, built after the configuration writes (they use tlp_dw)
        tlp_dw[0] = dw0(3'b010, 5'b00000, 3'd0, 1'b0, 1'b1, 2'b00, 10'd1);
        tlp_dw[1] = dw_req(RC_ID, 8'h00, 4'b0000, 4'b1111);
        tlp_dw[2] = dw_addr(BAR0 + 32'h40);
        tlp_dw[3] = 32'h2222_3333;
        tlp_ndw   = 4;
        rx_send;
        expect_no_tx(100);
        check("poisoned MWr dropped", app_wr, base_app);
        cfg_read(10'h016, rd_val);
        check("DevSta poisoned MWr: Non-Fatal", rd_val[19:16], 4'b0010);
        aer_check("poisoned MWr: Poisoned TLP, not Advisory", 32'h0000_1000, 32'h0);
        cfg_read(10'h046, rd_val);
        check("AER First Error Pointer: Poisoned TLP", rd_val, 32'd12);
        aer_clear;
        cfg_read(10'h001, rd_val);
        check("Status.DPE after poisoned MWr", rd_val[31], 1'b1);
        cfg_write(10'h001, 4'b1000, 32'h8000_0000);
        cfg_write(10'h016, 4'b0001, 32'h0000_0002);  // Non-Fatal Reporting Enable only
        tlp_dw[0] = dw0(3'b010, 5'b00000, 3'd0, 1'b0, 1'b1, 2'b00, 10'd1);
        tlp_dw[1] = dw_req(RC_ID, 8'h00, 4'b0000, 4'b1111);
        tlp_dw[2] = dw_addr(BAR0 + 32'h40);
        tlp_dw[3] = 32'h2222_3333;
        tlp_ndw   = 4;
        rx_send;
        expect_msg(8'h31, 3'b000, 16'h0300);
        cfg_write(10'h016, 4'b0101, 32'h000F_0000);  // all reporting off, status cleared
        cfg_write(10'h001, 4'b1000, 32'h8000_0000);
        dl_error(6'b100000);                        // Receiver Error, ERR_COR off
        expect_no_tx(100);
        cfg_read(10'h016, rd_val);
        check("DevSta Correctable", rd_val[19:16], 4'b0001);
        cfg_write(10'h016, 4'b0100, 32'h0001_0000);
        cfg_read(10'h016, rd_val);
        check("DevSta Correctable cleared", rd_val[19:16], 4'b0000);
        cfg_write(10'h016, 4'b0001, 32'h0000_0001);  // Correctable Error Reporting Enable
        for (int b = 0; b < 5; b++) begin           // Receiver Error .. Replay Timer Timeout
            dl_error(6'b100000 >> b);
            expect_msg(8'h30, 3'b000, 16'h0300);
        end
        // AER: Receiver Error [0], Bad TLP [6], Bad DLLP [7], REPLAY_NUM Rollover [8],
        // Replay Timer Timeout [12]
        aer_check("the DLL's errors", 32'h0000_1000, 32'h0000_11C1);  // and the 2nd poisoned MWr
        aer_clear;
        cfg_write(10'h016, 4'b0101, 32'h000F_0004);  // Fatal Error Reporting Enable only
        dl_error(6'b000001);                        // Data Link Protocol Error
        expect_msg(8'h33, 3'b000, 16'h0300);
        cfg_read(10'h016, rd_val);
        check("DevSta Fatal: DL Protocol Error", rd_val[19:16], 4'b0100);
        aer_check("Data Link Protocol Error", 32'h0000_0010, 32'h0);
        dl_error(6'b010000);                        // Bad TLP, ERR_COR off
        expect_no_tx(100);
        cfg_write(10'h016, 4'b0101, 32'h000F_0005);  // ERR_COR and ERR_FATAL
        dl_error(6'b010001);                        // both at once: the Fatal first
        expect_msg(8'h33, 3'b000, 16'h0300);
        expect_msg(8'h30, 3'b000, 16'h0300);
        cfg_write(10'h016, 4'b0101, 32'h000F_0000);
        cfg_write(10'h001, 4'b0010, 32'h0000_0106);  // SERR# Enable alone
        dl_error(6'b010000);                        // Bad TLP: SERR# sends no ERR_COR
        expect_no_tx(100);
        dl_error(6'b000001);                        // Data Link Protocol Error: ERR_FATAL
        expect_msg(8'h33, 3'b000, 16'h0300);
        cfg_read(10'h001, rd_val);
        check("Status.SignaledSystemError", rd_val[30], 1'b1);
        cfg_write(10'h001, 4'b1110, 32'h4000_0006);  // SERR# off, Signaled System Error cleared
        cfg_write(10'h016, 4'b0100, 32'h000F_0000);

        // #45: the DMA's failed reads
        cpl_error(4'b1000);                        // Completion Timeout, ERR_NONFATAL off
        expect_no_tx(100);
        cfg_read(10'h016, rd_val);
        check("DevSta Completion Timeout: Non-Fatal", rd_val[19:16], 4'b0010);
        cfg_write(10'h016, 4'b0101, 32'h000F_0002);  // Non-Fatal Reporting Enable
        cpl_error(4'b1000);
        expect_msg(8'h31, 3'b000, 16'h0300);
        cfg_write(10'h016, 4'b0100, 32'h000F_0000);
        cfg_read(10'h001, rd_val);
        check("Status: no Master or Target Abort, no parity error", rd_val[31:24], 8'h00);
        cpl_error(4'b0001);                        // poisoned, Parity Error Response off
        expect_no_tx(100);
        cfg_read(10'h001, rd_val);
        check("Status: nothing logged", rd_val[31:24], 8'h00);
        cpl_error(4'b0100);
        cfg_read(10'h001, rd_val);
        check("Status.ReceivedMasterAbort", rd_val[31:24], 8'h20);
        cpl_error(4'b0010);
        cfg_write(10'h001, 4'b0001, 32'h0000_0046);  // Parity Error Response
        cpl_error(4'b0001);
        cfg_read(10'h001, rd_val);
        check("Status: Master and Target Abort, Master Data Parity Error", rd_val[31:24], 8'h31);
        cfg_write(10'h001, 4'b1001, 32'h3100_0006);
        cfg_read(10'h001, rd_val);
        check("Status cleared", rd_val[31:24], 8'h00);
        cfg_read(10'h016, rd_val);
        check("DevSta: nothing logged, no Transactions Pending", rd_val[21:16], 6'h00);
        expect_no_tx(100);
        rd_pend = 1'b1;
        cfg_read(10'h016, rd_val);
        check("DevSta Transactions Pending", rd_val[21:16], 6'h20);
        rd_pend = 1'b0;
        cfg_write(10'h016, 4'b0001, 32'h0000_0000);
        cfg_read(10'h01D, rd_val);
        check("DevCap2: Completion Timeout Disable Supported with the DMA", rd_val, PLUS_DMA ? 32'h10 : 32'h0);
        check("Completion Timeout Disable off", cfg.cto_dis, 1'b0);
        cfg_write(10'h01E, 4'b1111, 32'hFFFF_FFFF);
        cfg_read(10'h01E, rd_val);
        check("DevCtl2: that bit only", rd_val, PLUS_DMA ? 32'h10 : 32'h0);
        check("Completion Timeout Disable on", cfg.cto_dis, PLUS_DMA);
        cfg_write(10'h01E, 4'b0001, 32'h0000_0000);
        check("Completion Timeout Disable off again", cfg.cto_dis, 1'b0);

        $display("=== Step 23: MSI ===");
        // posted credits: plenty of headers; data for the next 3 MSIs (1 each)
        // and 4 more, too few for the SOC's 32-DW MWr at the end (8)
        rx_dllp(DLLP_UPDATEFC, FC_P, dut.u_tx.fc[FC_P].consumed.hdr + 8'd64,
                dut.u_tx.fc[FC_P].consumed.data + 12'd7);
        // no MSI while MSI Enable is clear: the request is dropped, int_rdy and
        // no MSI (S5: a request held would hold its user, msi_doorbell holds RX)
        msi_req = 1'b1;
        expect_no_tx(200);
        check("MSI off: the request dropped, int_rdy", msi_rdys, 1);
        check("MSI off: the request dropped", msi_req, 1'b0);
        cfg_write(10'h025, 4'b1111, 32'hFEE0_1000);   // Message Address
        cfg_write(10'h027, 4'b0011, 32'hFFFF_4321);   // Message Data: [15:0] only
        cfg_read(10'h027, rd_val);
        check("MSI Message Data", rd_val, 32'h0000_4321);
        cfg_write(10'h024, 4'b0100, 32'h00FF_0000);   // MSI Enable; MMC, 64-bit read-only
        cfg_read(10'h024, rd_val);
        check("MSI Message Control", rd_val, 32'h00F1_A005);
        check("trn_compat cfg_interrupt_msienable", cfg_interrupt_msienable, 1'b1);
        check("trn_compat cfg bus/device/function", {compat_bus, compat_device, compat_func}, 16'h0300);
        // 3DW MWr: 1 DW, Message Data in bytes 0 and 1
        msi_req = 1'b1;
        tx_wait(2000, got);
        check("MSI 3DW: got a TLP", got, 1'b1);
        check("MSI 3DW: Fmt/Type MWr", t0[7:0], 8'h40);
        check("MSI 3DW: Length 1", {t0[17:16], t0[31:24]}, 10'd1);
        check("MSI 3DW: Requester ID", {t0[39:32], t0[47:40]}, 16'h0300);
        check("MSI 3DW: Byte Enables", t0[63:56], 8'h0F);
        check("MSI 3DW: address", t1[31:0], dw_addr(32'hFEE0_1000));
        check("MSI 3DW: data", t1[63:32], 32'h0000_4321);
        check("MSI 3DW: 2 words, whole", {t_len[3:0], t_half}, {4'd2, 1'b0});
        check("one int_rdy", msi_rdys, 2);
        // 4DW MWr with an upper address
        cfg_write(10'h026, 4'b1111, 32'h0000_0001);
        msi_req = 1'b1;
        tx_wait(2000, got);
        check("MSI 4DW: Fmt/Type MWr", t0[7:0], 8'h60);
        check("MSI 4DW: upper address", t1[31:0], 32'h0100_0000);
        check("MSI 4DW: address", t1[63:32], dw_addr(32'hFEE0_1000));
        check("MSI 4DW: data", t2[31:0], 32'h0000_4321);
        check("MSI 4DW: 3 words, the last half", {t_len[3:0], t_half}, {4'd3, 1'b1});
        cfg_write(10'h026, 4'b1111, 32'h0000_0000);
        // Bus Master Enable clear: none (MSI is a write). The request is taken
        // at once and waits, pending: one MSI once Bus Master Enable is back
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        msi_req = 1'b1;
        expect_no_tx(200);
        check("Bus Master Enable off: the request taken, int_rdy", msi_rdys, 4);
        check("Bus Master Enable off: the MSI pending", dut.u_cpl_gen.msi_pend, 1'b1);
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        tx_wait(2000, got);
        check("Bus Master Enable again: the pending MSI", {got, t0[7:0], t1[63:32]},
              {1'b1, 8'h40, 32'h0000_4321});
        expect_no_tx(300);
        check("... once", dut.u_cpl_gen.msi_pend, 1'b0);
        // MSI Enable cleared while one is pending: it is gone (PCI 3.0, 6.8.1.3)
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        msi_req = 1'b1;
        expect_no_tx(200);
        check("Bus Master Enable off again: int_rdy", msi_rdys, 5);
        cfg_write(10'h024, 4'b0100, 32'h0000_0000);   // MSI off
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        cfg_write(10'h024, 4'b0100, 32'h00FF_0000);   // MSI on
        expect_no_tx(300);
        check("MSI Enable cleared: no pending MSI", dut.u_cpl_gen.msi_pend, 1'b0);
        // The SOC's MWr waits for data credits (8, 4 left), the MSI behind it.
        // Bus Master Enable cleared: the MWr is dropped, so the pending MSI
        // is lost too: it must not report data the host never got (2.4.1)
        atx_mwr32(32'h8000_0100, 32'h5A5A_0022, 32'h5A00_0000);
        wait_cycles(100);
        msi_req = 1'b1;
        expect_no_tx(300);
        check("MSI behind a waiting MWr", msi_rdys, 5);
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        wait_cycles(100);
        check("Bus Master Enable off: the request taken", msi_rdys, 6);
        check("... the MWr ahead dropped: no pending MSI", dut.u_cpl_gen.msi_pend, 1'b0);
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        expect_no_tx(300);
        // not before the SOC's MWr handed over before it (2.4.1): the MWr
        // waits for data credits (8, 4 left) that the MSI alone would have
        atx_mwr32(32'h8000_0100, 32'h5A5A_0023, 32'h5A00_0000);
        wait_cycles(100);
        msi_req = 1'b1;
        expect_no_tx(300);
        check("MSI waits behind the SOC's MWr", msi_rdys, 6);
        rx_dllp(DLLP_UPDATEFC, FC_P, dut.u_tx.fc[FC_P].consumed.hdr + 8'd64,
                dut.u_tx.fc[FC_P].consumed.data + 12'd64);
        tx_wait(2000, got);
        check("SOC MWr first", t1[63:32], 32'h5A5A_0023);
        tx_wait(2000, got);
        check("then the MSI", {t0[7:0], t1[63:32]}, {8'h40, 32'h0000_4321});
        check("int_rdy per MSI", msi_rdys, 7);
        // the same with the request right behind the MWr's last beat, 0 to 9 clocks
        // later: the MWr is in the queue, not at its output yet
        rx_dllp(DLLP_UPDATEFC, FC_P, dut.u_tx.fc[FC_P].consumed.hdr + 8'd64,
                dut.u_tx.fc[FC_P].consumed.data + 12'd200);
        for (n = 0; n < 10; n = n + 1) begin
            wait_cycles(100);
            atx_mwr32(32'h8000_0200, 32'h5A5A_0100 + n, 32'h5B00_0000);
            do @(posedge clk); while (!(tl_tx.tvalid && tl_tx.tlast && tl_tx.tready));
            repeat (n) @(posedge clk);
            #1ns;
            msi_req = 1'b1;
            tx_wait(2000, got);
            check("MSI right behind the SOC's MWr: the MWr first", t1[63:32], 32'h5A5A_0100 + n);
            tx_wait(2000, got);
            check("MSI right behind the SOC's MWr: then the MSI", {t0[7:0], t1[63:32]}, {8'h40, 32'h0000_4321});
        end
        // Data dropped before the request came: msi_ahead never saw it, so a
        // per-source bit (lost) drops that source's next MSI. Writer and SOC
        // apart: one's drop never kills the other's MSI. The Reader's always goes.
        rx_dllp(DLLP_UPDATEFC, FC_P, dut.u_tx.fc[FC_P].consumed.hdr + 8'd64,
                dut.u_tx.fc[FC_P].consumed.data + 12'd200);
        // the SOC's MWr dropped; its request at Bus Master Enable 0 taken, not pending
        n = wr_drops;
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        atx_mwr32(32'h8000_0300, 32'h5A5A_0300, 32'h5C00_0000);
        wait_cycles(100);
        check("lost: the SOC's MWr dropped", wr_drops - n, 1);
        check("lost: set for the SOC", {dut.u_cpl_gen.lost.dma, dut.u_cpl_gen.lost.soc}, 2'b01);
        msi_req = 1'b1;
        wait_cycles(10);
        check("lost: the SOC's request taken", {msi_req, dut.u_cpl_gen.msi_pend}, 2'b00);
        check("lost: ... and cleared", {dut.u_cpl_gen.lost.dma, dut.u_cpl_gen.lost.soc}, 2'b00);
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        expect_no_tx(300);
        msi_req = 1'b1;
        tx_wait(2000, got);
        check("lost: the SOC's next MSI goes", {got, t0[7:0], t1[63:32]}, {1'b1, 8'h40, 32'h0000_4321});
        // the same with Bus Master Enable back before the request
        n = wr_drops;
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        atx_mwr32(32'h8000_0300, 32'h5A5A_0301, 32'h5C00_0000);
        wait_cycles(100);
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        n = msi_rdys;
        msi_req = 1'b1;
        expect_no_tx(300);
        check("lost, Bus Master Enable back: the SOC's request taken, no MSI", msi_rdys - n, 1);
        // the DMA's MemWr dropped: the SOC's MSI and the Reader's go, the Writer's does not
        n = wr_drops_dma;
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        tx_dma = 1'b1;
        atx_mwr32(32'h8000_0300, 32'h5A5A_0302, 32'h5C00_0000);
        wait_cycles(100);
        tx_dma = 1'b0;
        check("lost: the DMA's MemWr dropped, flagged the DMA's", wr_drops_dma - n, 1);
        check("lost: set for the DMA", {dut.u_cpl_gen.lost.dma, dut.u_cpl_gen.lost.soc}, 2'b10);
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        msi_req = 1'b1;
        tx_wait(2000, got);
        check("lost DMA: the SOC's MSI goes", {got, t0[7:0], t1[63:32]}, {1'b1, 8'h40, 32'h0000_4321});
        dma_msi = 2'b01;
        tx_wait(2000, got);
        check("lost DMA: the Reader's MSI goes", {got, t0[7:0], t1[63:32]}, {1'b1, 8'h40, 32'h0000_4321});
        check("lost DMA: still set", {dut.u_cpl_gen.lost.dma, dut.u_cpl_gen.lost.soc}, 2'b10);
        n = msi_rdys;
        dma_msi = 2'b10;
        expect_no_tx(300);
        check("lost DMA: the Writer's request taken, no MSI", msi_rdys - n, 1);
        check("... lost cleared", dut.u_cpl_gen.lost.dma, 1'b0);
        dma_msi = 2'b10;
        tx_wait(2000, got);
        check("lost DMA: the Writer's next MSI goes", {got, t0[7:0], t1[63:32]}, {1'b1, 8'h40, 32'h0000_4321});
        // the SOC's MWr dropped: the Writer's MSI goes, the SOC's next does not
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        atx_mwr32(32'h8000_0300, 32'h5A5A_0303, 32'h5C00_0000);
        wait_cycles(100);
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        dma_msi = 2'b10;
        tx_wait(2000, got);
        check("lost SOC: the Writer's MSI goes", {got, t0[7:0], t1[63:32]}, {1'b1, 8'h40, 32'h0000_4321});
        n = msi_rdys;
        msi_req = 1'b1;
        expect_no_tx(300);
        check("lost SOC: the SOC's request taken, no MSI", msi_rdys - n, 1);
        // Reader and Writer in one request after a DMA drop: it goes, and clears lost
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        tx_dma = 1'b1;
        atx_mwr32(32'h8000_0300, 32'h5A5A_0304, 32'h5C00_0000);
        wait_cycles(100);
        tx_dma = 1'b0;
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        dma_msi = 2'b11;
        tx_wait(2000, got);
        check("lost DMA: Reader and Writer together, the MSI goes", {got, t0[7:0], t1[63:32]},
              {1'b1, 8'h40, 32'h0000_4321});
        check("... lost cleared", {dut.u_cpl_gen.lost.dma, dut.u_cpl_gen.lost.soc}, 2'b00);
        // The driver stops the Writer after a dropped buffer whose IRQ never
        // came, and starts it again: the next buffer's MSI must go
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        tx_dma = 1'b1;
        atx_mwr32(32'h8000_0300, 32'h5A5A_0306, 32'h5C00_0000);
        wait_cycles(100);
        tx_dma = 1'b0;
        check("restart: lost set for the DMA", {dut.u_cpl_gen.lost.dma, dut.u_cpl_gen.lost.soc}, 2'b10);
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        @(posedge clk);
        #1ns;
        wr_restart = 1'b1;  // stopped
        @(posedge clk);
        #1ns;
        wr_restart = 1'b0;
        wait_cycles(20);
        @(posedge clk);
        #1ns;
        wr_restart = 1'b1;  // started
        @(posedge clk);
        #1ns;
        wr_restart = 1'b0;
        check("restart: lost cleared", {dut.u_cpl_gen.lost.dma, dut.u_cpl_gen.lost.soc}, 2'b00);
        dma_msi = 2'b10;
        tx_wait(2000, got);
        check("restart: next buffer's MSI goes", {got, t0[7:0], t1[63:32]}, {1'b1, 8'h40, 32'h0000_4321});
        // a SOC drop stays: no restart for the SOC
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        atx_mwr32(32'h8000_0300, 32'h5A5A_0307, 32'h5C00_0000);
        wait_cycles(100);
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        @(posedge clk);
        #1ns;
        wr_restart = 1'b1;
        @(posedge clk);
        #1ns;
        wr_restart = 1'b0;
        check("restart: the SOC's lost kept", {dut.u_cpl_gen.lost.dma, dut.u_cpl_gen.lost.soc}, 2'b01);
        n = msi_rdys;
        msi_req = 1'b1;
        expect_no_tx(300);
        check("restart: SOC request, no MSI", msi_rdys - n, 1);
        // MSI Enable 0 clears lost, as msi_pend
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        tx_dma = 1'b1;
        atx_mwr32(32'h8000_0300, 32'h5A5A_0305, 32'h5C00_0000);
        wait_cycles(100);
        tx_dma = 1'b0;
        check("lost: set for the DMA again", {dut.u_cpl_gen.lost.dma, dut.u_cpl_gen.lost.soc}, 2'b10);
        cfg_write(10'h024, 4'b0100, 32'h0000_0000);   // MSI off
        check("MSI Enable cleared: lost cleared", {dut.u_cpl_gen.lost.dma, dut.u_cpl_gen.lost.soc}, 2'b00);
        cfg_write(10'h024, 4'b0100, 32'h00FF_0000);   // MSI on
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        dma_msi = 2'b10;
        tx_wait(2000, got);
        check("MSI Enable cleared: the Writer's MSI goes", {got, t0[7:0], t1[63:32]}, {1'b1, 8'h40, 32'h0000_4321});
        expect_no_tx(300);
        cfg_write(10'h024, 4'b0100, 32'h0000_0000);    // MSI off

        $display("=== Step 24: a full P queue drops a Completion whole ===");
        // The SOC takes nothing: Completions, which have infinite credits,
        // fill the P queue (2^TL_P_ADDR_W - 1 words, 18 a 32-DW CplD), and the last do not
        // fit. Each one let through must be whole and its own (S4: a lost
        // word used to merge two TLPs)
        stress = 1'b0;
        app_rx_ready <= 1'b0;
        base_app = app_wr;
        for (m = 0; m < Q_FILL; m = m + 1) begin
            tlp_dw[0] = dw0(3'b010, 5'b01010, 3'd0, 1'b0, 1'b0, 2'b00, 10'd32);
            tlp_dw[1] = {8'h80, 8'h00, RC_ID[7:0], RC_ID[15:8]};
            tlp_dw[2] = {8'h00, m[7:0], 8'h00, 8'h03};
            for (n = 0; n < 32; n = n + 1) tlp_dw[3+n] = 32'hC000_0000 | (m << 8) | n;
            tlp_ndw = 35;
            rx_send;
        end
        wait_cycles(50);
        app_rx_ready <= 1'b1;
        wait_cycles(2000);
        q_kept = app_wr - base_app;
        check("Completions dropped when the P queue is full", (q_kept > 0 && q_kept < Q_FILL) ? 1 : 0, 1);
        q_bad  = 0;
        q_last = -1;
        for (m = 0; m < q_kept && m < Q_FILL; m = m + 1) begin
            a_slot = (base_app + m) % APP_SLOTS;
            a_dw0  = word_dw(a_slot, 2);
            n      = a_dw0[23:16];  // the tag
            if (app_len[a_slot] != 18 || word_dw(a_slot, 0) != dw0(3'b010, 5'b01010, 3'd0, 1'b0, 1'b0, 2'b00, 10'd32)
                || n <= q_last) q_bad = q_bad + 1;
            for (ai = 0; ai < 32; ai = ai + 1) begin
                if (word_dw(a_slot, 3 + ai) != (32'hC000_0000 | (n << 8) | ai)) q_bad = q_bad + 1;
            end
            q_last = n;
        end
        check("every Completion let through whole and in order", q_bad, 0);
        $display("    %0d of %0d Completions through, %0d dropped", q_kept, Q_FILL, Q_FILL - q_kept);

        $display("=== Step 25: Bus Master Enable cleared, the SOC's MWrs held for credits ===");
        // 30 MWrs of 128 bytes (18 beats) wait for data credits (8 each, 4
        // given): trn_bridge starts one with 38 of its 511 beats free (a
        // largest TLP, 34, and 4), so 27 go in, and it holds the 28th; 25 stay
        // (MPS 512: 66 and 4, 25 go in, 61 stay)
        // free. Bus Master Enable is cleared: they must not go (7.5.1.1), nor
        // hold the Completion of a BAR0 read behind them (2.4.1): dropped, all
        // 30. Set again: they stay gone (S5: msi_doorbell's marker held this
        // way left BAR0 unanswered)
        wait_cycles(50);
        n = wr_drops;
        rx_dllp(DLLP_UPDATEFC, FC_P, dut.u_tx.fc[FC_P].consumed.hdr + 8'd64,
                dut.u_tx.fc[FC_P].consumed.data + 12'd4);
        for (m = 0; m < 30; m = m + 1) begin
            atx_mwr32(32'h8000_0300 + 128 * m, 32'h5A5A_0025 + m, 32'h5C00_0000);
        end
        expect_no_tx(800);
        check("TX buffer full: tx_free", tl_free, 9'(511 - 18 * ((511 - TRN_TLP_MAX_BEATS - 4) / 18 + 1)));
        check("TX buffer full: trn_compat tbuf_av", trn_tbuf_av, 6'd0);
        check("trn_bridge holds the SOC back", atx_rd < atx_wr, 1'b1);
        cfg_write(10'h001, 4'b0011, 32'h0000_0002);
        wait_cycles(1500);
        check("Bus Master Enable off: all 30 taken from the SOC", atx_rd, atx_wr);
        check("... and dropped: tx_free", tl_free, 9'd511);
        check("... each one flagged: wr_drop", wr_drops - n, 30);
        check("Bus Master Enable off", cfg_bus_master_enable, 1'b0);
        rx_dllp(DLLP_UPDATEFC, FC_P, dut.u_tx.fc[FC_P].consumed.hdr + 8'd64,
                dut.u_tx.fc[FC_P].consumed.data + 12'd200);
        mem_rd(BAR0 + 32'h10, 1, 8'h25, 4'b1111, 4'b0000);
        tx_wait(2000, got);
        check("Bus Master Enable off: the BAR0 read answered", got, 1'b1);
        check("... with a CplD, not a held MWr", {t0[7:0], t1[23:16]}, {8'h4A, 8'h25});
        cfg_write(10'h001, 4'b0011, 32'h0000_0006);
        expect_no_tx(300);

        $display("=== Step 26: AER: fixed masks and severity, First Error Pointer, Advisory Non-Fatal ===");
        cfg_write(10'h016, 4'b0101, 32'h000F_0000);  // all reporting off, DevSta cleared
        aer_clear;
        aer_check("AER cleared", 32'h0, 32'h0);
        // Masks, Severity and Control read-only: written, they keep their defaults
        cfg_write(10'h042, 4'b1111, 32'hFFFF_FFFF);
        cfg_write(10'h043, 4'b1111, 32'h0000_0000);
        cfg_write(10'h045, 4'b1111, 32'h0000_0000);
        cfg_write(10'h046, 4'b1111, 32'hFFFF_FFE0);
        cfg_read(10'h042, rd_val);
        check("AER Uncorrectable Error Mask: none", rd_val, 32'h0);
        cfg_read(10'h043, rd_val);
        check("AER Uncorrectable Error Severity: the defaults", rd_val, 32'h0046_2030);
        cfg_read(10'h045, rd_val);
        check("AER Correctable Error Mask: Advisory Non-Fatal", rd_val, 32'h0000_2000);
        cfg_read(10'h046, rd_val);
        check("AER Control: no ECRC, no multiple headers", rd_val[31:5], 27'h0);
        for (n = 10'h047; n <= 10'h04B; n = n + 1) begin
            cfg_read(10'(n), rd_val);
            check("AER Header Log: none, 0", rd_val, 32'h0);
        end
        // First Error Pointer: the first error, until its Status bit is cleared
        dl_error(6'b000001);                         // Data Link Protocol Error
        cpl_error(5'b01000);                         // Completion Timeout
        aer_check("DL Protocol Error, then Completion Timeout", 32'h0000_4010, 32'h0);
        cfg_read(10'h046, rd_val);
        check("AER First Error Pointer: the first, DL Protocol", rd_val, 32'd4);
        cfg_write(10'h041, 4'b0001, 32'h0000_0010);  // its bit cleared: the pointer is free
        cpl_error(5'b01000);
        aer_check("DL Protocol Error cleared", 32'h0000_4000, 32'h0);
        cfg_read(10'h046, rd_val);
        check("AER First Error Pointer: the next error", rd_val, 32'd14);
        aer_clear;
        // Severity picks the Message: Completion Timeout Non-Fatal, DL Protocol Fatal
        cfg_write(10'h016, 4'b0101, 32'h000F_0004);  // Fatal Error Reporting Enable only
        cpl_error(5'b01000);
        expect_no_tx(100);
        cfg_write(10'h016, 4'b0101, 32'h000F_0002);  // Non-Fatal only
        dl_error(6'b000001);
        expect_no_tx(100);
        cpl_error(5'b01000);
        expect_msg(8'h31, 3'b000, 16'h0300);
        // Advisory Non-Fatal: an Unexpected Completion, a non-posted UR. Masked:
        // its Status bit and Correctable Error Detected, no Message
        cfg_write(10'h016, 4'b0101, 32'h000F_000F);  // all reporting on
        aer_clear;
        cpl_error(5'b10000);
        expect_no_tx(100);
        cfg_read(10'h016, rd_val);
        check("DevSta Unexpected Completion: Correctable", rd_val[19:16], 4'b0001);
        aer_check("Unexpected Completion: Advisory Non-Fatal", 32'h0, 32'h0000_2000);
        mem_rd(BAR0_END + 32'h4, 1, 8'h26, 4'b1111, 4'b0000);
        expect_cpl(8'h26, 3'b001, 1'b0, 32'h0, 12'd4, 7'h04, 16'h0300);
        expect_no_tx(100);
        cfg_read(10'h016, rd_val);
        check("DevSta non-posted UR: UR, Correctable", rd_val[19:16], 4'b1001);
        aer_check("non-posted UR: Advisory Non-Fatal", 32'h0, 32'h0000_2000);
        cfg_write(10'h016, 4'b0101, 32'h000F_0000);
        aer_clear;

        wait_cycles(20);
        $display("=== SUMMARY: %0d errors ===", errors);
        if (errors == 0)
            $display("TEST PASSED");
        else
            $display("TEST FAILED");
        $finish;
    end

    initial begin
        #2ms;
        $display("ERROR: watchdog");
        $display("TEST FAILED");
        $finish;
    end

`ifdef DUMP
    initial begin
        $dumpfile("sim/tb_tl_top.fst");
        $dumpvars(0, tb_tl_top);
    end
`endif

endmodule : tb_tl_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 21, 2026
// -----------------------------------------------------------------------------
