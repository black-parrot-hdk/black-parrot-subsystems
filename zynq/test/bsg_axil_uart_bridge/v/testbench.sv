// bsg_axil_uart_bridge: the bridge polls a UART Lite (modelled by
// bsg_nonsynth_uartlite) over its uart_axil master port, assembles 8 received
// bytes into a bsg_uart_pkt_s, performs the read or write it describes on its
// ui_axil master port (a memory BFM here), and sends each read's data back
// through the UART TX register, least significant byte first.
//
// Random read and write packets (random port bit, which the bridge ignores)
// are pushed into the RX FIFO in bursts. Checks: every write reaches the
// memory at addr30to2<<2 with its data, every read's 4 TX bytes equal the
// word last written there (or the memory's initial data), requests are
// performed in packet order, and the bridge only reads STAT/RX and writes TX,
// never reading an empty RX FIFO.

module testbench;

  localparam addr_width_lp  = 32;
  localparam data_width_lp  = 32;
  localparam strb_width_lp  = data_width_lp/8;
  localparam uart_base_lp   = 32'h4060_0000;
  localparam num_addrs_lp   = 32;
  localparam num_pkts_lp    = 300;
  localparam burst_max_lp   = 6;

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  `define AXIL_WIRES(p) \
    logic [addr_width_lp-1:0] p``_awaddr, p``_araddr; \
    logic [2:0] p``_awprot, p``_arprot; \
    logic p``_awvalid, p``_awready, p``_wvalid, p``_wready, p``_bvalid, p``_bready; \
    logic p``_arvalid, p``_arready, p``_rvalid, p``_rready; \
    logic [data_width_lp-1:0] p``_wdata, p``_rdata; \
    logic [strb_width_lp-1:0] p``_wstrb; \
    logic [1:0] p``_bresp, p``_rresp;

  `AXIL_WIRES(uart)
  `AXIL_WIRES(ui)

  // Ports named <prefix><signal><dir>, e.g. uart_axil_awaddr_o
  `define AXIL_CONNECT(prefix, dir_o, dir_i, w) \
    .prefix``awaddr``dir_o(w``_awaddr), .prefix``awprot``dir_o(w``_awprot) \
    ,.prefix``awvalid``dir_o(w``_awvalid), .prefix``awready``dir_i(w``_awready) \
    ,.prefix``wdata``dir_o(w``_wdata), .prefix``wstrb``dir_o(w``_wstrb) \
    ,.prefix``wvalid``dir_o(w``_wvalid), .prefix``wready``dir_i(w``_wready) \
    ,.prefix``bresp``dir_i(w``_bresp), .prefix``bvalid``dir_i(w``_bvalid) \
    ,.prefix``bready``dir_o(w``_bready) \
    ,.prefix``araddr``dir_o(w``_araddr), .prefix``arprot``dir_o(w``_arprot) \
    ,.prefix``arvalid``dir_o(w``_arvalid), .prefix``arready``dir_i(w``_arready) \
    ,.prefix``rdata``dir_i(w``_rdata), .prefix``rresp``dir_i(w``_rresp) \
    ,.prefix``rvalid``dir_i(w``_rvalid), .prefix``rready``dir_o(w``_rready)

  `define BFM_CONNECT(dir_o, dir_i, w) \
    .awaddr``dir_o(w``_awaddr), .awprot``dir_o(w``_awprot) \
    ,.awvalid``dir_o(w``_awvalid), .awready``dir_i(w``_awready) \
    ,.wdata``dir_o(w``_wdata), .wstrb``dir_o(w``_wstrb) \
    ,.wvalid``dir_o(w``_wvalid), .wready``dir_i(w``_wready) \
    ,.bresp``dir_i(w``_bresp), .bvalid``dir_i(w``_bvalid) \
    ,.bready``dir_o(w``_bready) \
    ,.araddr``dir_o(w``_araddr), .arprot``dir_o(w``_arprot) \
    ,.arvalid``dir_o(w``_arvalid), .arready``dir_i(w``_arready) \
    ,.rdata``dir_i(w``_rdata), .rresp``dir_i(w``_rresp) \
    ,.rvalid``dir_i(w``_rvalid), .rready``dir_o(w``_rready)

  bsg_axil_uart_bridge
   #(.uart_axil_data_width_p(data_width_lp), .uart_axil_addr_width_p(addr_width_lp)
     ,.uart_base_addr_p(uart_base_lp)
     ,.ui_axil_data_width_p(data_width_lp), .ui_axil_addr_width_p(addr_width_lp)
     )
   dut
    (.clk_i(clk), .reset_i(reset)
     ,`AXIL_CONNECT(uart_axil_, _o, _i, uart)
     ,`AXIL_CONNECT(ui_axil_, _o, _i, ui)
     );

  bsg_nonsynth_uartlite
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp), .base_addr_p(uart_base_lp))
   uart
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_i, _o, uart));

  bsg_nonsynth_axil_mem
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   mem
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_i, _o, ui));

  // Must match bsg_uart_pkt_s in the bridge; byte 0 is sent first
  typedef struct packed {
    logic [31:0] data;
    logic [29:0] addr30to2;
    logic        wr_not_rd;
    logic        port;
  } uart_pkt_s;

  logic [addr_width_lp-1:0] addrs [num_addrs_lp];
  logic [data_width_lp-1:0] model [logic [addr_width_lp-1:0]];

  // Expected results, in packet order
  logic [addr_width_lp-1:0] exp_w_addr [$], exp_r_addr [$];
  logic [data_width_lp-1:0] exp_w_data [$], exp_r_data [$];

  task automatic send_pkt(input uart_pkt_s pkt);
    logic [63:0] bits = pkt;
    for (int i = 0; i < 8; i++) uart.push_rx(bits[8*i+:8]);
  endtask

  initial begin
    for (int i = 0; i < num_addrs_lp; i++)
      addrs[i] = {$urandom()} & ~(addr_width_lp'(strb_width_lp-1));

    repeat (5) @(posedge clk);
    reset = 1'b0;

    for (int sent = 0; sent < num_pkts_lp; ) begin
      // A burst of packets, then wait for the bridge to drain the RX FIFO
      for (int b = $urandom_range(burst_max_lp, 1); b > 0 && sent < num_pkts_lp; b--, sent++) begin
        automatic uart_pkt_s pkt;
        automatic logic [addr_width_lp-1:0] a = addrs[$urandom_range(num_addrs_lp-1)];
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
        send_pkt(pkt);
      end
      while (uart.rx_q.size() != 0) @(posedge clk);
    end

    // Wait for the last responses
    for (int i = 0; uart.tx_log.size() < 4*exp_r_addr.size() || mem.w_addr_log.size() < exp_w_addr.size(); i++) begin
      if (i == 10000)
        $fatal(1, "gave up waiting for responses: %0d of %0d TX bytes, %0d of %0d writes",
               uart.tx_log.size(), 4*exp_r_addr.size(), mem.w_addr_log.size(), exp_w_addr.size());
      @(posedge clk);
    end
    repeat (200) @(posedge clk);

    if (mem.w_addr_log.size() != exp_w_addr.size())
      $fatal(1, "%0d writes reached the memory, expected %0d", mem.w_addr_log.size(), exp_w_addr.size());
    if (mem.r_addr_log.size() != exp_r_addr.size())
      $fatal(1, "%0d reads reached the memory, expected %0d", mem.r_addr_log.size(), exp_r_addr.size());
    if (uart.tx_log.size() != 4*exp_r_addr.size())
      $fatal(1, "%0d bytes transmitted, expected %0d", uart.tx_log.size(), 4*exp_r_addr.size());
    foreach (exp_w_addr[i]) begin
      if (mem.w_addr_log[i] !== exp_w_addr[i] || mem.w_data_log[i] !== exp_w_data[i])
        $fatal(1, "write %0d: %h to %h, expected %h to %h",
               i, mem.w_data_log[i], mem.w_addr_log[i], exp_w_data[i], exp_w_addr[i]);
    end
    foreach (exp_r_addr[i]) begin
      automatic logic [data_width_lp-1:0] tx_word =
        {uart.tx_log[4*i+3], uart.tx_log[4*i+2], uart.tx_log[4*i+1], uart.tx_log[4*i]};
      if (mem.r_addr_log[i] !== exp_r_addr[i])
        $fatal(1, "read %0d of %h, expected %h", i, mem.r_addr_log[i], exp_r_addr[i]);
      if (tx_word !== exp_r_data[i])
        $fatal(1, "read %0d of %h transmitted %h, expected %h", i, exp_r_addr[i], tx_word, exp_r_data[i]);
    end
    foreach (model[a])
      if (mem.load(a) !== model[a]) $fatal(1, "memory at %h holds %h, expected %h", a, mem.load(a), model[a]);
    if (uart.bad_log.size() != 0) $fatal(1, "unexpected UART register access: %s", uart.bad_log[0]);
    if (uart.rx_underflows != 0) $fatal(1, "%0d reads of an empty RX FIFO", uart.rx_underflows);

    $display("[PASS] bsg_axil_uart_bridge: %0d packets (%0d writes, %0d reads), %0d STAT polls",
             num_pkts_lp, exp_w_addr.size(), exp_r_addr.size(), uart.stat_reads);
    $finish;
  end

  initial begin
    #10ms;
    $fatal(1, "timed out");
  end

endmodule
