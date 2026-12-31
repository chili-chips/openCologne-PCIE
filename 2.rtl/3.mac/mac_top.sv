// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   mac_top: the MAC, between the PIPE and the DLL. mac_rx and mac_tx move the
//   symbols; ltssm says what they do.
//==========================================================================

module mac_top
  import top_pkg::*;
  import pipe_pkg::*;
  import mac_pkg::*;
#(
    // Detect.Quiet and Detect.Active timeout, in us (top_pkg: 12 ms). A bench of
    // two of these MACs may shorten it: both start electrically idle, so neither
    // leaves Detect.Quiet before the timeout
    parameter int DETECT_TIMEOUT_US = MAC_DETECT_TIMEOUT_US
) (
    input  logic rst_n,

    pipe_if.mac  pipe,   // PIPE, MAC side (Reset# comes from the parent)
    mac_if.mac   mac     // to and from the DLL, and the link state
);

  // mac_rx <-> ltssm <-> mac_tx
  rx_os_t  os;
  logic    idle;
  logic    skp;
  logic    pkt_en;
  tx_sel_e ltssm_sel;  // what the LTSSM sends
  tx_sel_e tx_sel;  // ... and what goes: the DLL's words a while longer
  ts_num_t tx_num;
  logic    dis_scr;
  logic    descramble;
  logic    sent;
  logic    eios_sent;
  logic    ltssm_eidle;  // the LTSSM's TxElecIdle

  assign descramble = ~dis_scr;

  mac_rx u_rx (
      .clk        (pipe.pclk),
      .rst_n      (rst_n),
      .pipe_rx    (pipe.rx),
      .rx_status  (pipe.rx_status),
      .rx_valid   (pipe.rx_valid),
      .descramble (descramble),
      .pkt_en     (pkt_en),
      .rx         (mac.rx),
      .rx_err     (mac.rx_err),
      .os         (os),
      .idle       (idle),
      .skp        (skp)
  );

  ltssm #(
      .DETECT_TIMEOUT_US (DETECT_TIMEOUT_US)
  ) u_ltssm (
      .clk          (pipe.pclk),
      .rst_n        (rst_n),
      .phy_status   (pipe.phy_status),
      .rx_status    (pipe.rx_status),
      .rx_elec_idle (pipe.rx_elec_idle),
      .rx_valid     (pipe.rx_valid),
      .power_down   (pipe.power_down),
      .tx_detect_rx (pipe.tx_detect_rx),
      .tx_elec_idle (ltssm_eidle),
      .rx_polarity  (pipe.rx_polarity),
      .os           (os),
      .idle         (idle),
      .skp          (skp),
      .pkt_en       (pkt_en),
      .tx_sel       (ltssm_sel),
      .tx_num       (tx_num),
      .dis_scr      (dis_scr),
      .sent         (sent),
      .eios_sent    (eios_sent),
      .retrain      (mac.retrain),
      .ext_synch    (mac.ext_synch),
      .state        (mac.ltssm_state),
      .link_up      (mac.link_up)
  );

  // Out of L0 (to Recovery), a TLP or DLLP the DLL has begun goes out whole:
  // "The Transmitter may complete any TLP or DLLP in progress" (4.2.6.5). Our
  // choice, as a cut one is lost until its Nak or our replay.
  // The DLL sees L0 a clock late, and its words follow a clock later (dll_top
  // l0, dll_tx). So its words go for DRAIN clocks after L0, and on while they
  // hold a packet
  localparam int DRAIN = 3;

  logic [1:0] drain;  // clocks of DLL words still due after L0
  logic       tail;  // ... and they were last clock
  logic       data_now;

  assign data_now = (ltssm_sel == TX_DATA) | (drain != 2'd0) | (tail & ~mac.tx_free);

  always_comb begin  // if/else: Icarus takes no ?: of enum values (#18)
    if (data_now) begin
      tx_sel = TX_DATA;
    end
    else begin
      tx_sel = ltssm_sel;
    end
  end

  always_ff @(posedge pipe.pclk or negedge rst_n) begin
    if (!rst_n) begin
      drain <= '0;
      tail  <= 1'b0;
    end
    else begin
      tail <= data_now;
      if (mac.ltssm_state == L0) begin
        drain <= 2'(DRAIN);
      end
      else if (drain != 2'd0) begin
        drain <= drain - 2'd1;
      end
    end
  end

  // TxElecIdle: the LTSSM's, held until the first word that starts with COM.
  // mac_tx's words come a PCLK after the LTSSM's state. Without the hold,
  // one word of Idle data left electrical idle ahead of the first TS1 (4.2.4)
  logic eidle_q;  // TxElecIdle last PCLK
  logic com_first;  // this word's symbol 0 is COM

  assign com_first         = pipe.tx.kcode[0] & (pipe.tx.data[7:0] == K_COM);
  assign pipe.tx_elec_idle = ltssm_eidle | (eidle_q & ~com_first);

  always_ff @(posedge pipe.pclk or negedge rst_n) begin
    if (!rst_n) begin
      eidle_q <= 1'b1;
    end
    else begin
      eidle_q <= pipe.tx_elec_idle;
    end
  end

  mac_tx u_tx (
      .clk         (pipe.pclk),
      .rst_n       (rst_n),
      .sel         (tx_sel),
      .num         (tx_num),
      .dis_scr     (dis_scr),
      .tx          (mac.tx),
      .tx_free     (mac.tx_free),
      .tx_bad      (mac.tx_bad),
      .pipe_tx     (pipe.tx),
      .pipe_tx_bad (pipe.tx_bad),
      .sent        (sent),
      .eios_sent   (eios_sent),
      .skp_due     (mac.skp_due)
  );

endmodule : mac_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
