// watchdog_top (bsg_axil_watchdog): while the core is out of reset, sends an
// AXI4-Lite write of 1 to its address every period. The core reset is a
// bsg_tag client (node tag_wd_offset_gp of zynq_pkg), programmed here over the
// serial tag line. Checks that there are no writes while the core reset is
// set, that the first write comes one period after it clears and the rest
// exactly a period apart, that a tag packet for another node doesn't disturb
// it, that setting the core reset again stops the writes and clearing it
// restarts them, and that it never reads. It runs alone, so nothing else
// delays its writes; after its test it keeps running, as background traffic,
// until wd_stop().

localparam wd_num_pings_lp = 8;  // writes checked in each run
localparam wd_tag_slack_lp = 60; // clk cycles for a tag packet to reach the client

// The cycle each write is issued. A new write can't be issued until the last
// one's response is back, so each one starts with awvalid rising.
int wd_ping_cycles [$];
logic wd_awvalid_r;
always_ff @(posedge clk) begin
  if (reset) begin
    wd_awvalid_r <= 1'b0;
  end else begin
    wd_awvalid_r <= wd_m_awvalid;
    if (wd_m_awvalid & ~wd_awvalid_r) wd_ping_cycles.push_back(cycle);
    if (wd_m_awvalid & wd_m_awready & (wd_m_awaddr !== wd_addr_lp))
      $fatal(1, "watchdog: write to %h, expected %h", wd_m_awaddr, wd_addr_lp);
    if (wd_m_wvalid & wd_m_wready & ((wd_m_wdata !== data_width_lp'(1)) || (wd_m_wstrb !== '1)))
      $fatal(1, "watchdog: write data %h strobes %b, expected 1 and all ones", wd_m_wdata, wd_m_wstrb);
    if (wd_m_arvalid) $fatal(1, "watchdog: read issued to %h", wd_m_araddr);
  end
end

// bsg_tag serial protocol: a 1, then the header (len, data_not_reset, nodeID)
// and the payload, each LSB first, then zeros so the client sends the new
// value on
`declare_bsg_tag_header_s(tag_els_gp, tag_lg_width_gp)
task automatic wd_tag_bits(input int n, input logic [31:0] bits);
  for (int i = 0; i < n; i++) begin
    @(posedge tag_clk);
    tag_data <= bits[i];
  end
endtask

task automatic wd_tag_packet(input logic [tag_lg_els_gp-1:0] node, input logic data_not_reset, input logic data);
  bsg_tag_header_s hdr;
  hdr.nodeID         = node;
  hdr.data_not_reset = data_not_reset;
  hdr.len            = 1;
  wd_tag_bits(1, 32'(1));
  wd_tag_bits($bits(hdr), 32'(hdr));
  wd_tag_bits(1, 32'(data));
  wd_tag_bits(16, '0);
endtask

task automatic wd_set_core_reset(input logic v);
  wd_tag_packet(tag_wd_offset_gp, 1'b1, v);
endtask

// Before the watchdog leaves reset: reset the tag master (a run of zeros) and
// the client, and hold the core in reset
task automatic wd_tag_init();
  wd_tag_bits(32, '0);
  wd_tag_packet(tag_wd_offset_gp, 1'b0, 1'b1);
  wd_set_core_reset(1'b1);
endtask

// Writes from index first on: the first must be issued in cycles [lo, hi],
// the rest a period apart
task automatic wd_check_pings(input int first, input int lo, input int hi, input string what);
  while (wd_ping_cycles.size() < first + wd_num_pings_lp) begin
    @(posedge clk);
    if (cycle > hi + 2 * wd_num_pings_lp * wd_period_lp)
      $fatal(1, "watchdog, %s: %0d writes, expected %0d", what, wd_ping_cycles.size() - first, wd_num_pings_lp);
  end
  if (wd_ping_cycles[first] < lo || wd_ping_cycles[first] > hi)
    $fatal(1, "watchdog, %s: first write at cycle %0d, expected %0d to %0d (period %0d)",
           what, wd_ping_cycles[first], lo, hi, wd_period_lp);
  for (int i = first + 1; i < first + wd_num_pings_lp; i++)
    if (wd_ping_cycles[i] - wd_ping_cycles[i-1] != wd_period_lp)
      $fatal(1, "watchdog, %s: writes at cycles %0d and %0d, %0d apart, expected %0d",
             what, wd_ping_cycles[i-1], wd_ping_cycles[i], wd_ping_cycles[i] - wd_ping_cycles[i-1], wd_period_lp);
endtask

// Clears the core reset and checks the writes that follow: the counter starts
// once the packet reaches the client, which is after it starts and within
// wd_tag_slack_lp cycles
task automatic wd_release_core(input string what);
  automatic int first = wd_ping_cycles.size();
  automatic int start = cycle;
  wd_set_core_reset(1'b0);
  wd_check_pings(first, start + wd_period_lp - 2, start + wd_period_lp + wd_tag_slack_lp, what);
endtask

task automatic wd_expect_quiet(input string what);
  automatic int start;
  repeat (wd_period_lp) @(posedge clk);
  start = wd_ping_cycles.size();
  repeat (4 * wd_period_lp) @(posedge clk);
  if (wd_ping_cycles.size() != start)
    $fatal(1, "watchdog, %s: %0d writes, expected none", what, wd_ping_cycles.size() - start);
endtask

task automatic wd_test();
  wd_expect_quiet("core held in reset");
  wd_release_core("core released");
  // A packet for the other node mustn't disturb the watchdog
  begin
    automatic int first = wd_ping_cycles.size();
    automatic int next = wd_ping_cycles[$] + wd_period_lp;
    wd_tag_packet(tag_pl_offset_gp, 1'b1, 1'b1);
    wd_check_pings(first, next, next, "packet for another node");
  end
  wd_set_core_reset(1'b1);
  wd_expect_quiet("core reset again");
  wd_release_core("core released again");
  $display("[PASS] watchdog_top: period %0d, %0d writes checked", wd_period_lp, wd_ping_cycles.size());
endtask

// Stops the background writes and lets the last one land
task automatic wd_stop();
  wd_set_core_reset(1'b1);
  wd_expect_quiet("stopped at the end");
  if (mon_wd_m.w_addr_log.size() != wd_ping_cycles.size() || mon_wd_m.bresp_log.size() != wd_ping_cycles.size())
    $fatal(1, "watchdog: %0d writes issued, %0d accepted, %0d responses",
           wd_ping_cycles.size(), mon_wd_m.w_addr_log.size(), mon_wd_m.bresp_log.size());
endtask
