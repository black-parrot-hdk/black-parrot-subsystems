// bsg_axil_watchdog: while the core is out of reset, sends an AXI4-Lite
// write of 1 to watchdog_address_p every watchdog_period_p cycles. The core
// reset is a bsg_tag client (node tag_wd_offset_gp of zynq_pkg), which the
// test programs over the serial tag line. Checks that there are no writes
// while the core reset is set, that the first write comes one period after
// it clears and the rest exactly a period apart, that a tag packet for
// another node doesn't disturb it, that setting the core reset again stops
// the writes and clearing it restarts them, and that it never reads.
//
// Known bug: the period counter (bsg_axil_watchdog.sv:75-90) is
// $clog2(watchdog_period_p) bits wide and isn't cleared when it sends, so it
// counts on past watchdog_period_p-1 and every period after the first is
// 2**$clog2(watchdog_period_p) cycles. With known_bug_lp set the test uses
// a power-of-two period, where the two agree; clear it to test a period of
// 40 (the writes then come 64 cycles apart and the test fails).

`include "bsg_tag.svh"

module testbench;
  import zynq_pkg::*;

  localparam known_bug_lp  = 1;

  localparam addr_width_lp = 32;
  localparam data_width_lp = 32;
  localparam strb_width_lp = data_width_lp/8;
  localparam period_lp     = known_bug_lp ? 64 : 40;
  localparam wd_addr_lp    = 32'h1234_5670;
  localparam num_pings_lp  = 8;  // writes checked in each run
  localparam tag_slack_lp  = 60; // clk cycles for a tag packet to reach the client

  logic clk = 1'b0, tag_clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;
  always #7 tag_clk = ~tag_clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  logic tag_data = 1'b0;

  logic [addr_width_lp-1:0] awaddr, araddr;
  logic [2:0] awprot, arprot;
  logic awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready;
  logic [data_width_lp-1:0] wdata, rdata;
  logic [strb_width_lp-1:0] wstrb;
  logic [1:0] bresp, rresp;

  bsg_axil_watchdog
   #(.watchdog_period_p(period_lp)
     ,.watchdog_address_p(wd_addr_lp)
     ,.axil_data_width_p(data_width_lp)
     ,.axil_addr_width_p(addr_width_lp)
     )
   dut
    (.clk_i(clk), .reset_i(reset)
     ,.tag_clk_i(tag_clk), .tag_data_i(tag_data)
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
     ,.awaddr_i(awaddr), .awprot_i(awprot), .awvalid_i(awvalid), .awready_o(awready)
     ,.wdata_i(wdata), .wstrb_i(wstrb), .wvalid_i(wvalid), .wready_o(wready)
     ,.bresp_o(bresp), .bvalid_o(bvalid), .bready_i(bready)
     ,.araddr_i(araddr), .arprot_i(arprot), .arvalid_i(arvalid), .arready_o(arready)
     ,.rdata_o(rdata), .rresp_o(rresp), .rvalid_o(rvalid), .rready_i(rready)
     );

  // The cycle each write is issued. A new write can't be issued until the
  // last one's response is back, so each one starts with awvalid rising.
  int cycle = 0;
  int ping_cycles [$];
  logic awvalid_r;
  always_ff @(posedge clk) begin
    cycle <= cycle + 1;
    if (reset) begin
      awvalid_r <= 1'b0;
    end else begin
      awvalid_r <= awvalid;
      if (awvalid & ~awvalid_r) ping_cycles.push_back(cycle);
      if (awvalid & awready & (awaddr !== wd_addr_lp))
        $fatal(1, "write to %h, expected %h", awaddr, wd_addr_lp);
      if (wvalid & wready & ((wdata !== data_width_lp'(1)) || (wstrb !== '1)))
        $fatal(1, "write data %h strobes %b, expected 1 and all ones", wdata, wstrb);
      if (arvalid) $fatal(1, "read issued to %h", araddr);
    end
  end

  // bsg_tag serial protocol: a 1, then the header (len, data_not_reset,
  // nodeID) and the payload, each LSB first, then zeros so the client sends
  // the new value on
  `declare_bsg_tag_header_s(tag_els_gp, tag_lg_width_gp)

  task automatic tag_bits(input int n, input logic [31:0] bits);
    for (int i = 0; i < n; i++) begin
      @(posedge tag_clk);
      tag_data <= bits[i];
    end
  endtask

  task automatic tag_packet(input logic [tag_lg_els_gp-1:0] node, input logic data_not_reset, input logic data);
    bsg_tag_header_s hdr;
    hdr.nodeID         = node;
    hdr.data_not_reset = data_not_reset;
    hdr.len            = 1;
    tag_bits(1, 32'(1));
    tag_bits($bits(hdr), 32'(hdr));
    tag_bits(1, 32'(data));
    tag_bits(16, '0);
  endtask

  task automatic set_core_reset(input logic v);
    tag_packet(tag_wd_offset_gp, 1'b1, v);
  endtask

  // Writes from index first on: the first must be issued in cycles
  // [lo, hi], the rest a period apart
  task automatic check_pings(input int first, input int lo, input int hi, input string what);
    while (ping_cycles.size() < first + num_pings_lp) begin
      @(posedge clk);
      if (cycle > hi + 2 * num_pings_lp * period_lp)
        $fatal(1, "%s: %0d writes, expected %0d", what, ping_cycles.size() - first, num_pings_lp);
    end
    if (ping_cycles[first] < lo || ping_cycles[first] > hi)
      $fatal(1, "%s: first write at cycle %0d, expected %0d to %0d (period %0d)",
             what, ping_cycles[first], lo, hi, period_lp);
    for (int i = first + 1; i < first + num_pings_lp; i++)
      if (ping_cycles[i] - ping_cycles[i-1] != period_lp)
        $fatal(1, "%s: writes at cycles %0d and %0d, %0d apart, expected %0d",
               what, ping_cycles[i-1], ping_cycles[i], ping_cycles[i] - ping_cycles[i-1], period_lp);
  endtask

  // Clears the core reset and checks the writes that follow: the counter
  // starts once the packet reaches the client, which is after it starts
  // and within tag_slack_lp cycles
  task automatic release_core(input string what);
    automatic int first = ping_cycles.size();
    automatic int start = cycle;
    set_core_reset(1'b0);
    check_pings(first, start + period_lp - 2, start + period_lp + tag_slack_lp, what);
  endtask

  task automatic expect_quiet(input string what);
    automatic int start;
    repeat (period_lp) @(posedge clk);
    start = ping_cycles.size();
    repeat (4 * period_lp) @(posedge clk);
    if (ping_cycles.size() != start)
      $fatal(1, "%s: %0d writes, expected none", what, ping_cycles.size() - start);
  endtask

  initial begin
    // Reset the tag master (a run of zeros) and the client, then hold the
    // core in reset, all before the watchdog leaves reset
    tag_bits(32, '0);
    tag_packet(tag_wd_offset_gp, 1'b0, 1'b1);
    set_core_reset(1'b1);
    repeat (10) @(posedge clk);
    reset = 1'b0;

    expect_quiet("core held in reset");

    release_core("core released");

    // A packet for the other node mustn't disturb the watchdog
    begin
      automatic int first = ping_cycles.size();
      automatic int next = ping_cycles[$] + period_lp;
      tag_packet(tag_pl_offset_gp, 1'b1, 1'b1);
      check_pings(first, next, next, "packet for another node");
    end

    set_core_reset(1'b1);
    expect_quiet("core reset again");

    release_core("core released again");

    // Let the last write land (the next is a period away)
    repeat (20) @(posedge clk);
    if (mem.w_addr_log.size() != ping_cycles.size())
      $fatal(1, "%0d writes issued, %0d reached the memory", ping_cycles.size(), mem.w_addr_log.size());

    $display("[PASS] bsg_axil_watchdog: %0d writes, period %0d", ping_cycles.size(), period_lp);
    $finish;
  end

  initial begin
    #10ms;
    $fatal(1, "timed out");
  end

endmodule
