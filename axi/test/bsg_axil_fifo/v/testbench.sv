// bsg_axil_fifo_client and bsg_axil_fifo_master back to back:
//   AXI-lite master BFM -> fifo_client -> fifo interface -> fifo_master -> memory BFM
// Random writes (unaligned addresses, random byte strobes) and reads, with
// random backpressure on every AXI channel, must reach the memory intact and
// in order, and every read must return the data last written there. The fifo
// interface between the two is checked directly too, because the chain alone
// would hide some bugs (the memory ignores the low address bits, so it can't
// tell whether the client aligns read addresses): every write must cross it
// with its address, data and mask unchanged, every read with its address
// aligned, and every request must get exactly one response.

module testbench;

  import bsg_axi_pkg::*;

  localparam addr_width_lp  = 32;
  localparam data_width_lp  = 32;
  localparam strb_width_lp  = data_width_lp/8;
  localparam lg_strb_lp     = $clog2(strb_width_lp);
  localparam num_addrs_lp   = 64;
  localparam num_writes_lp  = 1000;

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

  `AXIL_WIRES(s)
  `AXIL_WIRES(m)

  // Ports named <pfx><signal><dir>, e.g. s_axil_awaddr_i
  `define AXIL_CONNECT(pfx, dir_o, dir_i, wire_p) \
    .pfx``awaddr``dir_o(wire_p``_awaddr), .pfx``awprot``dir_o(wire_p``_awprot) \
    ,.pfx``awvalid``dir_o(wire_p``_awvalid), .pfx``awready``dir_i(wire_p``_awready) \
    ,.pfx``wdata``dir_o(wire_p``_wdata), .pfx``wstrb``dir_o(wire_p``_wstrb) \
    ,.pfx``wvalid``dir_o(wire_p``_wvalid), .pfx``wready``dir_i(wire_p``_wready) \
    ,.pfx``bresp``dir_i(wire_p``_bresp), .pfx``bvalid``dir_i(wire_p``_bvalid) \
    ,.pfx``bready``dir_o(wire_p``_bready) \
    ,.pfx``araddr``dir_o(wire_p``_araddr), .pfx``arprot``dir_o(wire_p``_arprot) \
    ,.pfx``arvalid``dir_o(wire_p``_arvalid), .pfx``arready``dir_i(wire_p``_arready) \
    ,.pfx``rdata``dir_i(wire_p``_rdata), .pfx``rresp``dir_i(wire_p``_rresp) \
    ,.pfx``rvalid``dir_i(wire_p``_rvalid), .pfx``rready``dir_o(wire_p``_rready)

  // Fifo interface between the two DUTs
  logic [addr_width_lp-1:0] fifo_addr;
  logic [data_width_lp-1:0] fifo_wdata, fifo_rdata;
  logic [strb_width_lp-1:0] fifo_wmask;
  logic fifo_v, fifo_w, fifo_ready_and, fifo_resp_v, fifo_resp_ready_and;

  bsg_nonsynth_axil_master
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   master
    (.clk_i(clk), .reset_i(reset), `AXIL_CONNECT(, _o, _i, s));

  // The client's AXI requests are inputs
  bsg_axil_fifo_client
   #(.axil_data_width_p(data_width_lp), .axil_addr_width_p(addr_width_lp))
   client
    (.clk_i(clk), .reset_i(reset)
     ,.data_o(fifo_wdata), .addr_o(fifo_addr), .v_o(fifo_v), .w_o(fifo_w)
     ,.wmask_o(fifo_wmask), .ready_and_i(fifo_ready_and)
     ,.data_i(fifo_rdata), .v_i(fifo_resp_v), .ready_and_o(fifo_resp_ready_and)
     ,`AXIL_CONNECT(s_axil_, _i, _o, s)
     );

  bsg_axil_fifo_master
   #(.axil_data_width_p(data_width_lp), .axil_addr_width_p(addr_width_lp))
   fifo_master
    (.clk_i(clk), .reset_i(reset)
     ,.data_i(fifo_wdata), .addr_i(fifo_addr), .v_i(fifo_v), .w_i(fifo_w)
     ,.wmask_i(fifo_wmask), .ready_and_o(fifo_ready_and)
     ,.data_o(fifo_rdata), .v_o(fifo_resp_v), .ready_and_i(fifo_resp_ready_and)
     ,`AXIL_CONNECT(m_axil_, _o, _i, m)
     );

  bsg_nonsynth_axil_mem
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   mem
    (.clk_i(clk), .reset_i(reset), `AXIL_CONNECT(, _i, _o, m));

  // What crossed the fifo interface
  logic [addr_width_lp-1:0] fifo_waddr_log [$], fifo_raddr_log [$];
  logic [data_width_lp-1:0] fifo_wdata_log [$];
  logic [strb_width_lp-1:0] fifo_wmask_log [$];
  int fifo_resps = 0;

  always @(posedge clk) if (~reset) begin
    if (fifo_v & fifo_ready_and) begin
      if (fifo_w) begin
        fifo_waddr_log.push_back(fifo_addr);
        fifo_wdata_log.push_back(fifo_wdata);
        fifo_wmask_log.push_back(fifo_wmask);
      end else
        fifo_raddr_log.push_back(fifo_addr);
    end
    if (fifo_resp_v & fifo_resp_ready_and) fifo_resps++;
    if (m_awvalid && m_awprot !== e_axi_prot_dsn) $fatal(1, "awprot %b", m_awprot);
    if (m_arvalid && m_arprot !== e_axi_prot_dsn) $fatal(1, "arprot %b", m_arprot);
  end

  logic [addr_width_lp-1:0] addrs [num_addrs_lp];
  logic [data_width_lp-1:0] model [logic [addr_width_lp-1:0]];

  // What the master BFM sent, in order
  logic [addr_width_lp-1:0] sent_waddr [$], sent_raddr [$];
  logic [data_width_lp-1:0] sent_wdata [$];
  logic [strb_width_lp-1:0] sent_wstrb [$];
  // Reads to check, and the index of each in master.rdata_log
  logic [addr_width_lp-1:0] check_raddr [$];
  int                       check_ridx  [$];

  function automatic logic [addr_width_lp-1:0] word(logic [addr_width_lp-1:0] a);
    return (a >> lg_strb_lp) << lg_strb_lp;
  endfunction

  function automatic logic [data_width_lp-1:0] expected(logic [addr_width_lp-1:0] a);
    return model.exists(word(a)) ? model[word(a)]
                                 : data_width_lp'({word(a), 8'h5a} ^ {strb_width_lp{8'ha5}});
  endfunction

  // A pool address with random low bits
  function automatic logic [addr_width_lp-1:0] pick(int i);
    return addrs[i] | addr_width_lp'($urandom_range(strb_width_lp-1));
  endfunction

  task automatic post_write(logic [addr_width_lp-1:0] a);
    automatic logic [data_width_lp-1:0] d = $urandom();
    automatic logic [strb_width_lp-1:0] s = ($urandom_range(1) != 0) ? '1 : strb_width_lp'($urandom());
    automatic logic [data_width_lp-1:0] e = expected(a);
    master.post_write(a, d, s);
    for (int i = 0; i < strb_width_lp; i++)
      if (s[i]) e[8*i+:8] = d[8*i+:8];
    model[word(a)] = e;
    sent_waddr.push_back(a);
    sent_wdata.push_back(d);
    sent_wstrb.push_back(s);
  endtask

  task automatic post_read(logic [addr_width_lp-1:0] a);
    check_ridx.push_back(master.reads_posted);
    check_raddr.push_back(a);
    sent_raddr.push_back(a);
    master.post_read(a);
  endtask

  task automatic check_reads();
    master.wait_idle();
    foreach (check_raddr[i]) begin
      automatic int k = check_ridx[i];
      if (master.rdata_log[k] !== expected(check_raddr[i]))
        $fatal(1, "read %0d of %h returned %h, expected %h",
               k, check_raddr[i], master.rdata_log[k], expected(check_raddr[i]));
      if (master.rresp_log[k] !== 2'b00)
        $fatal(1, "read %0d of %h responded %b", k, check_raddr[i], master.rresp_log[k]);
    end
    check_raddr.delete();
    check_ridx.delete();
  endtask

  initial begin
    for (int i = 0; i < num_addrs_lp; i++)
      addrs[i] = word($urandom());
    addrs[0] = '0;
    addrs[1] = word('1);

    repeat (5) @(posedge clk);
    reset = 1'b0;

    // Writes, then read every address back
    for (int i = 0; i < num_writes_lp; i++)
      post_write(pick($urandom_range(num_addrs_lp-1)));
    master.wait_idle();
    for (int i = 0; i < num_addrs_lp; i++)
      post_read(pick(i));
    check_reads();

    // Reads and writes in flight together, to disjoint halves of the pool so
    // the result doesn't depend on read/write ordering
    for (int i = 0; i < num_writes_lp; i++) begin
      automatic int k = $urandom_range(num_addrs_lp/2-1);
      if ($urandom_range(1) != 0) post_write(pick(2*k));
      else post_read(pick(2*k+1));
    end
    check_reads();

    // The fifo interface carried each request unchanged (read addresses
    // aligned), in order, and returned one response per request
    if (fifo_waddr_log.size() != sent_waddr.size() || fifo_raddr_log.size() != sent_raddr.size())
      $fatal(1, "%0d writes, %0d reads sent; %0d, %0d crossed the fifo interface",
             sent_waddr.size(), sent_raddr.size(), fifo_waddr_log.size(), fifo_raddr_log.size());
    foreach (sent_waddr[i])
      if (fifo_waddr_log[i] !== sent_waddr[i] || fifo_wdata_log[i] !== sent_wdata[i] || fifo_wmask_log[i] !== sent_wstrb[i])
        $fatal(1, "write %0d crossed the fifo interface as %h <- %h mask %b, expected %h <- %h mask %b", i,
               fifo_waddr_log[i], fifo_wdata_log[i], fifo_wmask_log[i], sent_waddr[i], sent_wdata[i], sent_wstrb[i]);
    foreach (sent_raddr[i])
      if (fifo_raddr_log[i] !== word(sent_raddr[i]))
        $fatal(1, "read %0d of %h crossed the fifo interface as %h, expected %h",
               i, sent_raddr[i], fifo_raddr_log[i], word(sent_raddr[i]));
    if (fifo_resps != sent_waddr.size() + sent_raddr.size())
      $fatal(1, "%0d requests crossed the fifo interface, %0d responses", sent_waddr.size() + sent_raddr.size(), fifo_resps);

    // ... and the fifo master put them on its AXI port unchanged
    if (mem.w_addr_log.size() != sent_waddr.size() || mem.r_addr_log.size() != sent_raddr.size())
      $fatal(1, "%0d writes, %0d reads sent; %0d, %0d reached the memory",
             sent_waddr.size(), sent_raddr.size(), mem.w_addr_log.size(), mem.r_addr_log.size());
    foreach (sent_waddr[i])
      if (mem.w_addr_log[i] !== sent_waddr[i] || mem.w_data_log[i] !== sent_wdata[i])
        $fatal(1, "write %0d reached the memory as %h <- %h, expected %h <- %h",
               i, mem.w_addr_log[i], mem.w_data_log[i], sent_waddr[i], sent_wdata[i]);
    foreach (sent_raddr[i])
      if (mem.r_addr_log[i] !== word(sent_raddr[i]))
        $fatal(1, "read %0d reached the memory as %h, expected %h", i, mem.r_addr_log[i], word(sent_raddr[i]));
    if (master.bresp_log.size() != sent_waddr.size())
      $fatal(1, "%0d writes sent, %0d responses", sent_waddr.size(), master.bresp_log.size());
    foreach (master.bresp_log[i])
      if (master.bresp_log[i] !== 2'b00) $fatal(1, "write %0d responded %b", i, master.bresp_log[i]);

    $display("[PASS] bsg_axil_fifo: %0d writes, %0d reads through fifo_client -> fifo_master",
             master.writes_posted, master.reads_posted);
    $finish;
  end

  initial begin
    #10ms;
    $fatal(1, "timed out");
  end

endmodule
