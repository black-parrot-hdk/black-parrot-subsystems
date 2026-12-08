// bsg_axil_store_packer: AXI-lite writes and reads become one-word commands
// on data_o, {write_not_read, addr[payload_addr_width-1:0], data[payload_data_width-1:0]}
// (data zero for reads); a read then returns the next word on data_i.
// A random AXI-lite master drives the packer (random backpressure, several
// requests outstanding at the AXI level); the testbench plays the device on
// the other side: a byte memory indexed by the command's address field, which
// answers reads after a random delay with {0, addr, byte}. Checks that every
// command carries the right type bit, truncated address and low data byte, in
// order; that at most one command is outstanding; that reads return the
// device's word unchanged; and that writes are acknowledged.

module testbench;

  localparam addr_width_lp         = 32;
  localparam data_width_lp         = 32;
  localparam payload_data_width_lp = 8;
  localparam payload_addr_width_lp = data_width_lp - payload_data_width_lp - 1;
  localparam num_addrs_lp          = 128;
  localparam num_writes_lp         = 1000;

  typedef logic [payload_addr_width_lp-1:0] paddr_t;
  typedef logic [payload_data_width_lp-1:0] pdata_t;

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  logic [addr_width_lp-1:0] awaddr, araddr;
  logic [2:0] awprot, arprot;
  logic awvalid, awready, wvalid, wready, bvalid, bready;
  logic arvalid, arready, rvalid, rready;
  logic [data_width_lp-1:0] wdata, rdata;
  logic [data_width_lp/8-1:0] wstrb;
  logic [1:0] bresp, rresp;

  logic [data_width_lp-1:0] cmd, resp;
  logic cmd_v, cmd_ready, resp_v, resp_ready;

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

  bsg_axil_store_packer
   #(.axil_addr_width_p(addr_width_lp), .axil_data_width_p(data_width_lp)
     ,.payload_data_width_p(payload_data_width_lp))
   dut
    (.clk_i(clk), .reset_i(reset)
     ,.s_axil_awaddr_i(awaddr), .s_axil_awprot_i(awprot), .s_axil_awvalid_i(awvalid), .s_axil_awready_o(awready)
     ,.s_axil_wdata_i(wdata), .s_axil_wstrb_i(wstrb), .s_axil_wvalid_i(wvalid), .s_axil_wready_o(wready)
     ,.s_axil_bresp_o(bresp), .s_axil_bvalid_o(bvalid), .s_axil_bready_i(bready)
     ,.s_axil_araddr_i(araddr), .s_axil_arprot_i(arprot), .s_axil_arvalid_i(arvalid), .s_axil_arready_o(arready)
     ,.s_axil_rdata_o(rdata), .s_axil_rresp_o(rresp), .s_axil_rvalid_o(rvalid), .s_axil_rready_i(rready)
     ,.data_o(cmd), .v_o(cmd_v), .ready_i(cmd_ready)
     ,.data_i(resp), .v_i(resp_v), .ready_o(resp_ready)
     );

  // The device: a byte memory, with bytes never written reading as init_byte
  pdata_t dev_mem [paddr_t];
  logic [data_width_lp-1:0] cmd_log [$];
  logic read_pending;
  int outstanding;

  function automatic pdata_t init_byte(paddr_t a);
    return pdata_t'(a) ^ 8'h5a;
  endfunction

  function automatic pdata_t dev_load(paddr_t a);
    return dev_mem.exists(a) ? dev_mem[a] : init_byte(a);
  endfunction

  function automatic logic [data_width_lp-1:0] read_word(paddr_t a, pdata_t d);
    return {1'b0, a, d};
  endfunction

  function automatic bit go();
    return $urandom_range(3) != 0;
  endfunction

  always_ff @(posedge clk) begin
    if (reset) begin
      cmd_ready    <= 1'b0;
      resp_v       <= 1'b0;
      read_pending <= 1'b0;
      outstanding  <= 0;
    end else begin
      automatic int outstanding_n = outstanding;
      // Garbage on data_i except while answering a read
      if (~read_pending) resp <= $urandom();
      if (cmd_v & cmd_ready) begin
        automatic logic   w = cmd[data_width_lp-1];
        automatic paddr_t a = cmd[payload_data_width_lp+:payload_addr_width_lp];
        automatic pdata_t d = cmd[0+:payload_data_width_lp];
        if (outstanding != 0)
          $fatal(1, "command %h accepted with %0d outstanding", cmd, outstanding);
        cmd_log.push_back(cmd);
        outstanding_n++;
        if (w) dev_mem[a] = d;
        else begin
          resp         <= read_word(a, dev_load(a));
          read_pending <= 1'b1;
        end
      end
      if (bvalid & bready) outstanding_n--;
      if (rvalid & rready) outstanding_n--;
      outstanding <= outstanding_n;

      if (resp_v & resp_ready) begin
        resp_v       <= 1'b0;
        read_pending <= 1'b0;
      end else if (read_pending & ~resp_v & go())
        resp_v <= 1'b1;
      cmd_ready <= go();
    end
  end

  // Pool of addresses. Odd and even entries differ in bit 0, so the two
  // halves never share a payload address; entries 2..3 alias 0..1 above the
  // payload address field, so the dropped bits must really be dropped.
  logic [addr_width_lp-1:0] addrs [num_addrs_lp];
  logic [addr_width_lp-1:0] sent_waddr [$], sent_raddr [$];
  logic [data_width_lp-1:0] sent_wdata [$];
  pdata_t model [paddr_t];
  logic [addr_width_lp-1:0] check_raddr [$];
  int                       check_ridx  [$];

  function automatic paddr_t paddr(logic [addr_width_lp-1:0] a);
    return a[0+:payload_addr_width_lp];
  endfunction

  function automatic logic [data_width_lp-1:0] expected(logic [addr_width_lp-1:0] a);
    return read_word(paddr(a), model.exists(paddr(a)) ? model[paddr(a)] : init_byte(paddr(a)));
  endfunction

  task automatic post_write(logic [addr_width_lp-1:0] a);
    automatic logic [data_width_lp-1:0] d = $urandom();
    master.post_write(a, d, (data_width_lp/8)'($urandom()));
    model[paddr(a)] = d[0+:payload_data_width_lp];
    sent_waddr.push_back(a);
    sent_wdata.push_back(d);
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
    automatic logic [data_width_lp-1:0] wcmds [$], rcmds [$];

    for (int i = 0; i < num_addrs_lp; i++)
      addrs[i] = {$urandom()} & ~addr_width_lp'(1) | addr_width_lp'(i & 1);
    addrs[2] = addrs[0] ^ (addr_width_lp'(1) << payload_addr_width_lp);
    addrs[3] = addrs[1] ^ {{(addr_width_lp-payload_addr_width_lp){1'b1}}, payload_addr_width_lp'(0)};

    repeat (5) @(posedge clk);
    reset = 1'b0;

    // Writes, then read every address back
    for (int i = 0; i < num_writes_lp; i++)
      post_write(addrs[$urandom_range(num_addrs_lp-1)]);
    master.wait_idle();
    for (int i = 0; i < num_addrs_lp; i++)
      post_read(addrs[i]);
    check_reads();

    // Reads and writes in flight together, to disjoint halves of the pool so
    // the result doesn't depend on read/write ordering
    for (int i = 0; i < num_writes_lp; i++) begin
      automatic int k = $urandom_range(num_addrs_lp/2-1);
      if ($urandom_range(1) != 0) post_write(addrs[2*k]);
      else post_read(addrs[2*k+1]);
    end
    check_reads();

    // Every request became one command with the right fields, in order
    foreach (cmd_log[i])
      if (cmd_log[i][data_width_lp-1]) wcmds.push_back(cmd_log[i]); else rcmds.push_back(cmd_log[i]);
    if (wcmds.size() != sent_waddr.size() || rcmds.size() != sent_raddr.size())
      $fatal(1, "%0d writes, %0d reads sent; %0d write, %0d read commands",
             sent_waddr.size(), sent_raddr.size(), wcmds.size(), rcmds.size());
    foreach (wcmds[i])
      if (wcmds[i] !== {1'b1, paddr(sent_waddr[i]), sent_wdata[i][0+:payload_data_width_lp]})
        $fatal(1, "write %0d of %h <- %h packed as %h", i, sent_waddr[i], sent_wdata[i], wcmds[i]);
    foreach (rcmds[i])
      if (rcmds[i] !== {1'b0, paddr(sent_raddr[i]), pdata_t'(0)})
        $fatal(1, "read %0d of %h packed as %h", i, sent_raddr[i], rcmds[i]);
    if (master.bresp_log.size() != sent_waddr.size())
      $fatal(1, "%0d writes sent, %0d responses", sent_waddr.size(), master.bresp_log.size());
    foreach (master.bresp_log[i])
      if (master.bresp_log[i] !== 2'b00) $fatal(1, "write %0d responded %b", i, master.bresp_log[i]);

    $display("[PASS] bsg_axil_store_packer: %0d writes, %0d reads packed and answered",
             master.writes_posted, master.reads_posted);
    $finish;
  end

  initial begin
    #10ms;
    $fatal(1, "timed out");
  end

endmodule
