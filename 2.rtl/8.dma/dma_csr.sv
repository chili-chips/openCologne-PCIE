// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_csr: LitePCIe's registers in BAR0 0x8000-0xFFFF, in hardware.
//   LitePCIe's Linux driver and litepcie_util run unchanged against our
//   csr.h (the generated LiteX layout plus 0x8000).
//
//   Requests: the TL sends the host's MemWr and MemRd to that window here.
//   A MemRd's CplD goes back on tx (to dma_tx). Registers are 32 bits, as
//   the driver uses them; Byte Enables are not honoured (LiteX). A request
//   of more than one DW covers the registers that follow.
//
//     BAR0    bank         registers (offset in the bank)
//     0x8000  ctrl         reset 0x00 (no effect), scratch 0x04, bus_errors 0x08,
//                          bme_drops 0x0C (ours, not LiteX's)
//     0x9000  pcie_phy     link_status 0x00, msi_enable 0x04, msix_enable 0x08,
//                          bus_master_enable 0x0C, max_request_size 0x10,
//                          max_payload_size 0x14
//     0x9800  pcie_msi     enable 0x00, clear 0x04, vector 0x08
//     0xB800  identifier   one byte a word, a NUL-ended string
//     0xC000  pcie_dma0    writer_* 0x00-0x1C, reader_* 0x20-0x3C, loopback 0x40
//     0xC800  frame test   dma_frame_test (PLUS_DMA_TEST), else 0
//
//   table_we (0x0C, 0x2C): a write pushes the descriptor. With
//   PLUS_DMA_ADDR64, its value is the descriptor's address [63:32]
//   (LitePCIe's address_msb), kept and read back. Without, it reads 0.
//
//   bus_errors: the Reader's errors, three counters that stop at 255:
//   [7:0] Completion Timeouts, [15:8] failed Completions (UR, CA, poisoned),
//   [23:16] Unexpected Completions. A write clears them.
//
//   bme_drops: Memory Requests the TL dropped at Bus Master Enable 0
//   (tlp_tx), the DMA's and the SOC's. [7:0] MemWr: a buffer counted as
//   written, its data never sent. [15:8] MRd, which the Reader also fails.
//   Counters that stop at 255; a write clears them, as bus_errors.
//
//   MSI: LitePCIe's single-vector LitePCIeMSI. irqs[0] is the Reader's,
//   irqs[1] the Writer's. vector latches them while enabled, until cleared.
//   An enabled IRQ asks one MSI (msi_req, held until msi_rdy); IRQs while
//   it waits share it. msi_req has a bit per IRQ: the TL drops the Writer's
//   MSI after its data was dropped, never the Reader's (cpl_gen).
//   In LiteX, enable, clear and vector are 32 bits; we keep the 2 IRQs that
//   exist, the rest read 0. The driver read-modify-writes enable, so it
//   sees no difference.
//==========================================================================

module dma_csr
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import dma_pkg::*;
(
    input  logic                 clk,
    input  logic                 rst_n,
    input  pcie_id_t             id,

    // what pcie_phy shows
    input  logic                 link_up,
    input  logic                 msi_en,      // MSI Enable (config space)
    input  logic                 bme,
    input  logic          [12:0] mrrs_bytes,
    input  logic          [12:0] mps_bytes,

    axis_if.slave                rx,          // requests to BAR0 0x8000-0xFFFF
    axis_if.master               tx,          // their CplDs

    // pcie_dma0: the Writer's table and engine, then the Reader's
    output dma_chan_ctl_t        w_ctl,
    input  dma_chan_sta_t        w_sta,
    output dma_chan_ctl_t        r_ctl,
    input  dma_chan_sta_t        r_sta,
    output logic                 loopback,

    // the DMA test's registers (dma_frame_test): a DW's offset in its bank
    output logic                 ft_we,
    output logic          [ 8:0] ft_waddr,
    output logic          [31:0] ft_wdata,
    output logic          [ 8:0] ft_raddr,
    input  logic          [31:0] ft_rdata,
    input  cpl_err_t             cpl_err,     // a pulse an error, into bus_errors
    input  logic                 wr_drop,     // the TL dropped a MemWr: Bus Master Enable 0
    input  logic                 rd_drop,     // ... an MRd, into bme_drops

    // MSI
    input  logic          [1:0]  irqs,        // [0] Reader, [1] Writer: a pulse per descriptor done
    output logic          [1:0]  msi_req,     // ... a bit per IRQ, held until msi_rdy
    input  logic                 msi_rdy
);

  // the identifier: what the driver prints at probe, NUL-ended
  localparam int                ID_N = 42;                                            // its length
  localparam logic [8*ID_N-1:0] ID   = "openCologne-PCIE: LitePCIe DMA on GateMate";

  // ---- Registers ------------------------------------------------------------

  logic [31:0] scratch;
  logic [ 1:0] msi_enable;
  logic [ 1:0] msi_vector;
  logic [ 1:0] msi_pend;
  logic [ 1:0] clear_pulse;
  logic [ 7:0] n_timeout;  // bus_errors
  logic [ 7:0] n_failed;
  logic [ 7:0] n_unexp;
  logic [ 7:0] n_wr_drop;  // bme_drops
  logic [ 7:0] n_rd_drop;

  // the identifier with its first byte in [7:0], NULs after it
  function automatic logic [511:0] id_bytes();
    logic [511:0] v;
    v = '0;
    for (int i = 0; i < ID_N; i++) begin
      v[8*i+:8] = ID[8*(ID_N-1-i)+:8];
    end
    return v;
  endfunction
  localparam logic [511:0] ID_BYTES = id_bytes();

  // a register by its offset in the window (BAR0 address [14:0])
  function automatic logic [31:0] rd_reg(input logic [14:0] off);
    logic [31:0] v;
    logic [ 8:0] r;
    v = 32'h0;
    r = off[10:2];
    unique case (off[14:11])
      4'd0: begin  // ctrl
        if (r == 9'd1) begin
          v = scratch;
        end
        if (r == 9'd2) begin
          v = {8'd0, n_unexp, n_failed, n_timeout};
        end
        if (r == 9'd3) begin
          v = {16'd0, n_rd_drop, n_wr_drop};
        end
      end
      4'd2: begin  // pcie_phy
        unique case (r)
          9'd0:    v = {31'd0, link_up};  // rate 0 (2.5 GT/s), width 0 (x1), LTSSM not shown
          9'd1:    v = {31'd0, msi_en};
          9'd3:    v = {31'd0, bme};
          9'd4:    v = {19'd0, mrrs_bytes};
          9'd5:    v = {19'd0, mps_bytes};
          default: v = 32'h0;
        endcase
      end
      4'd3: begin  // pcie_msi
        if (r == 9'd0) begin
          v = {30'd0, msi_enable};
        end
        if (r == 9'd2) begin
          v = {30'd0, msi_vector};
        end
      end
      4'd7: begin  // identifier
        if (r[8:6] == 3'd0) begin
          v = {24'd0, ID_BYTES[{r[5:0], 3'b000}+:8]};
        end
      end
      4'd8: begin  // pcie_dma0
        unique case (r)
          9'd0:    v = {30'd0, w_sta.idle, w_ctl.enable};
          9'd1:    v = w_ctl.value_hi;
          9'd2:    v = w_ctl.value_lo;
          9'd3:    v = PLUS_DMA_ADDR64 ? w_ctl.addr_msb : '0;  // 0: 32-bit addresses
          9'd4:    v = {31'd0, w_ctl.loop_prog_n};
          9'd5:    v = w_sta.loop_status;
          9'd6:    v = 32'(w_sta.level);
          9'd8:    v = {30'd0, r_sta.idle, r_ctl.enable};
          9'd9:    v = r_ctl.value_hi;
          9'd10:   v = r_ctl.value_lo;
          9'd11:   v = PLUS_DMA_ADDR64 ? r_ctl.addr_msb : '0;
          9'd12:   v = {31'd0, r_ctl.loop_prog_n};
          9'd13:   v = r_sta.loop_status;
          9'd14:   v = 32'(r_sta.level);
          9'd16:   v = {31'd0, loopback};
          default: v = 32'h0;
        endcase
      end
      4'd9: begin  // the DMA test and the SPI tap, at ft_raddr = off[10:2]
        if (PLUS_DMA_TEST || PLUS_DMA_SPI) begin
          v = ft_rdata;
        end
      end
      default: v = 32'h0;
    endcase
    return v;
  endfunction

  // ---- Requests in, CplDs out -----------------------------------------------

  typedef enum logic [2:0] {
    Q_H01  = 3'd0,  // DW0, DW1
    Q_H2   = 3'd1,  // DW2 and the first payload DW
    Q_WR   = 3'd2,  // more MemWr DWs: two a beat, written one a clock
    Q_DROP = 3'd3,  // the rest of a TLP not taken
    Q_C0   = 3'd4,  // the CplD: beat 0, DW0 and DW1
    Q_C1   = 3'd5,  // beat 1, DW2 and the first register
    Q_CLO  = 3'd6,  // a beat's first register
    Q_CHI  = 3'd7   // its second one, and the beat
  } q_state_e;

  q_state_e         st;
  trn_dat_t         beat;  // first DW in [31:0]
  hdr_dw01_t        b_dw01;  // the beat as header DW0, DW1
  hdr_dw23_t        b_dw23;  // ... as DW2, DW3
  logic      [14:0] b_off;  // DW2: the address, a byte offset in BAR0
  dw0_t             q_dw0;
  dw1_req_t         q_dw1;
  logic      [14:0] q_off;  // the next register
  logic      [10:0] q_left;  // DWs still to write, or to read into CplDs
  logic      [ 5:0] q_cn;  // DWs still to put into this CplD
  logic             q_hi;  // Q_WR: the beat's second DW is next
  logic             wr_en;
  logic      [14:0] wr_off;
  logic      [31:0] wr_val;
  logic      [ 3:0] wr_be;  // its byte enables: First DW BE, 1111, Last DW BE
  logic             wr_any;  // ... a byte of it: a zero-length write changes nothing
  logic             take;

  assign beat   = rx.tdata;
  assign b_dw01 = hdr_dw01_t'(beat);
  assign b_dw23 = hdr_dw23_t'(beat);
  assign b_off  = b_dw23.dw2.addr_lo[14:0];

  // CplDs: the header, then the registers from q_off on, one a clock, from
  // the register mux straight into their half of the output beat. The beats
  // leave from those flip-flops, so the mux and the TL's Tx side do not
  // share a clock (timing).
  //
  // Split: a read is cut into CplDs at every 128-byte boundary. A CplD is at
  // most Max_Payload_Size (2.2.2), and with several, all but the last end at
  // the RCB, 64 or 128 bytes (2.3.1.1). 128 meets both RCBs and both our
  // Max_Payload_Sizes.
  dw0_t            c_dw0;
  dw1_cpl_t        c_dw1;
  dw2_cpl_t        c_dw2;
  logic     [ 1:0] c_lo;  // the first enabled byte
  logic     [ 1:0] c_hi_off;  // the disabled bytes above the last enabled one
  logic            c_first;  // the read's first CplD
  logic     [ 5:0] c_n;  // the DWs of the next CplD: to the 128-byte boundary, at most
  logic     [31:0] rd;  // the register at q_off, as on the wire
  logic     [63:0] o_dat;  // first DW in [31:0]
  logic            o_eof;
  logic            o_vld;
  logic            o_go;  // the output register is free, or is read now

  always_comb begin
    // Byte Count (Base 2.1, 2.2.9, Table 2-21): the read's bytes left, this
    // CplD's included, from the first enabled byte (also Lower Address) to
    // the last. A 1-DW read takes both ends from First DW BE; BE 0000 (a
    // zero-length read) counts 1. Same as hw_pio's m_bc.
    c_lo = (q_dw1.first_be == 4'b0000) ? 2'd0 : be_first_on(q_dw1.first_be[2:0]);
    c_hi_off =
        be_last_on((tlp_length_dw(q_dw0) == 11'd1) ? q_dw1.first_be[3:1] : q_dw1.last_be[3:1]);
    c_first = (q_left == tlp_length_dw(q_dw0));
    c_n = (q_left < 11'(6'd32 - {1'b0, q_off[6:2]})) ? 6'(q_left) : 6'd32 - {1'b0, q_off[6:2]};
    c_dw0 = '0;
    c_dw0.fmt = TLP_FMT_3DW_DATA;
    c_dw0.tlp_type = TLP_TYPE_CPL;
    c_dw0.tc = q_dw0.tc;
    c_dw0.attr = q_dw0.attr;
    c_dw0.length = tlp_len_t'(c_n);
    c_dw1 = '0;
    c_dw1.completer_id = id;
    c_dw1.cpl_status = CPL_SC;
    c_dw1.byte_count = 12'({q_left, 2'b00} - 13'(c_first ? c_lo : 2'd0) - 13'(c_hi_off));
    c_dw2 = '0;
    c_dw2.requester_id = q_dw1.requester_id;
    c_dw2.tag = q_dw1.tag;
    c_dw2.lower_addr = {q_off[6:2], c_first ? c_lo : 2'd0};
  end

  // always_comb, not assign: rd_reg reads registers that are not its
  // argument, and an assign would follow only q_off (IEEE 1800 9.2.2.2.1)
  always_comb begin
    rd = dw_byte_swap(rd_reg(q_off));
  end

  assign tx.tdata = o_dat;
  assign tx.tkeep = '1;
  assign tx.tuser = '0;
  assign tx.tlast = o_vld & o_eof;
  assign tx.tvalid = o_vld;
  assign o_go = ~o_vld | tx.tready;

  // no new request before the CplD's last beat is out
  assign rx.tready = ((st == Q_H01) & ~o_vld)
                   | (st  == Q_H2)
                   | (st  == Q_DROP)
                   | ((st == Q_WR) & q_hi);
  assign take = rx.tvalid & rx.tready;

  // the register writes: one a clock
  always_comb begin
    wr_en  = 1'b0;
    wr_off = q_off;
    wr_val = dw_byte_swap(beat[63:32]);
    wr_be  = (q_left == 11'd1) ? q_dw1.last_be : 4'hF;
    if (rx.tvalid) begin
      unique case (st)
        Q_H2: begin
          wr_en  = tlp_has_data(q_dw0) & ~tlp_4dw(q_dw0);  // not a 4-DW header's DW2
          wr_off = b_off;
          wr_val = dw_byte_swap(beat[63:32]);
          wr_be  = q_dw1.first_be;
        end
        Q_WR: begin
          wr_en  = (q_left != '0);
          wr_val = dw_byte_swap(q_hi ? beat[63:32] : beat[31:0]);
        end
        default: ;
      endcase
    end
  end
  assign wr_any = wr_en & (wr_be != 4'h0);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st     <= Q_H01;
      q_dw0  <= '0;
      q_dw1  <= '0;
      q_off  <= '0;
      q_left <= '0;
      q_cn   <= '0;
      q_hi   <= 1'b0;
      o_dat  <= '0;
      o_eof  <= 1'b0;
      o_vld  <= 1'b0;
    end
    else begin
      if (tx.tready) begin
        o_vld <= 1'b0;
      end
      unique case (st)
        Q_H01: begin
          if (take) begin
            q_dw0 <= b_dw01.dw0;
            q_dw1 <= b_dw01.dw1.req;
            st    <= rx.tlast ? Q_H01 : Q_H2;
          end
        end
        Q_H2: begin
          if (take) begin
            q_off <= b_off + (tlp_has_data(q_dw0) ? 15'd4 : 15'd0);
            // a 4-DW header never comes (a_3dw); if one did, it is dropped
            if (tlp_4dw(q_dw0)) begin
              st <= rx.tlast ? Q_H01 : Q_DROP;
            end
            else if (tlp_has_data(q_dw0)) begin  // MemWr: its first DW is written now
              q_left <= tlp_length_dw(q_dw0) - 11'd1;
              q_hi   <= 1'b0;
              st     <= rx.tlast ? Q_H01 : Q_WR;
            end
            else begin  // MemRd: the CplD
              q_left <= tlp_length_dw(q_dw0);
              st     <= Q_C0;
            end
          end
        end
        Q_WR: begin
          if (rx.tvalid) begin
            if (q_left != '0) begin
              q_off  <= q_off + 15'd4;
              q_left <= q_left - 11'd1;
            end
            q_hi <= ~q_hi;
            if (q_hi && rx.tlast) begin
              st <= Q_H01;
            end
          end
        end
        Q_C0: begin  // a CplD's header, once the output register is free
          if (o_go) begin
            o_dat <= {c_dw1, c_dw0};
            o_eof <= 1'b0;
            o_vld <= 1'b1;
            q_cn  <= c_n;
            st    <= Q_C1;
          end
        end
        Q_C1: begin  // DW2 and the first register
          if (o_go) begin
            o_dat  <= {rd, c_dw2};
            o_eof  <= (q_cn == 6'd1);
            o_vld  <= 1'b1;
            q_left <= q_left - 11'd1;
            q_cn   <= q_cn - 6'd1;
            q_off  <= q_off + 15'd4;
            if (q_cn == 6'd1) begin  // the CplD's end: the read's, or the next CplD
              st <= (q_left == 11'd1) ? Q_H01 : Q_C0;
            end
            else begin
              st <= Q_CLO;
            end
          end
        end
        Q_CLO: begin  // a beat's first register, once the beat before is taken
          if (o_go) begin
            o_dat[31:0] <= rd;
            q_off       <= q_off + 15'd4;
            st          <= Q_CHI;
          end
        end
        Q_CHI: begin  // its second one, 0 past the CplD's Length; o_vld is 0 here
          o_dat[63:32] <= (q_cn == 6'd1) ? 32'h0 : rd;
          o_eof        <= (q_cn <= 6'd2);
          o_vld        <= 1'b1;
          q_left       <= q_left - ((q_cn == 6'd1) ? 11'd1 : 11'd2);
          q_cn         <= q_cn - 6'd2;
          q_off        <= q_off + ((q_cn == 6'd1) ? 15'd0 : 15'd4);
          if (q_cn <= 6'd2) begin  // the CplD's end
            st <= (q_left == 11'(q_cn)) ? Q_H01 : Q_C0;
          end
          else begin
            st <= Q_CLO;
          end
        end
        Q_DROP: begin
          if (take && rx.tlast) begin
            st <= Q_H01;
          end
        end
        default: st <= Q_H01;
      endcase
    end
  end

  // ---- Register writes -------------------------------------------------------
  // A register takes the bytes enabled; a bit, its byte's enable. A strobe
  // (table_we, the clears) goes with any byte, as LiteX's CSR write does.
  // Byte Enables 0000 (a zero-length write, 2.2.5) change nothing.
  function automatic logic [31:0] be_merge(
      input logic [31:0] old,
      input logic [31:0] val,
      input logic [3:0]  be
  );
    for (int k = 0; k < 4; k++) begin
      if (be[k]) begin
        old[8*k+:8] = val[8*k+:8];
      end
    end
    return old;
  endfunction

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      scratch     <= 32'h1234_5678;
      msi_enable  <= '0;
      clear_pulse <= '0;
      w_ctl       <= '0;
      r_ctl       <= '0;
      loopback    <= 1'b0;
    end
    else begin
      clear_pulse     <= '0;
      w_ctl.we_stb    <= 1'b0;
      w_ctl.reset_stb <= 1'b0;
      r_ctl.we_stb    <= 1'b0;
      r_ctl.reset_stb <= 1'b0;
      if (wr_any) begin
        unique case (wr_off[14:11])
          4'd0: begin
            if (wr_off[10:2] == 9'd1) begin
              scratch <= be_merge(scratch, wr_val, wr_be);
            end
          end
          4'd3: begin
            if ((wr_off[10:2] == 9'd0) && wr_be[0]) begin
              msi_enable <= wr_val[1:0];
            end
            if ((wr_off[10:2] == 9'd1) && wr_be[0]) begin
              clear_pulse <= wr_val[1:0];
            end
          end
          4'd8: begin
            unique case (wr_off[10:2])
              9'd0:    w_ctl.enable <= wr_be[0] ? wr_val[0] : w_ctl.enable;
              9'd1:    w_ctl.value_hi <= be_merge(w_ctl.value_hi, wr_val, wr_be);
              9'd2:    w_ctl.value_lo <= be_merge(w_ctl.value_lo, wr_val, wr_be);
              9'd3: begin
                w_ctl.we_stb <= 1'b1;
                if (PLUS_DMA_ADDR64) begin  // its value: address [63:32]
                  w_ctl.addr_msb <= be_merge(w_ctl.addr_msb, wr_val, wr_be);
                end
              end
              9'd4:    w_ctl.loop_prog_n <= wr_be[0] ? wr_val[0] : w_ctl.loop_prog_n;
              9'd7:    w_ctl.reset_stb <= wr_be[0] & wr_val[0];
              9'd8:    r_ctl.enable <= wr_be[0] ? wr_val[0] : r_ctl.enable;
              9'd9:    r_ctl.value_hi <= be_merge(r_ctl.value_hi, wr_val, wr_be);
              9'd10:   r_ctl.value_lo <= be_merge(r_ctl.value_lo, wr_val, wr_be);
              9'd11: begin
                r_ctl.we_stb <= 1'b1;
                if (PLUS_DMA_ADDR64) begin  // its value: address [63:32]
                  r_ctl.addr_msb <= be_merge(r_ctl.addr_msb, wr_val, wr_be);
                end
              end
              9'd12:   r_ctl.loop_prog_n <= wr_be[0] ? wr_val[0] : r_ctl.loop_prog_n;
              9'd15:   r_ctl.reset_stb <= wr_be[0] & wr_val[0];
              9'd16:   loopback <= wr_be[0] ? wr_val[0] : loopback;
              default: ;
            endcase
          end
          default: ;
        endcase
      end
    end
  end

  // ---- The DMA test's bank --------------------------------------------------------

  assign ft_we    = wr_any & (wr_be == 4'hF) & (wr_off[14:11] == 4'd9);  // whole DWs only
  assign ft_waddr = wr_off[10:2];
  assign ft_wdata = wr_val;
  assign ft_raddr = q_off[10:2];

  // ---- bus_errors --------------------------------------------------------------

  logic  err_clr;
  assign err_clr = wr_any & (wr_off[14:11] == 4'd0) & (wr_off[10:2] == 9'd2);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      n_timeout <= '0;
      n_failed  <= '0;
      n_unexp   <= '0;
    end
    else if (err_clr) begin
      n_timeout <= '0;
      n_failed  <= '0;
      n_unexp   <= '0;
    end
    else begin
      if (cpl_err.timeout && (n_timeout != '1)) begin
        n_timeout <= n_timeout + 8'd1;
      end
      if ((cpl_err.ur || cpl_err.ca || cpl_err.poisoned) && (n_failed != '1)) begin
        n_failed <= n_failed + 8'd1;
      end
      if (cpl_err.unexpected && (n_unexp != '1)) begin
        n_unexp <= n_unexp + 8'd1;
      end
    end
  end

  // ---- bme_drops ---------------------------------------------------------------

  logic  drop_clr;
  assign drop_clr = wr_any & (wr_off[14:11] == 4'd0) & (wr_off[10:2] == 9'd3);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      n_wr_drop <= '0;
      n_rd_drop <= '0;
    end
    else if (drop_clr) begin
      n_wr_drop <= '0;
      n_rd_drop <= '0;
    end
    else begin
      if (wr_drop && (n_wr_drop != '1)) begin
        n_wr_drop <= n_wr_drop + 8'd1;
      end
      if (rd_drop && (n_rd_drop != '1)) begin
        n_rd_drop <= n_rd_drop + 8'd1;
      end
    end
  end

  // ---- MSI: LitePCIeMSI ----------------------------------------------------------

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      msi_vector <= '0;
      msi_pend   <= '0;
    end
    else begin
      msi_vector <= msi_enable & ((msi_vector & ~clear_pulse) | irqs);
      msi_pend   <= msi_rdy ? (irqs & msi_enable) : ((msi_pend | irqs) & msi_enable);
    end
  end

  assign msi_req = msi_pend;

`ifndef SYNTHESIS
  // tlp_rx sends only 3-DW requests here
  always @(posedge clk or negedge rst_n) begin : a_3dw
    if (rst_n && (st == Q_H2) && take) begin
      assert (!tlp_4dw(q_dw0))
      else begin
        $error("dma_csr: a request with a 4-DW header, it gets no Completion");
      end
    end
  end
`endif

endmodule : dma_csr

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
