// bsg_irq_to_axil: interrupt lines become AXI4-Lite writes. Sources rise on
// their own and in groups (several in the same cycle), with the shared
// memory's backpressure and long stalls where its port accepts nothing (the
// irq_stall gate). Each source stays high until a write for it arrives; every
// write must be to irq_addr_lp + 4*source, with data 0 and all byte strobes,
// only for a source that was high since its previous write, and it must
// never read. (plic_top has another one inside.)

localparam irq_num_rounds_lp = 400;
localparam irq_write_wait_lp = 2000; // cycles a raised source may wait for its write

// Checks each write as it is issued. irq_seen_high[i]: source i was high on
// some cycle since its last write was issued.
int irq_writes [irq_num_src_lp];
logic [irq_num_src_lp-1:0] irq_seen_high;
int irq_total_writes;
always_ff @(posedge clk) begin
  if (reset) begin
    irq_seen_high    <= '0;
    irq_total_writes <= 0;
    foreach (irq_writes[i]) irq_writes[i] <= 0;
  end else begin
    automatic logic [irq_num_src_lp-1:0] issued = '0;
    if (irqd_arvalid) $fatal(1, "irq_to_axil: read issued to %h", irqd_araddr);
    if (irqd_awvalid & irqd_awready) begin
      automatic addr_t off = irqd_awaddr - irq_addr_lp;
      automatic int src = off >> 2;
      if (off[1:0] != 2'b00 || off >= 4*irq_num_src_lp)
        $fatal(1, "irq_to_axil: write to %h, not an interrupt address", irqd_awaddr);
      if (!irq_seen_high[src])
        $fatal(1, "irq_to_axil: write for source %0d, which hasn't been high since its last write", src);
      issued[src]      = 1'b1;
      irq_writes[src]  <= irq_writes[src] + 1;
      irq_total_writes <= irq_total_writes + 1;
    end
    if (irqd_wvalid & irqd_wready) begin
      if (irqd_wdata !== '0) $fatal(1, "irq_to_axil: write data %h, expected 0", irqd_wdata);
      if (irqd_wstrb !== '1) $fatal(1, "irq_to_axil: write strobes %b, expected all ones", irqd_wstrb);
    end
    irq_seen_high <= (irq_seen_high & ~issued) | irq_src;
  end
end

// Raise the sources in mask (in one cycle), and lower each once a write for
// it has been issued
task automatic irq_raise(input logic [irq_num_src_lp-1:0] mask);
  automatic int start [irq_num_src_lp];
  automatic logic [irq_num_src_lp-1:0] waiting = mask;
  automatic int t = 0;
  foreach (start[i]) start[i] = irq_writes[i];
  @(posedge clk);
  irq_src <= irq_src | mask;
  while (waiting != '0) begin
    @(posedge clk);
    t++;
    for (int i = 0; i < irq_num_src_lp; i++)
      if (waiting[i] && (irq_writes[i] > start[i])) begin
        waiting[i] = 1'b0;
        irq_src[i] <= 1'b0;
      end
    if (t > irq_write_wait_lp)
      $fatal(1, "irq_to_axil: no write for sources %b within %0d cycles of raising %b", waiting, irq_write_wait_lp, mask);
  end
endtask

task automatic irq_test();
  automatic int stalled_rounds = 0;
  if (irq_total_writes != 0) $fatal(1, "irq_to_axil: %0d writes with no interrupt", irq_total_writes);
  // Each source alone, then all together
  for (int i = 0; i < irq_num_src_lp; i++) irq_raise(1 << i);
  irq_raise('1);
  for (int r = 0; r < irq_num_rounds_lp; r++) begin
    automatic logic [irq_num_src_lp-1:0] mask = irq_num_src_lp'($urandom_range((1 << irq_num_src_lp) - 1, 1));
    if ($urandom_range(7) == 0) begin
      // Hold the bus off while the sources rise
      stalled_rounds++;
      fork
        irq_raise(mask);
        begin
          irq_stall <= 1'b1;
          repeat ($urandom_range(100, 20)) @(posedge clk);
          irq_stall <= 1'b0;
        end
      join
    end else begin
      irq_raise(mask);
    end
    repeat ($urandom_range(10)) @(posedge clk);
  end
  // Once everything is low, the writes stop
  repeat (100) @(posedge clk);
  begin
    automatic int quiet = irq_total_writes;
    repeat (500) @(posedge clk);
    if (irq_total_writes != quiet) $fatal(1, "irq_to_axil: %0d writes with every source low", irq_total_writes - quiet);
  end
  if (mon_irq_m.bresp_log.size() != irq_total_writes)
    $fatal(1, "irq_to_axil: %0d writes issued, %0d responses", irq_total_writes, mon_irq_m.bresp_log.size());
  $display("[PASS] bsg_irq_to_axil: %0d rounds (%0d with stalls), %0d writes (per source %0d %0d %0d %0d)",
           irq_num_rounds_lp + irq_num_src_lp + 1, stalled_rounds, irq_total_writes,
           irq_writes[0], irq_writes[1], irq_writes[2], irq_writes[3]);
endtask
