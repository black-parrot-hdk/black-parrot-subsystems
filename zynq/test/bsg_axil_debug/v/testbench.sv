// bsg_axil_debug: the riscv-dbg debug module behind an AXI4-Lite client port
// (DMI registers, and the debug memory from debug_base_addr_p), with its
// system bus and halt sequence on an AXI4-Lite master port into a memory
// BFM standing in for BlackParrot (random backpressure on both ports).
//   1. activate the module; hartinfo reads back the wrapper's values
//   2. a halt request makes exactly the halt sequence on m_axil: the debug
//      ROM's entry written to the npc address, then 1 and 0 to the debug
//      interrupt; nothing more until the request drops, and a second halt
//      request does it again
//   3. system bus accesses: 32-bit reads (read on address) and writes reach
//      m_axil at the given address with the right data
//   4. the data registers read the same through the DMI and through the
//      debug memory, written from either side
//   5. reads queued back to back across the DMI and the debug memory come
//      back in order, each with its own data

module testbench;

  localparam addr_width_lp = 32;
  localparam data_width_lp = 32;
  localparam strb_width_lp = data_width_lp/8;

  localparam logic [31:0] debug_base_addr_lp = 32'h0013_0000;
  localparam logic [31:0] debug_irq_addr_lp  = 32'h0030_c000;
  localparam logic [31:0] debug_npc_addr_lp  = 32'h0020_0010;
  localparam logic [31:0] debug_npc_data_lp  = 32'h0013_0800;

  // DMI registers are at 4 * their DMI address on s_axil
  localparam logic [31:0] data0_lp      = 4 * 'h04;
  localparam logic [31:0] data1_lp      = 4 * 'h05;
  localparam logic [31:0] dmcontrol_lp  = 4 * 'h10;
  localparam logic [31:0] dmstatus_lp   = 4 * 'h11;
  localparam logic [31:0] hartinfo_lp   = 4 * 'h12;
  localparam logic [31:0] sbcs_lp       = 4 * 'h38;
  localparam logic [31:0] sbaddress0_lp = 4 * 'h39;
  localparam logic [31:0] sbdata0_lp    = 4 * 'h3c;

  // The data registers in the debug memory (dm::DataAddr)
  localparam logic [31:0] mem_data0_lp = debug_base_addr_lp + 'h380;
  localparam logic [31:0] mem_data1_lp = debug_base_addr_lp + 'h384;

  localparam logic [31:0] dmactive_lp = 32'h1, haltreq_lp = 32'h8000_0000;
  // sbcs: 32-bit accesses, a read on each sbaddress0 write
  localparam logic [31:0] sbcs_cfg_lp = (32'd2 << 17) | (32'd1 << 20);
  localparam logic [31:0] sbbusy_lp = 32'd1 << 21, sberror_lp = 32'h7 << 12;
  // hartinfo: nscratch 2, dataaccess, datasize 2, dataaddr 0x380
  localparam logic [31:0] hartinfo_exp_lp = (32'd2 << 20) | (32'd1 << 16) | (32'd2 << 12) | 32'h380;

  localparam seq_wait_lp = 500;  // cycles for the halt sequence to land
  localparam quiet_lp    = 1000; // cycles that must pass with nothing on m_axil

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

  `define AXIL_CONNECT(port, o, i, wire_p) \
    .port``_axil_awaddr``i(wire_p``_awaddr), .port``_axil_awprot``i(wire_p``_awprot) \
    ,.port``_axil_awvalid``i(wire_p``_awvalid), .port``_axil_awready``o(wire_p``_awready) \
    ,.port``_axil_wdata``i(wire_p``_wdata), .port``_axil_wstrb``i(wire_p``_wstrb) \
    ,.port``_axil_wvalid``i(wire_p``_wvalid), .port``_axil_wready``o(wire_p``_wready) \
    ,.port``_axil_bresp``o(wire_p``_bresp), .port``_axil_bvalid``o(wire_p``_bvalid) \
    ,.port``_axil_bready``i(wire_p``_bready) \
    ,.port``_axil_araddr``i(wire_p``_araddr), .port``_axil_arprot``i(wire_p``_arprot) \
    ,.port``_axil_arvalid``i(wire_p``_arvalid), .port``_axil_arready``o(wire_p``_arready) \
    ,.port``_axil_rdata``o(wire_p``_rdata), .port``_axil_rresp``o(wire_p``_rresp) \
    ,.port``_axil_rvalid``o(wire_p``_rvalid), .port``_axil_rready``i(wire_p``_rready)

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

  bsg_axil_debug
   #(.m_axil_data_width_p(data_width_lp), .m_axil_addr_width_p(addr_width_lp)
     ,.s_axil_data_width_p(data_width_lp), .s_axil_addr_width_p(addr_width_lp)
     ,.debug_base_addr_p(debug_base_addr_lp), .debug_irq_addr_p(debug_irq_addr_lp)
     ,.debug_npc_addr_p(debug_npc_addr_lp), .debug_npc_data_p(debug_npc_data_lp)
     )
   dut
    (.clk_i(clk), .reset_i(reset)
     // m_axil's requests are outputs and s_axil's inputs
     ,`AXIL_CONNECT(m, _i, _o, m)
     ,`AXIL_CONNECT(s, _o, _i, s)
     );

  bsg_nonsynth_axil_master
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   master
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_o, _i, s));

  bsg_nonsynth_axil_mem
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   mem
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_i, _o, m));

  task automatic write(input logic [31:0] addr, input logic [31:0] data);
    logic [1:0] resp;
    master.write(addr, data, '1, resp);
    if (resp !== 2'b00) $fatal(1, "write to %h responded %b", addr, resp);
  endtask

  task automatic read(input logic [31:0] addr, output logic [31:0] data);
    logic [1:0] resp;
    master.read(addr, data, resp);
    if (resp !== 2'b00) $fatal(1, "read of %h responded %b", addr, resp);
  endtask

  task automatic check_read(input logic [31:0] addr, input logic [31:0] mask
                            , input logic [31:0] expected, input string what);
    logic [31:0] data;
    read(addr, data);
    if ((data & mask) !== expected)
      $fatal(1, "%s: read of %h returned %h, expected %h (mask %h)", what, addr, data, expected, mask);
  endtask

  // m_axil must see exactly these writes (and no reads) from here on
  task automatic expect_writes(input logic [31:0] addrs [$], input logic [31:0] datas [$], input string what);
    automatic int w0 = mem.w_addr_log.size(), r0 = mem.r_addr_log.size();
    for (int i = 0; i < seq_wait_lp && mem.w_addr_log.size() - w0 < addrs.size(); i++) @(posedge clk);
    repeat (quiet_lp) @(posedge clk);
    if (mem.r_addr_log.size() != r0)
      $fatal(1, "%s: %0d reads on m_axil, expected none", what, mem.r_addr_log.size() - r0);
    if (mem.w_addr_log.size() - w0 != addrs.size())
      $fatal(1, "%s: %0d writes on m_axil, expected %0d", what, mem.w_addr_log.size() - w0, addrs.size());
    foreach (addrs[i])
      if (mem.w_addr_log[w0+i] !== addrs[i] || mem.w_data_log[w0+i] !== datas[i])
        $fatal(1, "%s: write %0d is %h to %h, expected %h to %h", what, i
               , mem.w_data_log[w0+i], mem.w_addr_log[w0+i], datas[i], addrs[i]);
  endtask

  task automatic sb_wait(input string what);
    logic [31:0] sbcs;
    for (int i = 0; ; i++) begin
      if (i == 100) $fatal(1, "%s: sbbusy never cleared", what);
      read(sbcs_lp, sbcs);
      if (sbcs & sberror_lp) $fatal(1, "%s: sbcs %h reports an error", what, sbcs);
      if (!(sbcs & sbbusy_lp)) break;
    end
  endtask

  int halts = 0, sb_reads = 0, sb_writes = 0;

  initial begin
    logic [31:0] data;
    repeat (5) @(posedge clk);
    reset = 1'b0;

    // 1. Activate
    write(dmcontrol_lp, dmactive_lp);
    check_read(dmcontrol_lp, dmactive_lp, dmactive_lp, "dmactive");
    check_read(dmstatus_lp, 32'h8f, 32'h80 | 32'h2, "dmstatus authenticated, version 0.13");
    check_read(hartinfo_lp, '1, hartinfo_exp_lp, "hartinfo");
    expect_writes('{}, '{}, "after activating");

    // 2. Halt requests, each making the sequence once
    repeat (2) begin
      write(dmcontrol_lp, haltreq_lp | dmactive_lp);
      expect_writes('{debug_npc_addr_lp, debug_irq_addr_lp, debug_irq_addr_lp}
                    , '{debug_npc_data_lp, 32'd1, 32'd0}, "halt request");
      write(dmcontrol_lp, dmactive_lp);
      expect_writes('{}, '{}, "halt request dropped");
      halts++;
    end

    // 3. System bus: reads on address, then writes
    write(sbcs_lp, sbcs_cfg_lp);
    for (int i = 0; i < 8; i++) begin
      automatic logic [31:0] addr = 32'h8000_1000 + 32'(i * 'h44);
      automatic int r0 = mem.r_addr_log.size();
      write(sbaddress0_lp, addr);
      sb_wait("system bus read");
      check_read(sbdata0_lp, '1, mem.init_data(addr), "system bus read data");
      if (mem.r_addr_log.size() != r0 + 1 || mem.r_addr_log[r0] !== addr)
        $fatal(1, "system bus read %0d: m_axil reads %0d, last at %h, expected 1 at %h", i
               , mem.r_addr_log.size() - r0, mem.r_addr_log[$], addr);
      sb_reads++;
    end
    write(sbcs_lp, sbcs_cfg_lp & ~(32'd1 << 20));
    for (int i = 0; i < 8; i++) begin
      automatic logic [31:0] addr = 32'h8000_2000 + 32'(i * 'h24);
      automatic logic [31:0] wdata = $urandom();
      write(sbaddress0_lp, addr);
      write(sbdata0_lp, wdata);
      sb_wait("system bus write");
      if (mem.load(addr) !== wdata)
        $fatal(1, "system bus write %0d: memory at %h is %h, expected %h", i, addr, mem.load(addr), wdata);
      sb_writes++;
    end

    // 4. Data registers, through the DMI and the debug memory
    write(data0_lp, 32'hcafe_f00d);
    write(data1_lp, 32'h1234_5678);
    check_read(mem_data0_lp, '1, 32'hcafe_f00d, "data0 in the debug memory");
    check_read(mem_data1_lp, '1, 32'h1234_5678, "data1 in the debug memory");
    write(mem_data0_lp, 32'h0bad_beef);
    check_read(data0_lp, '1, 32'h0bad_beef, "data0 written through the debug memory");
    check_read(data1_lp, '1, 32'h1234_5678, "data1 unchanged");

    // 5. Reads queued back to back, alternating between the DMI and the
    // debug memory, each answered with its own data in order
    begin
      automatic logic [31:0] addrs [4] = '{data0_lp, mem_data1_lp, hartinfo_lp, mem_data0_lp};
      automatic logic [31:0] exps [4]  = '{32'h0bad_beef, 32'h1234_5678, hartinfo_exp_lp, 32'h0bad_beef};
      automatic int r0 = master.rdata_log.size();
      for (int i = 0; i < 40; i++) master.post_read(addrs[i % 4]);
      master.wait_idle();
      for (int i = 0; i < 40; i++)
        if (master.rdata_log[r0+i] !== exps[i % 4] || master.rresp_log[r0+i] !== 2'b00)
          $fatal(1, "queued read %0d of %h returned %h (resp %b), expected %h", i, addrs[i % 4]
                 , master.rdata_log[r0+i], master.rresp_log[r0+i], exps[i % 4]);
    end

    $display("[PASS] bsg_axil_debug: %0d halt sequences, %0d system bus reads, %0d writes, %0d DMI/memory accesses"
             , halts, sb_reads, sb_writes, master.writes_posted + master.reads_posted);
    $finish;
  end

  initial begin
    #20ms;
    $fatal(1, "timed out");
  end

endmodule
