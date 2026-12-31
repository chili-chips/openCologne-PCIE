// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_spi_tap: the DMA loopback's data, out on the JTAG pins as SPI (README.md)
//
//   In: a copy of each word the loopback moves, or two PIO DWs at BAR0
//   0xCE00. They wait in a 32 KB FIFO.
//   Out: an SPI slave, mode 0, on the four JTAG pins. The master sends KEY;
//   MISO then gives a 64-bit status and the words waiting.
//   Resets: the FIFO side runs on rst_n (core_rst_n, low while the link is
//   down). The SPI side runs on spi_rst_n (mac_rst_n), so it still answers
//   with the link down, and its status says so.
//==========================================================================

module dma_spi_tap
  import top_pkg::*;
  import dma_pkg::*;
#(
    parameter logic [31:0] KEY    = 32'h4F43_5031,  // "OCP1": opens a frame
    parameter int          HOLD_W = 26              // on for 2^26 PCLK, about 2 s
) (
    input  logic             clk,        // PCLK
    input  logic             rst_n,      // the FIFO side: core_rst_n
    input  logic             spi_rst_n,  // the SPI side: mac_rst_n
    input  logic             link_up,

    // the loopback's word, taken when vld & rdy; rdy low only while on
    input  logic             vld,
    input  dma_word_t        dat,
    output logic             rdy,

    // dma_csr bank 9 (BAR0 0xC800), DW addresses: writes 0x180-0x1FF, reads
    // 0x100-0x101
    input  logic             we,
    input  logic      [ 8:0] waddr,
    input  logic      [31:0] wdata,
    input  logic      [ 8:0] raddr,
    output logic      [31:0] rdata
);

  // ID: in the status and at 0xCC00. The FIFO: N dma_fifo of BLOCK words in
  // a row, a block RAM each: 4096 words, 32 KB
  localparam logic [15:0] ID    = 16'h5031;
  localparam int          BLOCK = 512;
  localparam int          N     = 8;
  localparam int          LW    = $clog2(N * BLOCK + 1);

  // ---- The pins ------------------------------------------------------------------
  // JTAG's pins after the configuration (DS1001 3.4): TCK is SCK, TDI MOSI,
  // TMS SS#, TDO MISO. PIN_NAME places each buffer, so its pad has no net
  // here. With them, the chip has no JTAG until the next power-up
  logic sck_i, mosi_i, ss_n_i;
  logic miso;
  logic miso_z;

  CC_IBUF #(
      .PIN_NAME        ("IO_WA_A5"),
      .SCHMITT_TRIGGER (1'b1)
  ) u_sck (
      .I (),
      .Y (sck_i)
  );
  CC_IBUF #(
      .PIN_NAME        ("IO_WA_A4"),
      .SCHMITT_TRIGGER (1'b1)
  ) u_mosi (
      .I (),
      .Y (mosi_i)
  );
  CC_IBUF #(
      .PIN_NAME        ("IO_WA_B4"),
      .SCHMITT_TRIGGER (1'b1)
  ) u_ss_n (
      .I (),
      .Y (ss_n_i)
  );
  // No net leaves MISO's buffer: keep stops synthesis dropping it, and the
  // tap with it (build-ep.sh checks)
  (* keep *)
  CC_TOBUF #(
      .PIN_NAME ("IO_WA_B3")
  ) u_miso (
      .A (miso),
      .T (miso_z),
      .O (  /*LINT:OK*/)
  );

  // ---- SPI in: synchronizers and edges -------------------------------------------
  // Two flops each against metastability; SCK has a third for its edges.
  // So SCK may run up to PCLK / 12
  logic [2:0] sck_q;
  logic [1:0] mosi_q;
  logic [1:0] ss_n_q;

  always_ff @(posedge clk or negedge spi_rst_n) begin
    if (!spi_rst_n) begin
      sck_q  <= '0;
      mosi_q <= '0;
      ss_n_q <= '1;
    end
    else begin
      sck_q  <= {sck_q[1:0], sck_i};
      mosi_q <= {mosi_q[0], mosi_i};
      ss_n_q <= {ss_n_q[0], ss_n_i};
    end
  end

  // Mode 0: MOSI is sampled at a rise, MISO changes at a fall
  logic  sel;
  logic  rise;
  logic  fall;
  assign sel  = ~ss_n_q[1];
  assign rise = sel & sck_q[1] & ~sck_q[2];
  assign fall = sel & ~sck_q[1] & sck_q[2];

  // ---- PIO in: two DWs at 0xCE00-0xCFFF make a word ------------------------------
  // The first DW is the word's low half. A word with the tap off is lost
  logic      on;
  logic      off;
  logic      p_we;
  logic      p_hi;  // the low half is in
  logic      p_vld;
  dma_word_t p_dat;

  assign p_we = we & on & (waddr[8:7] == 2'b11);

  logic  unused_adr;
  assign unused_adr = ^waddr[6:0];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      p_hi  <= 1'b0;
      p_vld <= 1'b0;
      p_dat <= '0;
    end
    else begin
      p_vld <= p_we & p_hi;
      p_hi  <= on & (p_hi ^ p_we);
      if (p_we) begin
        p_dat <= {wdata, p_dat[63:32]};
      end
    end
  end

  // ---- The FIFO: N dma_fifo in a row ---------------------------------------------
  // A PIO word goes first and never waits: with the FIFO full it is lost,
  // and taken shows it. The loopback waits instead, while the tap is on.
  // Off, the FIFO is cleared and the loopback runs as without the tap.
  // c_*[i]: into FIFO i; c_*[N]: out of the last. level: the words held
  logic      [   N:0] c_vld;
  logic      [   N:0] c_rdy;
  dma_word_t          c_dat [N+1];
  logic      [LW-1:0] level;
  logic               push;
  logic               pop;

  assign rdy      = ~on | (c_rdy[0] & ~p_vld);
  assign c_vld[0] = on & (vld | p_vld);
  assign c_dat[0] = p_vld ? p_dat : dat;
  assign c_rdy[N] = pop;
  assign push     = c_vld[0] & c_rdy[0];

  for (genvar i = 0; i < N; i++) begin : g_fifo
    axis_if #(.DATA_W (DMA_WORD_W)) f_in ();
    axis_if #(.DATA_W (DMA_WORD_W)) f_out ();
    logic [$clog2(BLOCK+3)-1:0] f_level;
    logic                       unused;

    dma_fifo #(
        .W     (DMA_WORD_W),
        .DEPTH (BLOCK)
    ) u_fifo (
        .clk    (clk),
        .rst_n  (rst_n),
        .clr    (off),
        .s_axis (f_in),
        .m_axis (f_out),
        .level  (f_level)
    );

    assign f_in.tvalid  = c_vld[i];
    assign f_in.tdata   = c_dat[i];
    assign f_in.tkeep   = '1;
    assign f_in.tuser   = '0;
    assign f_in.tlast   = 1'b1;
    assign c_rdy[i]     = f_in.tready;
    assign c_vld[i+1]   = f_out.tvalid;
    assign c_dat[i+1]   = f_out.tdata;
    assign f_out.tready = c_rdy[i+1];
    assign unused       = ^{f_level, f_out.tkeep, f_out.tuser, f_out.tlast};
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      level <= '0;
    end
    else if (off) begin
      level <= '0;
    end
    else begin
      level <= level + LW'(push) - LW'(pop & c_vld[N]);
    end
  end

  // ---- SPI out: the frame --------------------------------------------------------
  // Key: 32 bits on MOSI after SS# falls. Another key leaves the tap deaf,
  // MISO high-Z, until SS# rises.
  // Then MISO: the status, then the 'left' words waiting at the key, then 0.
  // Status: [63:48] ID, [47] link up, [46:32] level, [31:0] taken
  logic [    30:0] key_sr;  // MOSI's last 31 bits
  logic [     4:0] key_n;  // key bits in; while talking, 1 after the first fall
  logic            talk;  // the key came: MISO drives
  logic            deaf;  // 32 bits came, not the key
  logic [     5:0] bit_n;  // the bit of out_sr on MISO, 0 = MSB
  logic            stat;  // out_sr holds the status
  logic [    63:0] out_sr;
  logic [  LW-1:0] left;  // words still to send in this frame
  logic [HOLD_W:0] hold;  // on while [HOLD_W] is set
  logic [    31:0] taken;  // words into the FIFO since the link came up

  logic [ 31:0] key_now;
  logic         key_hit;
  assign        key_now = {key_sr, mosi_q[1]};
  assign        key_hit = rise & ~talk & ~deaf & (key_n == 5'd31) & (key_now == KEY);

  // A word leaves the FIFO at the rise of its first bit: out_sr has it since
  // the fall before
  assign pop     = rise & talk & ~stat & (bit_n == 6'd0) & (left != '0);

  // host byte A, the lowest, first on MISO
  function automatic dma_word_t bytes_of(input dma_word_t w);
    for (int i = 0; i < 8; i++) begin
      bytes_of[8*i+:8] = w[8*(7-i)+:8];
    end
  endfunction

  assign miso   = out_sr[63];
  assign miso_z = ~(talk & sel);
  assign on     = hold[HOLD_W];
  assign off    = ~on;

  // On: the key or a word read turns the tap on for 2^HOLD_W clocks more
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      hold  <= '0;
      taken <= '0;
    end
    else begin
      if (push) begin
        taken <= taken + 32'd1;
      end
      if (key_hit || pop) begin
        hold <= '1;
      end
      else if (on) begin
        hold <= hold - (HOLD_W + 1)'(1);
      end
    end
  end

  // The frame, on spi_rst_n. A core reset empties the FIFO but not 'left':
  // the rest of that frame is stale words. The reader's sums drop them
  always_ff @(posedge clk or negedge spi_rst_n) begin
    if (!spi_rst_n) begin
      key_sr <= '0;
      key_n  <= '0;
      talk   <= 1'b0;
      deaf   <= 1'b0;
      stat   <= 1'b0;
      left   <= '0;
      bit_n  <= '0;
      out_sr <= '0;
    end
    else if (!sel) begin
      key_n <= '0;
      talk  <= 1'b0;
      deaf  <= 1'b0;
      stat  <= 1'b0;
      left  <= '0;
      bit_n <= '0;
    end
    else if (!talk) begin
      if (rise) begin
        key_sr <= key_now[30:0];
        key_n  <= key_n + 5'd1;
        if (key_hit) begin
          // the status on MISO at once; the fall after the key does not shift
          talk   <= 1'b1;
          stat   <= 1'b1;
          bit_n  <= 6'd63;
          left   <= level;
          out_sr <= {ID, link_up, 15'(level), taken};
        end
        else if (key_n == 5'd31) begin
          deaf <= 1'b1;
        end
      end
    end
    else begin
      if (pop) begin
        left <= left - LW'(1);
      end
      if (fall) begin
        bit_n <= bit_n + 6'd1;
        key_n <= 5'd1;
        if (bit_n != 6'd63) begin
          out_sr <= {out_sr[62:0], 1'b0};
        end
        else if (key_n != 5'd0) begin
          // a word out: the next one, or 0 once 'left' are sent
          stat   <= 1'b0;
          out_sr <= (left != '0) ? bytes_of(c_dat[N]) : '0;
        end
      end
    end
  end

  // 0xCC00: [31:16] ID, [15] on, [14:0] level. 0xCC04: taken
  always_comb begin
    unique case (raddr)
      9'd256:  rdata = {ID, on, 15'(level)};
      9'd257:  rdata = taken;
      default: rdata = '0;
    endcase
  end

endmodule : dma_spi_tap

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 25, 2026
// -----------------------------------------------------------------------------
