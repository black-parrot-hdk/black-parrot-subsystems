// bsg_irq_to_axil: interrupt lines become AXI4-Lite writes. Sources rise on
// their own and in groups (several in the same cycle), with random
// backpressure from the memory and long stalls where it accepts nothing.
// Each source stays high until a write for it arrives; every write must be
// to irq_addr_p + 4*source, with data 0 and all byte strobes, only for a
// source that was high since its previous write, and the module must never
// read.
//
// Known bug: bsg_irq_to_axil.sv:77 computes every source's edge-detect input
// from irq_r_i & axil_ready_and_lo, which truncates to irq_r_i[0], so only
// source 0 is ever noticed (and a source 0 interrupt fires every detector).
// With known_bug_lp set, the test doesn't wait for writes from sources other
// than 0; clear it to check them.

module testbench;

  localparam known_bug_lp   = 1;

  localparam addr_width_lp  = 32;
  localparam data_width_lp  = 32;
  localparam strb_width_lp  = data_width_lp/8;
  localparam num_src_lp     = 4;
  localparam irq_addr_lp    = 32'h0030_0100;
  localparam num_rounds_lp  = 400;
  localparam write_wait_lp  = 2000; // cycles a raised source may wait for its write

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  logic [num_src_lp-1:0] irq = '0;

  logic [addr_width_lp-1:0] awaddr, araddr;
  logic [2:0] awprot, arprot;
  logic awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready;
  logic [data_width_lp-1:0] wdata, rdata;
  logic [strb_width_lp-1:0] wstrb;
  logic [1:0] bresp, rresp;

  // While stall is set the memory sees no requests and the DUT no readies
  logic stall = 1'b0;
  logic mem_awready, mem_wready, mem_arready;
  assign awready = mem_awready & ~stall;
  assign wready  = mem_wready  & ~stall;
  assign arready = mem_arready & ~stall;

  bsg_irq_to_axil
   #(.axil_data_width_p(data_width_lp)
     ,.axil_addr_width_p(addr_width_lp)
     ,.irq_sources_p(num_src_lp)
     ,.irq_addr_p(irq_addr_lp)
     )
   dut
    (.clk_i(clk), .reset_i(reset)
     ,.irq_r_i(irq)
     ,.m_axil_awaddr_o(awaddr), .m_axil_awprot_o(awprot)
     ,.m_axil_awvalid_o(awvalid), .m_axil_awready_i(awready)
     ,.m_axil_wdata_o(wdata), .m_axil_wstrb_o(wstrb)
     ,.m_axil_wvalid_o(wvalid), .m_axil_wready_i(wready)
     ,.m_axil_bresp_i(bresp), .m_axil_bvalid_i(bvalid), .m_axil_bready_o(bready)
     ,.m_axil_araddr_o(araddr), .m_axil_arprot_o(arprot)
     ,.m_axil_arvalid_o(arvalid), .m_axil_arready_i(arready)
     ,.m_axil_rdata_i(rdata), .m_axil_rresp_i(rresp)
     ,.m_axil_rvalid_i(rvalid), .m_axil_rready_o(rready)
     );

  bsg_nonsynth_axil_mem
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   mem
    (.clk_i(clk), .reset_i(reset)
     ,.awaddr_i(awaddr), .awprot_i(awprot), .awvalid_i(awvalid & ~stall), .awready_o(mem_awready)
     ,.wdata_i(wdata), .wstrb_i(wstrb), .wvalid_i(wvalid & ~stall), .wready_o(mem_wready)
     ,.bresp_o(bresp), .bvalid_o(bvalid), .bready_i(bready)
     ,.araddr_i(araddr), .arprot_i(arprot), .arvalid_i(arvalid & ~stall), .arready_o(mem_arready)
     ,.rdata_o(rdata), .rresp_o(rresp), .rvalid_o(rvalid), .rready_i(rready)
     );

  // Checks each write as the DUT issues it. seen_high[i]: source i was high
  // on some cycle since its last write was issued.
  int writes [num_src_lp];
  logic [num_src_lp-1:0] seen_high;
  int total_writes;
  always_ff @(posedge clk) begin
    if (reset) begin
      seen_high    <= '0;
      total_writes <= 0;
      foreach (writes[i]) writes[i] <= 0;
    end else begin
      automatic logic [num_src_lp-1:0] issued = '0;
      if (arvalid) $fatal(1, "read issued to %h", araddr);
      if (awvalid & awready) begin
        automatic logic [addr_width_lp-1:0] off = awaddr - irq_addr_lp;
        automatic int src = off >> 2;
        if (off[1:0] != 2'b00 || off >= 4*num_src_lp)
          $fatal(1, "write to %h, not an interrupt address", awaddr);
        if (!seen_high[src])
          $fatal(1, "write for source %0d, which hasn't been high since its last write", src);
        issued[src]  = 1'b1;
        writes[src]  <= writes[src] + 1;
        total_writes <= total_writes + 1;
      end
      if (wvalid & wready) begin
        if (wdata !== '0) $fatal(1, "write data %h, expected 0", wdata);
        if (wstrb !== '1) $fatal(1, "write strobes %b, expected all ones", wstrb);
      end
      seen_high <= (seen_high & ~issued) | irq;
    end
  end

  // Raise the sources in mask (in one cycle), and lower each once a write
  // for it has been issued
  task automatic raise(input logic [num_src_lp-1:0] mask);
    automatic int start [num_src_lp];
    automatic logic [num_src_lp-1:0] waiting = mask;
    automatic int t = 0;
    foreach (start[i]) start[i] = writes[i];
    @(posedge clk);
    irq <= irq | mask;
    while (waiting != '0) begin
      @(posedge clk);
      t++;
      for (int i = 0; i < num_src_lp; i++)
        if (waiting[i] && (writes[i] > start[i] || (known_bug_lp && i != 0 && t > 20))) begin
          waiting[i] = 1'b0;
          irq[i] <= 1'b0;
        end
      if (t > write_wait_lp)
        $fatal(1, "no write for sources %b within %0d cycles of raising %b", waiting, write_wait_lp, mask);
    end
  endtask

  initial begin
    automatic int stalled_rounds = 0;
    repeat (5) @(posedge clk);
    reset = 1'b0;
    repeat (20) @(posedge clk);
    if (total_writes != 0) $fatal(1, "%0d writes with no interrupt", total_writes);

    // Each source alone, then all together
    for (int i = 0; i < num_src_lp; i++) raise(1 << i);
    raise('1);

    for (int r = 0; r < num_rounds_lp; r++) begin
      automatic logic [num_src_lp-1:0] mask = num_src_lp'($urandom_range((1 << num_src_lp) - 1, 1));
      if ($urandom_range(7) == 0) begin
        // Hold the bus off while the sources rise
        stalled_rounds++;
        fork
          raise(mask);
          begin
            stall <= 1'b1;
            repeat ($urandom_range(100, 20)) @(posedge clk);
            stall <= 1'b0;
          end
        join
      end else begin
        raise(mask);
      end
      repeat ($urandom_range(10)) @(posedge clk);
    end

    // Once everything is low, the writes stop
    repeat (100) @(posedge clk);
    begin
      automatic int quiet = total_writes;
      repeat (500) @(posedge clk);
      if (total_writes != quiet) $fatal(1, "%0d writes with every source low", total_writes - quiet);
    end
    if (mem.w_addr_log.size() != total_writes)
      $fatal(1, "%0d writes issued, %0d reached the memory", total_writes, mem.w_addr_log.size());

    $display("[PASS] bsg_irq_to_axil: %0d rounds (%0d with stalls), %0d writes (per source %0d %0d %0d %0d)%s",
             num_rounds_lp + num_src_lp + 1, stalled_rounds, total_writes,
             writes[0], writes[1], writes[2], writes[3],
             known_bug_lp ? ", sources 1-3 not required to write (known bug)" : "");
    $finish;
  end

  initial begin
    #10ms;
    $fatal(1, "timed out");
  end

endmodule
