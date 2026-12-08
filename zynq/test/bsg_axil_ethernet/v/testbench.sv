// bsg_axil_ethernet: the ethernet controller driven entirely through the
// AXI4-Lite client port (random backpressure), with its RGMII TX looped back
// to its RGMII RX. Each packet is written into the TX buffer, sized and sent;
// the controller must receive it back, raise irq_o (RX interrupt enabled),
// report RX pending and the packet's length, and return the same bytes from
// the RX buffer. Clearing RX pending must drop irq_o.
//
// Some packets are written into the TX buffer with full-word writes, others
// with byte, halfword and word writes at their byte addresses (AXI4-Lite
// strobes, with junk in the lanes not written), followed by an RX buffer read
// right after a narrow write.

module testbench;

  localparam addr_width_lp = 32;
  localparam data_width_lp = 32;
  localparam strb_width_lp = data_width_lp/8;

  // Register map (ethernet_control_unit)
  localparam rx_buf_lp     = 'h0000;
  localparam tx_buf_lp     = 'h0800;
  localparam rx_len_lp     = 'h1004;
  localparam rx_pending_lp = 'h1010;
  localparam rx_enable_lp  = 'h1014;
  localparam tx_send_lp    = 'h1018;
  localparam tx_ready_lp   = 'h101c;
  localparam tx_len_lp     = 'h1028;
  localparam debug_lp      = 'h1050;

  localparam timeout_lp = 100000; // cycles

  logic clk = 1'b0, clk250 = 1'b0;
  always #5 clk = ~clk;
  always #2 clk250 = ~clk250;

  logic reset = 1'b1, clk250_reset = 1'b1, tx_clk_gen_reset = 1'b1, tx_reset = 1'b1, rx_reset = 1'b1;
  logic tx_clk, rx_clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  logic [addr_width_lp-1:0] awaddr, araddr;
  logic [2:0] awprot, arprot;
  logic awvalid, awready, wvalid, wready, bvalid, bready;
  logic arvalid, arready, rvalid, rready;
  logic [data_width_lp-1:0] wdata, rdata;
  logic [strb_width_lp-1:0] wstrb;
  logic [1:0] bresp, rresp;

  logic rgmii_clk, rgmii_ctl, irq;
  logic [3:0] rgmii_d;

  bsg_axil_ethernet
   #(.axil_data_width_p(data_width_lp), .axil_addr_width_p(addr_width_lp))
   dut
    (.clk_i(clk), .reset_i(reset)
     ,.clk250_i(clk250), .clk250_reset_i(clk250_reset)
     ,.tx_clk_gen_reset_i(tx_clk_gen_reset)
     ,.tx_clk_o(tx_clk), .tx_reset_i(tx_reset)
     ,.rx_clk_o(rx_clk), .rx_reset_i(rx_reset)
     ,.iodelay_ref_clk_i(1'b0)

     ,.s00_axi_awaddr(awaddr), .s00_axi_awprot(awprot), .s00_axi_awvalid(awvalid), .s00_axi_awready(awready)
     ,.s00_axi_wdata(wdata), .s00_axi_wstrb(wstrb), .s00_axi_wvalid(wvalid), .s00_axi_wready(wready)
     ,.s00_axi_bresp(bresp), .s00_axi_bvalid(bvalid), .s00_axi_bready(bready)
     ,.s00_axi_araddr(araddr), .s00_axi_arprot(arprot), .s00_axi_arvalid(arvalid), .s00_axi_arready(arready)
     ,.s00_axi_rdata(rdata), .s00_axi_rresp(rresp), .s00_axi_rvalid(rvalid), .s00_axi_rready(rready)

     // Loopback
     ,.rgmii_rx_clk_i(rgmii_clk), .rgmii_rxd_i(rgmii_d), .rgmii_rx_ctl_i(rgmii_ctl)
     ,.rgmii_tx_clk_o(rgmii_clk), .rgmii_txd_o(rgmii_d), .rgmii_tx_ctl_o(rgmii_ctl)

     ,.irq_o(irq)
     );

  bsg_nonsynth_axil_master
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   master
    (.clk_i(clk), .reset_i(reset)
     ,.awaddr_o(awaddr), .awprot_o(awprot), .awvalid_o(awvalid), .awready_i(awready)
     ,.wdata_o(wdata), .wstrb_o(wstrb), .wvalid_o(wvalid), .wready_i(wready)
     ,.bresp_i(bresp), .bvalid_i(bvalid), .bready_o(bready)
     ,.araddr_o(araddr), .arprot_o(arprot), .arvalid_o(arvalid), .arready_i(arready)
     ,.rdata_i(rdata), .rresp_i(rresp), .rvalid_i(rvalid), .rready_o(rready)
     );

  task automatic reg_write(input logic [addr_width_lp-1:0] addr, input logic [data_width_lp-1:0] data
                           , input logic [strb_width_lp-1:0] strb = '1);
    int idx = master.writes_posted;
    master.post_write(addr, data, strb);
    for (int i = 0; master.bresp_log.size() <= idx; i++) begin
      if (i == 1000) $fatal(1, "write of %h to %h got no write response", data, addr);
      @(posedge clk);
    end
    if (master.bresp_log[idx] !== 2'b00) $fatal(1, "write to %h responded %b", addr, master.bresp_log[idx]);
  endtask

  task automatic reg_read(input logic [addr_width_lp-1:0] addr, output logic [data_width_lp-1:0] data);
    int idx = master.reads_posted;
    master.post_read(addr);
    for (int i = 0; master.rdata_log.size() <= idx; i++) begin
      if (i == 1000) $fatal(1, "read of %h got no read response", addr);
      @(posedge clk);
    end
    if (master.rresp_log[idx] !== 2'b00) $fatal(1, "read of %h responded %b", addr, master.rresp_log[idx]);
    data = master.rdata_log[idx];
  endtask

  task automatic reg_expect(input logic [addr_width_lp-1:0] addr, input logic [data_width_lp-1:0] expected, input string what);
    logic [data_width_lp-1:0] data;
    reg_read(addr, data);
    if (data !== expected) $fatal(1, "%s: %h reads %h, expected %h", what, addr, data, expected);
  endtask

  int packets_done = 0, bytes_done = 0;

  // Sends one packet of random bytes and checks that it comes back
  task automatic loopback(input int size, input bit narrow = 0);
    logic [7:0] pkt [] = new [size];
    logic [data_width_lp-1:0] data;
    int words = (size + strb_width_lp - 1) / strb_width_lp;

    foreach (pkt[i]) pkt[i] = 8'($urandom());

    for (int i = 0; ; i++) begin
      if (i == timeout_lp/10) $fatal(1, "packet %0d: TX never ready", packets_done);
      reg_read(tx_ready_lp, data);
      if (data == 1) break;
      repeat (10) @(posedge clk);
    end

    for (int w = 0; w < words; w++) begin
      logic [data_width_lp-1:0] word = '0;
      for (int b = 0; b < strb_width_lp; b++)
        if (strb_width_lp*w + b < size) word[8*b+:8] = pkt[strb_width_lp*w + b];
      if (!narrow)
        reg_write(tx_buf_lp + strb_width_lp*w, word);
      else begin
        // The word in naturally aligned pieces of a random size (1, 2 or 4
        // bytes), each written at its byte address with only its lanes
        // strobed and junk in the others
        automatic int piece = 1 << $urandom_range($clog2(strb_width_lp));
        for (int off = 0; off < strb_width_lp; off += piece) begin
          automatic logic [strb_width_lp-1:0] strb = strb_width_lp'(((1 << piece) - 1) << off);
          automatic logic [data_width_lp-1:0] data = $urandom();
          for (int b = 0; b < strb_width_lp; b++)
            if (strb[b]) data[8*b+:8] = word[8*b+:8];
          reg_write(tx_buf_lp + strb_width_lp*w + off, data, strb);
        end
      end
    end
    reg_write(tx_len_lp, size);
    reg_write(tx_send_lp, 0);

    for (int i = 0; !irq; i++) begin
      if (i == timeout_lp) $fatal(1, "packet %0d: no RX interrupt", packets_done);
      @(posedge clk);
    end
    reg_expect(rx_pending_lp, 1, "RX pending after receive");
    reg_expect(rx_len_lp, size, "RX length");
    // A narrow write (to the TX buffer, past this packet) right before the
    // RX buffer reads: reads must not take its strobes
    if (narrow) reg_write(tx_buf_lp + strb_width_lp*words + 1, 32'h0000_ab00, strb_width_lp'('b0010));
    for (int w = 0; w < words; w++) begin
      reg_read(rx_buf_lp + strb_width_lp*w, data);
      for (int b = 0; b < strb_width_lp && strb_width_lp*w + b < size; b++)
        if (data[8*b+:8] !== pkt[strb_width_lp*w + b])
          $fatal(1, "packet %0d (%0d bytes): byte %0d came back %h, sent %h",
                 packets_done, size, strb_width_lp*w + b, data[8*b+:8], pkt[strb_width_lp*w + b]);
    end

    reg_write(rx_pending_lp, 1);
    reg_expect(rx_pending_lp, 0, "RX pending after clear");
    repeat (2) @(posedge clk);
    if (irq) $fatal(1, "packet %0d: irq_o still high after clearing RX pending", packets_done);

    packets_done++;
    bytes_done += size;
  endtask

  initial begin
    // Reset order from zynq/test/ethernet (clk250, then TX and RX, then the
    // AXI side), holding each reset for several cycles of its own clock: the
    // TX and RX clocks are generated from clk250 and only run once
    // clk250_reset is released
    @(posedge clk250);
    tx_clk_gen_reset = 1'b0;
    repeat (10) @(posedge clk250);
    clk250_reset = 1'b0;
    repeat (10) @(posedge tx_clk);
    tx_reset = 1'b0;
    repeat (10) @(posedge rx_clk);
    rx_reset = 1'b0;
    repeat (10) @(posedge clk);
    reset = 1'b0;

    reg_write(rx_enable_lp, 1);
    loopback(128);
    loopback(61);
    loopback(250);
    loopback(97, 1);
    loopback(200, 1);
    loopback(64, 1);

    // Link speed in the debug register: 1000 Mb/s
    begin
      logic [data_width_lp-1:0] data;
      reg_read(debug_lp, data);
      if (data[1:0] !== 2'b10) $fatal(1, "debug info %h: speed %b, expected 10", data, data[1:0]);
    end

    $display("[PASS] bsg_axil_ethernet: %0d packets looped back, %0d bytes, %0d register writes, %0d reads",
             packets_done, bytes_done, master.writes_posted, master.reads_posted);
    $finish;
  end

  initial begin
    #10ms;
    $fatal(1, "timed out");
  end

endmodule
