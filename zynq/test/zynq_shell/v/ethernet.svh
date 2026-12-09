// ethernet_top (bsg_axil_ethernet): the controller driven entirely through
// the host, its RGMII pins on a PHY model that checks each frame's preamble,
// SFD and FCS and echoes it back. Each packet is written into the TX buffer,
// sized and sent; the PHY must receive exactly those bytes, and the
// controller must receive the echo, raise irq (RX interrupt enabled), report
// RX pending and the packet's length, and return the same bytes from the RX
// buffer. Clearing RX pending must drop irq.
//
// Some packets are written into the TX buffer with full-word writes, others
// with byte, halfword and word writes at their byte addresses (AXI4-Lite
// strobes, with junk in the lanes not written), followed by an RX buffer read
// right after a narrow write.

localparam addr_t eth_rx_buf_lp     = eth_win_lp + 'h0000;
localparam addr_t eth_tx_buf_lp     = eth_win_lp + 'h0800;
localparam addr_t eth_rx_len_lp     = eth_win_lp + 'h1004;
localparam addr_t eth_rx_pending_lp = eth_win_lp + 'h1010;
localparam addr_t eth_rx_enable_lp  = eth_win_lp + 'h1014;
localparam addr_t eth_tx_send_lp    = eth_win_lp + 'h1018;
localparam addr_t eth_tx_ready_lp   = eth_win_lp + 'h101c;
localparam addr_t eth_tx_len_lp     = eth_win_lp + 'h1028;
localparam addr_t eth_debug_lp      = eth_win_lp + 'h1050;

localparam eth_timeout_lp = 200000; // cycles

int eth_packets_done = 0, eth_bytes_done = 0;

// Sends one packet of random bytes and checks it on the wire and back
task automatic eth_packet(input int size, input bit narrow = 0);
  logic [7:0] pkt [] = new [size];
  data_t data;
  int words = (size + strb_width_lp - 1) / strb_width_lp;
  int phy_first = phy.tx_bytes_log.size();
  foreach (pkt[i]) pkt[i] = 8'($urandom());
  for (int i = 0; ; i++) begin
    if (i == eth_timeout_lp/10) $fatal(1, "ethernet, packet %0d: TX never ready", eth_packets_done);
    host_read(eth_tx_ready_lp, data);
    if (data == 1) break;
    repeat (10) @(posedge clk);
  end
  for (int w = 0; w < words; w++) begin
    data_t word = '0;
    for (int b = 0; b < strb_width_lp; b++)
      if (strb_width_lp*w + b < size) word[8*b+:8] = pkt[strb_width_lp*w + b];
    if (!narrow)
      host_write(eth_tx_buf_lp + strb_width_lp*w, word);
    else begin
      // The word in naturally aligned pieces of a random size (1, 2 or 4
      // bytes), each written at its byte address with only its lanes
      // strobed and junk in the others
      automatic int piece = 1 << $urandom_range($clog2(strb_width_lp));
      for (int off = 0; off < strb_width_lp; off += piece) begin
        automatic strb_t strb = strb_width_lp'(((1 << piece) - 1) << off);
        automatic data_t junk = $urandom();
        for (int b = 0; b < strb_width_lp; b++)
          if (strb[b]) junk[8*b+:8] = word[8*b+:8];
        host_write(eth_tx_buf_lp + strb_width_lp*w + off, junk, strb);
      end
    end
  end
  host_write(eth_tx_len_lp, size);
  host_write(eth_tx_send_lp, 0);
  for (int i = 0; !eth_irq; i++) begin
    if (i == eth_timeout_lp) $fatal(1, "ethernet, packet %0d: no RX interrupt", eth_packets_done);
    @(posedge clk);
  end
  // On the wire: exactly the packet's bytes
  if (phy.tx_bytes_log.size() - phy_first != size)
    $fatal(1, "ethernet, packet %0d: %0d bytes on the wire, sent %0d", eth_packets_done,
           phy.tx_bytes_log.size() - phy_first, size);
  foreach (pkt[i])
    if (phy.tx_bytes_log[phy_first+i] !== pkt[i])
      $fatal(1, "ethernet, packet %0d: byte %0d on the wire is %h, sent %h", eth_packets_done, i,
             phy.tx_bytes_log[phy_first+i], pkt[i]);
  host_check(eth_rx_pending_lp, '1, 1, "ethernet RX pending after receive");
  host_check(eth_rx_len_lp, '1, size, "ethernet RX length");
  // A narrow write (to the TX buffer, past this packet) right before the RX
  // buffer reads: reads must not take its strobes
  if (narrow) host_write(eth_tx_buf_lp + strb_width_lp*words + 1, 32'h0000_ab00, strb_width_lp'('b0010));
  for (int w = 0; w < words; w++) begin
    host_read(eth_rx_buf_lp + strb_width_lp*w, data);
    for (int b = 0; b < strb_width_lp && strb_width_lp*w + b < size; b++)
      if (data[8*b+:8] !== pkt[strb_width_lp*w + b])
        $fatal(1, "ethernet, packet %0d (%0d bytes): byte %0d came back %h, sent %h",
               eth_packets_done, size, strb_width_lp*w + b, data[8*b+:8], pkt[strb_width_lp*w + b]);
  end
  host_write(eth_rx_pending_lp, 1);
  host_check(eth_rx_pending_lp, '1, 0, "ethernet RX pending after clear");
  repeat (2) @(posedge clk);
  if (eth_irq) $fatal(1, "ethernet, packet %0d: irq still high after clearing RX pending", eth_packets_done);
  eth_packets_done++;
  eth_bytes_done += size;
endtask

task automatic eth_test();
  data_t data;
  host_write(eth_rx_enable_lp, 1);
  eth_packet(128);
  eth_packet(61);
  eth_packet(250);
  eth_packet(97, 1);
  eth_packet(200, 1);
  eth_packet(64, 1);
  // Link speed in the debug register: 1000 Mb/s
  host_read(eth_debug_lp, data);
  if (data[1:0] !== 2'b10) $fatal(1, "ethernet: debug info %h: speed %b, expected 10", data, data[1:0]);
  if (phy.tx_len_log.size() != eth_packets_done || phy.rx_frames_sent != eth_packets_done)
    $fatal(1, "ethernet: %0d packets, the PHY received %0d frames and sent %0d",
           eth_packets_done, phy.tx_len_log.size(), phy.rx_frames_sent);
  $display("[PASS] ethernet_top: %0d packets through the PHY and back, %0d bytes",
           eth_packets_done, eth_bytes_done);
endtask
