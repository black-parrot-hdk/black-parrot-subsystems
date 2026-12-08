// bsg_axil_mux: two masters share one memory. Each master sends random writes
// (random byte strobes) and reads, several outstanding with random
// backpressure on every channel, to its own half of the address space, both
// at once. Every request must reach the memory intact and in its master's
// order, every response must go back to the master that asked, every read
// must return the data last written there, and neither master may be starved
// while the other is busy.

module testbench;

  localparam addr_width_lp  = 32;
  localparam data_width_lp  = 32;
  localparam strb_width_lp  = data_width_lp/8;
  localparam num_addrs_lp   = 128;  // per master
  localparam num_writes_lp  = 2000; // per master, per phase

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
  `AXIL_WIRES(s01)
  `AXIL_WIRES(m00)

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

  bsg_axil_mux
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   dut
    (.clk_i(clk), .reset_i(reset)
     ,`AXIL_CONNECT(s00, s00)
     ,`AXIL_CONNECT(s01, s01)
     ,`AXIL_CONNECT(m00, m00)
     );

  // More outstanding requests than the mux buffers, so it sees full queues
  bsg_nonsynth_axil_master
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp), .max_outstanding_p(8))
   master0
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_o, _i, s00));

  bsg_nonsynth_axil_master
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp), .max_outstanding_p(8))
   master1
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_o, _i, s01));

  // The memory BFM's request inputs are _i and its responses _o, the
  // opposite of the masters'
  bsg_nonsynth_axil_mem
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   mem
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_i, _o, m00));

  // Master m owns the addresses whose top bit is m
  function automatic int owner(logic [addr_width_lp-1:0] a);
    return int'(a[addr_width_lp-1]);
  endfunction

  logic [addr_width_lp-1:0] addrs [2][num_addrs_lp];
  logic [data_width_lp-1:0] model [logic [addr_width_lp-1:0]];

  // What each master sent, in order, to compare with what the memory saw
  logic [addr_width_lp-1:0] sent_waddr [2][$];
  logic [data_width_lp-1:0] sent_wdata [2][$];
  logic [addr_width_lp-1:0] sent_raddr [2][$];
  // Reads to check, and the index of each in its master's rdata_log
  logic [addr_width_lp-1:0] check_raddr [2][$];
  int                       check_ridx  [2][$];

  function automatic logic [data_width_lp-1:0] expected(logic [addr_width_lp-1:0] a);
    return model.exists(a) ? model[a] : data_width_lp'({a, 8'h5a} ^ {strb_width_lp{8'ha5}});
  endfunction

  // Strobes are mostly full, sometimes partial (possibly none)
  function automatic logic [strb_width_lp-1:0] random_strb();
    return ($urandom_range(1) != 0) ? '1 : strb_width_lp'($urandom());
  endfunction

  task automatic post_write(int m, logic [addr_width_lp-1:0] a);
    automatic logic [data_width_lp-1:0] d = $urandom();
    automatic logic [strb_width_lp-1:0] s = random_strb();
    automatic logic [data_width_lp-1:0] e = expected(a);
    if (m == 0) master0.post_write(a, d, s); else master1.post_write(a, d, s);
    for (int i = 0; i < strb_width_lp; i++)
      if (s[i]) e[8*i+:8] = d[8*i+:8];
    model[a] = e;
    sent_waddr[m].push_back(a);
    sent_wdata[m].push_back(d);
  endtask

  task automatic post_read(int m, logic [addr_width_lp-1:0] a);
    check_ridx[m].push_back(m == 0 ? master0.reads_posted : master1.reads_posted);
    check_raddr[m].push_back(a);
    sent_raddr[m].push_back(a);
    if (m == 0) master0.post_read(a); else master1.post_read(a);
  endtask

  task automatic check_reads(int m);
    foreach (check_raddr[m][i]) begin
      automatic logic [addr_width_lp-1:0] a = check_raddr[m][i];
      automatic int k = check_ridx[m][i];
      automatic logic [data_width_lp-1:0] d = (m == 0) ? master0.rdata_log[k] : master1.rdata_log[k];
      automatic logic [1:0] r = (m == 0) ? master0.rresp_log[k] : master1.rresp_log[k];
      if (d !== expected(a))
        $fatal(1, "master%0d read %0d of %h returned %h, expected %h", m, k, a, d, expected(a));
      if (r !== 2'b00)
        $fatal(1, "master%0d read %0d of %h responded %b", m, k, a, r);
    end
    check_raddr[m].delete();
    check_ridx[m].delete();
  endtask

  task automatic wait_idle();
    fork
      master0.wait_idle();
      master1.wait_idle();
    join
  endtask

  // Phase 1: random writes to the master's pool
  task automatic writes(int m);
    for (int i = 0; i < num_writes_lp; i++)
      post_write(m, addrs[m][$urandom_range(num_addrs_lp-1)]);
  endtask

  // Phase 2: read the whole pool back
  task automatic readback(int m);
    for (int i = 0; i < num_addrs_lp; i++)
      post_read(m, addrs[m][i]);
  endtask

  // Phase 3: reads and writes in flight together, to disjoint halves of the
  // pool so the result doesn't depend on read/write ordering
  task automatic mixed(int m);
    for (int i = 0; i < num_writes_lp; i++) begin
      automatic int k = $urandom_range(num_addrs_lp/2-1);
      if ($urandom_range(1) != 0) post_write(m, addrs[m][2*k]);
      else post_read(m, addrs[m][2*k+1]);
    end
  endtask

  // Requests in the memory's log that came from master m, in arrival order
  function automatic void split_log(input logic [addr_width_lp-1:0] log_a [$]
                                    , input int m
                                    , output int idx [$]);
    idx.delete();
    foreach (log_a[i]) if (owner(log_a[i]) == m) idx.push_back(i);
  endfunction

  // Of the first n entries in the log, how many came from master m
  function automatic int share(input logic [addr_width_lp-1:0] log_a [$], input int first, input int n, input int m);
    int c = 0;
    for (int i = first; i < first+n; i++) c += (owner(log_a[i]) == m);
    return c;
  endfunction

  initial begin
    automatic int w_first, r_first, w_n, r_n;

    for (int m = 0; m < 2; m++)
      for (int i = 0; i < num_addrs_lp; i++)
        addrs[m][i] = {1'(m), (addr_width_lp-1)'($urandom())} & ~(addr_width_lp'(strb_width_lp-1));
    addrs[0][0] = '0;
    addrs[1][0] = 1'b1 << (addr_width_lp-1);

    repeat (5) @(posedge clk);
    reset = 1'b0;

    fork writes(0); writes(1); join
    wait_idle();
    fork readback(0); readback(1); join
    wait_idle();
    check_reads(0);
    check_reads(1);

    // Both masters keep the mux busy in phase 3; each must get about half of
    // what reaches the memory while both are busy
    w_first = mem.w_addr_log.size();
    r_first = mem.r_addr_log.size();
    fork mixed(0); mixed(1); join
    wait_idle();
    check_reads(0);
    check_reads(1);
    w_n = (mem.w_addr_log.size() - w_first) / 2;
    r_n = (mem.r_addr_log.size() - r_first) / 2;
    for (int m = 0; m < 2; m++) begin
      if (share(mem.w_addr_log, w_first, w_n, m) < w_n/4)
        $fatal(1, "master%0d got %0d of the first %0d writes in phase 3", m, share(mem.w_addr_log, w_first, w_n, m), w_n);
      if (share(mem.r_addr_log, r_first, r_n, m) < r_n/4)
        $fatal(1, "master%0d got %0d of the first %0d reads in phase 3", m, share(mem.r_addr_log, r_first, r_n, m), r_n);
    end

    // Every request reached the memory intact and in its master's order, and
    // every write was acknowledged with OKAY to the master that sent it
    for (int m = 0; m < 2; m++) begin
      automatic int idx [$];
      split_log(mem.w_addr_log, m, idx);
      if (idx.size() != sent_waddr[m].size())
        $fatal(1, "master%0d sent %0d writes, %0d reached the memory", m, sent_waddr[m].size(), idx.size());
      foreach (idx[i])
        if (mem.w_addr_log[idx[i]] !== sent_waddr[m][i] || mem.w_data_log[idx[i]] !== sent_wdata[m][i])
          $fatal(1, "master%0d write %0d: memory saw %h <- %h, expected %h <- %h", m, i,
                 mem.w_addr_log[idx[i]], mem.w_data_log[idx[i]], sent_waddr[m][i], sent_wdata[m][i]);
      split_log(mem.r_addr_log, m, idx);
      if (idx.size() != sent_raddr[m].size())
        $fatal(1, "master%0d sent %0d reads, %0d reached the memory", m, sent_raddr[m].size(), idx.size());
      foreach (idx[i])
        if (mem.r_addr_log[idx[i]] !== sent_raddr[m][i])
          $fatal(1, "master%0d read %0d: memory saw %h, expected %h", m, i, mem.r_addr_log[idx[i]], sent_raddr[m][i]);
    end
    if (master0.bresp_log.size() != sent_waddr[0].size() || master1.bresp_log.size() != sent_waddr[1].size())
      $fatal(1, "write responses: master0 %0d of %0d, master1 %0d of %0d",
             master0.bresp_log.size(), sent_waddr[0].size(), master1.bresp_log.size(), sent_waddr[1].size());
    foreach (master0.bresp_log[i]) if (master0.bresp_log[i] !== 2'b00) $fatal(1, "master0 write %0d responded %b", i, master0.bresp_log[i]);
    foreach (master1.bresp_log[i]) if (master1.bresp_log[i] !== 2'b00) $fatal(1, "master1 write %0d responded %b", i, master1.bresp_log[i]);

    $display("[PASS] bsg_axil_mux: master0 %0d writes/%0d reads, master1 %0d writes/%0d reads",
             master0.writes_posted, master0.reads_posted, master1.writes_posted, master1.reads_posted);
    $finish;
  end

  initial begin
    #10ms;
    $fatal(1, "timed out");
  end

endmodule
