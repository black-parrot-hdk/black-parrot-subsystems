// uart_bridge_top (bsg_axil_uart_bridge): the bridge polls a UART Lite
// (bsg_nonsynth_uartlite) over its uart port, assembles 8 received bytes into
// a bsg_uart_pkt_s, performs the read or write it describes on its ui port
// (into the shared memory), and sends each read's data back through the UART
// TX register, least significant byte first.
//
// Random read and write packets (random port bit, which the bridge ignores)
// are pushed into the RX FIFO in bursts. Checks: every write reaches its port
// at addr30to2<<2 with its data, every read's 4 TX bytes equal the word last
// written there (or the memory's initial data), requests are performed in
// packet order, and the bridge only reads STAT/RX and writes TX, never
// reading an empty RX FIFO.

localparam uart_num_addrs_lp = 32;
localparam uart_num_pkts_lp  = 300;
localparam uart_burst_max_lp = 6;

// Must match bsg_uart_pkt_s in the bridge; byte 0 is sent first
typedef struct packed {
  logic [31:0] data;
  logic [29:0] addr30to2;
  logic        wr_not_rd;
  logic        port;
} uart_pkt_s;

task automatic uart_send_pkt(input uart_pkt_s pkt);
  logic [63:0] bits = pkt;
  for (int i = 0; i < 8; i++) uartlite.push_rx(bits[8*i+:8]);
endtask

task automatic uart_test();
  automatic addr_t addrs [uart_num_addrs_lp];
  automatic data_t model [addr_t];
  // Expected results, in packet order
  automatic addr_t exp_w_addr [$], exp_r_addr [$];
  automatic data_t exp_w_data [$], exp_r_data [$];
  for (int i = 0; i < uart_num_addrs_lp; i++)
    addrs[i] = 32'h2000_0000 | ({$urandom()} & 32'h0fff_fffc);
  for (int sent = 0; sent < uart_num_pkts_lp; ) begin
    // A burst of packets, then wait for the bridge to drain the RX FIFO
    for (int b = $urandom_range(uart_burst_max_lp, 1); b > 0 && sent < uart_num_pkts_lp; b--, sent++) begin
      automatic uart_pkt_s pkt;
      automatic addr_t a = addrs[$urandom_range(uart_num_addrs_lp-1)];
      pkt.data      = $urandom();
      pkt.addr30to2 = a[31:2];
      pkt.wr_not_rd = 1'($urandom_range(1));
      pkt.port      = 1'($urandom_range(1));
      if (pkt.wr_not_rd) begin
        model[a] = pkt.data;
        exp_w_addr.push_back(a);
        exp_w_data.push_back(pkt.data);
      end else begin
        exp_r_addr.push_back(a);
        exp_r_data.push_back(model.exists(a) ? model[a] : mem.init_data(a));
      end
      uart_send_pkt(pkt);
    end
    while (uartlite.rx_q.size() != 0) @(posedge clk);
  end
  // Wait for the last responses
  for (int i = 0; uartlite.tx_log.size() < 4*exp_r_addr.size() || mon_ui.bresp_log.size() < exp_w_addr.size(); i++) begin
    if (i == 100000)
      $fatal(1, "uart: gave up waiting for responses: %0d of %0d TX bytes, %0d of %0d writes",
             uartlite.tx_log.size(), 4*exp_r_addr.size(), mon_ui.bresp_log.size(), exp_w_addr.size());
    @(posedge clk);
  end
  repeat (200) @(posedge clk);
  if (mon_ui.w_addr_log.size() != exp_w_addr.size())
    $fatal(1, "uart: %0d writes on its memory port, expected %0d", mon_ui.w_addr_log.size(), exp_w_addr.size());
  if (mon_ui.r_addr_log.size() != exp_r_addr.size())
    $fatal(1, "uart: %0d reads on its memory port, expected %0d", mon_ui.r_addr_log.size(), exp_r_addr.size());
  if (uartlite.tx_log.size() != 4*exp_r_addr.size())
    $fatal(1, "uart: %0d bytes transmitted, expected %0d", uartlite.tx_log.size(), 4*exp_r_addr.size());
  foreach (exp_w_addr[i])
    if (mon_ui.w_addr_log[i] !== exp_w_addr[i] || mon_ui.w_data_log[i] !== exp_w_data[i])
      $fatal(1, "uart: write %0d: %h to %h, expected %h to %h",
             i, mon_ui.w_data_log[i], mon_ui.w_addr_log[i], exp_w_data[i], exp_w_addr[i]);
  foreach (exp_r_addr[i]) begin
    automatic data_t tx_word =
      {uartlite.tx_log[4*i+3], uartlite.tx_log[4*i+2], uartlite.tx_log[4*i+1], uartlite.tx_log[4*i]};
    if (mon_ui.r_addr_log[i] !== exp_r_addr[i])
      $fatal(1, "uart: read %0d of %h, expected %h", i, mon_ui.r_addr_log[i], exp_r_addr[i]);
    if (tx_word !== exp_r_data[i])
      $fatal(1, "uart: read %0d of %h transmitted %h, expected %h", i, exp_r_addr[i], tx_word, exp_r_data[i]);
  end
  foreach (model[a])
    if (mem.load(a) !== model[a]) $fatal(1, "uart: memory at %h holds %h, expected %h", a, mem.load(a), model[a]);
  if (uartlite.bad_log.size() != 0) $fatal(1, "uart: unexpected UART register access: %s", uartlite.bad_log[0]);
  if (uartlite.rx_underflows != 0) $fatal(1, "uart: %0d reads of an empty RX FIFO", uartlite.rx_underflows);
  $display("[PASS] uart_bridge_top: %0d packets (%0d writes, %0d reads), %0d STAT polls",
           uart_num_pkts_lp, exp_w_addr.size(), exp_r_addr.size(), uartlite.stat_reads);
endtask
