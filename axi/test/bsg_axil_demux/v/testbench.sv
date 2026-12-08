// bsg_axil_demux: one master, two memories split at split_addr_lp. Random
// writes and reads (several outstanding, with random backpressure on every
// channel) must reach the memory their address selects, and every read must
// return the data last written there.

module testbench;

  localparam addr_width_lp  = 32;
  localparam data_width_lp  = 32;
  localparam strb_width_lp  = data_width_lp/8;
  localparam split_addr_lp  = 32'h8000_0000;
  localparam num_addrs_lp   = 256;
  localparam num_writes_lp  = 2000;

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

  `AXIL_WIRES(s00)
  `AXIL_WIRES(m00)
  `AXIL_WIRES(m01)

  `define AXIL_CONNECT(port, wire_p) \
    .port``_axil_awaddr(wire_p``_awaddr), .port``_axil_awprot(wire_p``_awprot) \
    ,.port``_axil_awvalid(wire_p``_awvalid), .port``_axil_awready(wire_p``_awready) \
    ,.port``_axil_wdata(wire_p``_wdata), .port``_axil_wstrb(wire_p``_wstrb) \
    ,.port``_axil_wvalid(wire_p``_wvalid), .port``_axil_wready(wire_p``_wready) \
    ,.port``_axil_bresp(wire_p``_bresp), .port``_axil_bvalid(wire_p``_bvalid) \
    ,.port``_axil_bready(wire_p``_bready) \
    ,.port``_axil_araddr(wire_p``_araddr), .port``_axil_arprot(wire_p``_arprot) \
    ,.port``_axil_arvalid(wire_p``_arvalid), .port``_axil_arready(wire_p``_arready) \
    ,.port``_axil_rdata(wire_p``_rdata), .port``_axil_rresp(wire_p``_rresp) \
    ,.port``_axil_rvalid(wire_p``_rvalid), .port``_axil_rready(wire_p``_rready)

  `define BFM_CONNECT(dir_o, dir_i, wire_p) \
    .awaddr``dir_o(wire_p``_awaddr), .awprot``dir_o(wire_p``_awprot) \
    ,.awvalid``dir_o(wire_p``_awvalid), .awready``dir_i(wire_p``_awready) \
    ,.wdata``dir_o(wire_p``_wdata), .wstrb``dir_o(wire_p``_wstrb) \
    ,.wvalid``dir_o(wire_p``_wvalid), .wready``dir_i(wire_p``_wready) \
    ,.bresp``dir_i(wire_p``_bresp), .bvalid``dir_i(wire_p``_bvalid) \
    ,.bready``dir_o(wire_p``_bready) \
    ,.araddr``dir_o(wire_p``_araddr), .arprot``dir_o(wire_p``_arprot) \
    ,.arvalid``dir_o(wire_p``_arvalid), .arready``dir_i(wire_p``_arready) \
    ,.rdata``dir_i(wire_p``_rdata), .rresp``dir_i(wire_p``_rresp) \
    ,.rvalid``dir_i(wire_p``_rvalid), .rready``dir_o(wire_p``_rready)

  bsg_axil_demux
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp), .split_addr_p(split_addr_lp))
   dut
    (.clk_i(clk), .reset_i(reset)
     ,`AXIL_CONNECT(s00, s00)
     ,`AXIL_CONNECT(m00, m00)
     ,`AXIL_CONNECT(m01, m01)
     );

  bsg_nonsynth_axil_master
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   master
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_o, _i, s00));

  // The memory BFM's request inputs are _i and its responses _o, the
  // opposite of the master's
  bsg_nonsynth_axil_mem
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   mem0
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_i, _o, m00));

  bsg_nonsynth_axil_mem
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   mem1
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_i, _o, m01));

  // Addresses on both sides of the split, including the edges
  logic [addr_width_lp-1:0] addrs [num_addrs_lp];
  logic [data_width_lp-1:0] model [logic [addr_width_lp-1:0]];

  function automatic logic [addr_width_lp-1:0] expected_init(logic [addr_width_lp-1:0] a);
    return data_width_lp'({a, 8'h5a} ^ {strb_width_lp{8'ha5}});
  endfunction

  function automatic logic [data_width_lp-1:0] expected(logic [addr_width_lp-1:0] a);
    return model.exists(a) ? model[a] : expected_init(a);
  endfunction

  task automatic check_reads(input int first, input logic [addr_width_lp-1:0] read_addrs [$]);
    master.wait_idle();
    foreach (read_addrs[i]) begin
      if (master.rdata_log[first+i] !== expected(read_addrs[i]))
        $fatal(1, "read %0d of %h returned %h, expected %h",
               first+i, read_addrs[i], master.rdata_log[first+i], expected(read_addrs[i]));
      if (master.rresp_log[first+i] !== 2'b00)
        $fatal(1, "read %0d of %h responded %b", first+i, read_addrs[i], master.rresp_log[first+i]);
    end
  endtask

  initial begin
    automatic logic [addr_width_lp-1:0] read_addrs [$];
    automatic int first_read;

    addrs[0] = split_addr_lp - strb_width_lp;
    addrs[1] = split_addr_lp;
    addrs[2] = '0;
    addrs[3] = {addr_width_lp{1'b1}} << 2;
    for (int i = 4; i < num_addrs_lp; i++)
      addrs[i] = {$urandom()} & ~(addr_width_lp'(strb_width_lp-1));

    repeat (5) @(posedge clk);
    reset = 1'b0;

    // Writes, then read every address back
    for (int i = 0; i < num_writes_lp; i++) begin
      automatic logic [addr_width_lp-1:0] a = addrs[$urandom_range(num_addrs_lp-1)];
      automatic logic [data_width_lp-1:0] d = $urandom();
      master.post_write(a, d);
      model[a] = d;
    end
    master.wait_idle();
    first_read = master.rdata_log.size();
    for (int i = 0; i < num_addrs_lp; i++) begin
      master.post_read(addrs[i]);
      read_addrs.push_back(addrs[i]);
    end
    check_reads(first_read, read_addrs);

    // Reads and writes in flight together, to disjoint halves of the pool so
    // the result doesn't depend on read/write ordering
    read_addrs.delete();
    first_read = master.rdata_log.size();
    for (int i = 0; i < num_writes_lp; i++) begin
      automatic int k = $urandom_range(num_addrs_lp/2-1);
      if ($urandom_range(1)) begin
        automatic logic [data_width_lp-1:0] d = $urandom();
        master.post_write(addrs[2*k], d);
        model[addrs[2*k]] = d;
      end else begin
        master.post_read(addrs[2*k+1]);
        read_addrs.push_back(addrs[2*k+1]);
      end
    end
    check_reads(first_read, read_addrs);

    // Every request went to the memory its address selects
    foreach (mem0.w_addr_log[i]) if (mem0.w_addr_log[i] >= split_addr_lp) $fatal(1, "write to %h reached m00", mem0.w_addr_log[i]);
    foreach (mem0.r_addr_log[i]) if (mem0.r_addr_log[i] >= split_addr_lp) $fatal(1, "read of %h reached m00", mem0.r_addr_log[i]);
    foreach (mem1.w_addr_log[i]) if (mem1.w_addr_log[i] <  split_addr_lp) $fatal(1, "write to %h reached m01", mem1.w_addr_log[i]);
    foreach (mem1.r_addr_log[i]) if (mem1.r_addr_log[i] <  split_addr_lp) $fatal(1, "read of %h reached m01", mem1.r_addr_log[i]);
    if (mem0.w_addr_log.size() + mem1.w_addr_log.size() != master.writes_posted)
      $fatal(1, "%0d writes posted, %0d reached the memories",
             master.writes_posted, mem0.w_addr_log.size() + mem1.w_addr_log.size());
    if (mem0.w_addr_log.size() == 0 || mem1.w_addr_log.size() == 0)
      $fatal(1, "a memory saw no writes (%0d / %0d)", mem0.w_addr_log.size(), mem1.w_addr_log.size());

    $display("[PASS] bsg_axil_demux: %0d writes, %0d reads (m00 %0d/%0d, m01 %0d/%0d)",
             master.writes_posted, master.reads_posted,
             mem0.w_addr_log.size(), mem0.r_addr_log.size(),
             mem1.w_addr_log.size(), mem1.r_addr_log.size());
    $finish;
  end

  initial begin
    #10ms;
    $fatal(1, "timed out");
  end

endmodule
