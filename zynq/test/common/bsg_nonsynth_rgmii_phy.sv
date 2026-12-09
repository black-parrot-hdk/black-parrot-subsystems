// Nonsynthesizable 1000 Mb/s RGMII PHY for testbenches, standing on the
// other end of a MAC's RGMII pins in place of a loopback.
//
// Receive (the MAC's TX): samples rgmii_txd/rgmii_tx_ctl on both edges of
// rgmii_tx_clk (bits 3:0 and TX_EN on the rising edge, bits 7:4 and
// TX_EN ^ TX_ER on the falling one). Each frame must start with seven 0x55
// bytes and 0xD5, have no TX_ER, and end with a frame check sequence that
// matches this model's own CRC-32 of the frame. Each frame's bytes (without
// preamble, SFD and FCS) are logged: tx_bytes_log holds them all in order and
// tx_len_log each frame's length.
//
// Transmit (the MAC's RX): rgmii_rx_clk runs at 125 MHz from time 0. With
// echo_p, every frame received is sent back after an inter-frame gap, with a
// preamble, SFD and FCS this model builds itself. Data is centered on the
// clock edges (it changes a quarter period after each edge).
//
// So every frame is checked against an independent framing and CRC in both
// directions: a loopback would accept a MAC whose TX and RX made the same
// mistake.
module bsg_nonsynth_rgmii_phy
 #(parameter echo_p = 1
   , parameter ifg_bytes_p = 12
   )
  (input                rgmii_tx_clk_i
   , input [3:0]        rgmii_txd_i
   , input              rgmii_tx_ctl_i

   , output logic       rgmii_rx_clk_o
   , output logic [3:0] rgmii_rxd_o
   , output logic       rgmii_rx_ctl_o
   );

  logic [7:0] tx_bytes_log [$];
  int         tx_len_log [$];
  int         rx_frames_sent = 0;

  logic [7:0] echo_q [$];
  int         echo_len_q [$];

  // IEEE 802.3 CRC-32 (reflected, polynomial 0x04C11DB7), as sent in the FCS
  function automatic logic [31:0] crc32(input logic [7:0] bytes [$], input int first, input int n);
    logic [31:0] c = 32'hffff_ffff;
    for (int i = first; i < first + n; i++) begin
      c ^= 32'(bytes[i]);
      repeat (8) c = c[0] ? ((c >> 1) ^ 32'hedb8_8320) : (c >> 1);
    end
    return ~c;
  endfunction

  // Receive
  logic [7:0] frame [$];
  task automatic end_frame();
    automatic int n = frame.size();
    automatic logic [31:0] fcs, crc;
    if (n < 8 + 4) $fatal(1, "rgmii phy: %0d-byte frame, too short for preamble, SFD and FCS", n);
    for (int i = 0; i < 7; i++)
      if (frame[i] !== 8'h55) $fatal(1, "rgmii phy: preamble byte %0d is %h", i, frame[i]);
    if (frame[7] !== 8'hd5) $fatal(1, "rgmii phy: SFD is %h", frame[7]);
    fcs = {frame[n-1], frame[n-2], frame[n-3], frame[n-4]};
    crc = crc32(frame, 8, n - 12);
    if (fcs !== crc) $fatal(1, "rgmii phy: %0d-byte frame has FCS %h, its CRC is %h", n - 12, fcs, crc);
    for (int i = 8; i < n - 4; i++) begin
      tx_bytes_log.push_back(frame[i]);
      if (echo_p) echo_q.push_back(frame[i]);
    end
    tx_len_log.push_back(n - 12);
    if (echo_p) echo_len_q.push_back(n - 12);
    frame.delete();
  endtask

  // Until the MAC is out of reset its pins are noise: frames count only once
  // the line has been idle (TX_EN and TX_ER low)
  bit synced = 1'b0;
  initial forever begin
    logic [3:0] lo, hi;
    logic en, er;
    @(posedge rgmii_tx_clk_i);
    lo = rgmii_txd_i;
    en = rgmii_tx_ctl_i;
    @(negedge rgmii_tx_clk_i);
    hi = rgmii_txd_i;
    er = en ^ rgmii_tx_ctl_i;
    if (!synced) begin
      synced = (en === 1'b0) && (er === 1'b0);
    end else if (en === 1'b1) begin
      if (er !== 1'b0) $fatal(1, "rgmii phy: TX_ER during a frame");
      frame.push_back({hi, lo});
    end else if (frame.size() != 0)
      end_frame();
  end

  // Transmit
  initial begin
    rgmii_rx_clk_o = 1'b0;
    forever #4 rgmii_rx_clk_o = ~rgmii_rx_clk_o;
  end

  task automatic send_byte(input logic [7:0] b);
    @(negedge rgmii_rx_clk_o);
    #2 {rgmii_rx_ctl_o, rgmii_rxd_o} = {1'b1, b[3:0]};
    @(posedge rgmii_rx_clk_o);
    #2 {rgmii_rx_ctl_o, rgmii_rxd_o} = {1'b1, b[7:4]};
  endtask

  task automatic idle_byte();
    @(negedge rgmii_rx_clk_o);
    #2 {rgmii_rx_ctl_o, rgmii_rxd_o} = '0;
    @(posedge rgmii_rx_clk_o);
    #2 {rgmii_rx_ctl_o, rgmii_rxd_o} = '0;
  endtask

  initial begin
    {rgmii_rx_ctl_o, rgmii_rxd_o} = '0;
    forever begin
      automatic logic [7:0] bytes [$];
      automatic logic [31:0] fcs;
      automatic int n;
      while (echo_len_q.size() == 0) idle_byte();
      n = echo_len_q.pop_front();
      for (int i = 0; i < n; i++) bytes.push_back(echo_q.pop_front());
      fcs = crc32(bytes, 0, n);
      repeat (ifg_bytes_p) idle_byte();
      repeat (7) send_byte(8'h55);
      send_byte(8'hd5);
      foreach (bytes[i]) send_byte(bytes[i]);
      for (int i = 0; i < 4; i++) send_byte(fcs[8*i+:8]);
      idle_byte();
      rx_frames_sent++;
    end
  end

endmodule
