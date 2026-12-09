// plic_top (bsg_axil_plic): the generated rv_plic behind an AXI4-Lite client
// port, its target's interrupt sent out as AXI4-Lite writes
// (bsg_irq_to_axil) to plic_notify_lp. Programs priority, enable and
// threshold through the host, raises the source and checks that notification
// writes come out of its master port (to plic_notify_lp + 4*target, data 0,
// never a read), that they stop once the interrupt is claimed and stay
// stopped until it is completed, and that the threshold and enable mask it.
// Source 0 is reserved (ID 0 means no interrupt), so the test uses source 1.
// It runs alone, so the notifications' timing is its own.

localparam plic_notify_wait_lp = 200;  // cycles for a notification to arrive
localparam plic_drain_lp       = 100;  // cycles for notifications in flight to land
localparam plic_quiet_lp       = 1000; // cycles that must pass with none

// Register offsets (rv_plic_reg_pkg), in the PLIC's window
localparam addr_t plic_prio1_lp      = plic_win_lp + 32'h0000_0004;
localparam addr_t plic_ip_lp         = plic_win_lp + 32'h0000_1000;
localparam addr_t plic_ie0_lp        = plic_win_lp + 32'h0000_2000;
localparam addr_t plic_threshold0_lp = plic_win_lp + 32'h0020_0000;
localparam addr_t plic_cc0_lp        = plic_win_lp + 32'h0020_0004;

always_ff @(posedge clk) if (!reset) begin
  if (plic_m_arvalid) $fatal(1, "plic: notification port read %h", plic_m_araddr);
  if (plic_m_awvalid & plic_m_awready & (plic_m_awaddr !== plic_notify_lp))
    $fatal(1, "plic: notification write to %h, expected %h", plic_m_awaddr, plic_notify_lp);
  if (plic_m_wvalid & plic_m_wready & ((plic_m_wdata !== '0) || (plic_m_wstrb !== '1)))
    $fatal(1, "plic: notification write data %h strobes %b, expected 0 and all ones", plic_m_wdata, plic_m_wstrb);
end

task automatic plic_expect_notify(input string what);
  automatic int start = mon_plic_m.w_addr_log.size();
  for (int i = 0; i < plic_notify_wait_lp; i++) begin
    @(posedge clk);
    if (mon_plic_m.w_addr_log.size() > start) return;
  end
  $fatal(1, "plic, %s: no notification within %0d cycles", what, plic_notify_wait_lp);
endtask

task automatic plic_expect_quiet(input string what);
  automatic int start;
  repeat (plic_drain_lp) @(posedge clk);
  start = mon_plic_m.w_addr_log.size();
  repeat (plic_quiet_lp) @(posedge clk);
  if (mon_plic_m.w_addr_log.size() != start)
    $fatal(1, "plic, %s: %0d notifications, expected none", what, mon_plic_m.w_addr_log.size() - start);
endtask

task automatic plic_set_src(input logic v);
  @(posedge clk);
  plic_src[1] <= v;
endtask

task automatic plic_test();
  plic_expect_quiet("after reset");
  host_write(plic_prio1_lp, 32'd1);
  host_write(plic_ie0_lp, 32'b10);
  host_write(plic_threshold0_lp, 32'd0);
  host_check(plic_prio1_lp, 32'h1, 32'd1, "plic priority");
  host_check(plic_ie0_lp, 32'h3, 32'b10, "plic enable");
  host_check(plic_threshold0_lp, 32'h1, 32'd0, "plic threshold");
  plic_expect_quiet("enabled, source low");
  plic_set_src(1'b1);
  plic_expect_notify("source raised");
  host_check(plic_ip_lp, 32'h3, 32'b10, "plic pending");
  // Claim: the interrupt drops and the notifications stop
  host_check(plic_cc0_lp, 32'h1, 32'd1, "plic claim");
  plic_expect_quiet("claimed");
  host_check(plic_ip_lp, 32'h3, 32'b00, "plic pending after claim");
  // Still claimed: the gateway holds the source until it is completed
  plic_set_src(1'b0);
  repeat (20) @(posedge clk);
  plic_set_src(1'b1);
  plic_expect_quiet("raised again before completion");
  // Completing with the source still high interrupts again
  host_write(plic_cc0_lp, 32'd1);
  plic_expect_notify("completed with the source high");
  // Claim and complete with the source low: no new interrupt
  host_check(plic_cc0_lp, 32'h1, 32'd1, "plic second claim");
  plic_set_src(1'b0);
  host_write(plic_cc0_lp, 32'd1);
  plic_expect_quiet("completed with the source low");
  // The priority must exceed the threshold
  plic_set_src(1'b1);
  plic_expect_notify("source raised again");
  host_write(plic_threshold0_lp, 32'd1);
  plic_expect_quiet("threshold equal to priority");
  host_write(plic_threshold0_lp, 32'd0);
  plic_expect_notify("threshold lowered");
  host_write(plic_ie0_lp, 32'b00);
  plic_expect_quiet("disabled");
  host_write(plic_ie0_lp, 32'b10);
  plic_expect_notify("enabled again");
  plic_set_src(1'b0);
  host_check(plic_cc0_lp, 32'h1, 32'd1, "plic final claim");
  host_write(plic_cc0_lp, 32'd1);
  plic_expect_quiet("final complete");
  $display("[PASS] plic_top: %0d register writes, %0d reads, %0d notifications",
           mon_plic_d.w_addr_log.size(), mon_plic_d.r_addr_log.size(), mon_plic_m.w_addr_log.size());
endtask
