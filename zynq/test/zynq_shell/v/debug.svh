// debug_top (bsg_axil_debug): the riscv-dbg debug module behind an AXI4-Lite
// client port (DMI registers, and the debug memory from debug_base_addr_p),
// with its system bus and halt sequence on its master port, which stands in
// for BlackParrot's.
//   1. activate the module; hartinfo reads back the wrapper's values
//   2. a halt request makes exactly the halt sequence on its master port: the
//      debug ROM's entry written to the npc address, then 1 and 0 to the
//      debug interrupt; nothing more until the request drops, and a second
//      halt request does it again
//   3. system bus accesses: 32-bit reads (read on address) and writes reach
//      the memory at the given address with the right data
//   4. the data registers read the same through the DMI and through the
//      debug memory, written from either side
//   5. reads queued back to back across the DMI and the debug memory come
//      back in order, each with its own data
// It runs alone, so "nothing more on its master port" means nothing at all.
// debug_top keeps bsg_axil_debug's default addresses.

localparam addr_t debug_base_lp     = 32'h0013_0000;
localparam addr_t debug_irq_addr_lp = 32'h0030_c000;
localparam addr_t debug_npc_addr_lp = 32'h0020_0010;
localparam data_t debug_npc_data_lp = 32'h0013_0800;

// DMI registers (word addresses x4) and the data registers in the debug
// memory, in the debug window
localparam addr_t dbg_data0_lp      = debug_win_lp + 4 * 'h04;
localparam addr_t dbg_data1_lp      = debug_win_lp + 4 * 'h05;
localparam addr_t dbg_dmcontrol_lp  = debug_win_lp + 4 * 'h10;
localparam addr_t dbg_dmstatus_lp   = debug_win_lp + 4 * 'h11;
localparam addr_t dbg_hartinfo_lp   = debug_win_lp + 4 * 'h12;
localparam addr_t dbg_sbcs_lp       = debug_win_lp + 4 * 'h38;
localparam addr_t dbg_sbaddress0_lp = debug_win_lp + 4 * 'h39;
localparam addr_t dbg_sbdata0_lp    = debug_win_lp + 4 * 'h3c;
localparam addr_t dbg_mem_data0_lp  = debug_win_lp + debug_base_lp + 'h380;
localparam addr_t dbg_mem_data1_lp  = debug_win_lp + debug_base_lp + 'h384;

localparam data_t dbg_dmactive_lp = 32'h1, dbg_haltreq_lp = 32'h8000_0000;
// sbaccess = 32-bit, sbreadonaddr
localparam data_t dbg_sbcs_cfg_lp = (32'd2 << 17) | (32'd1 << 20);
localparam data_t dbg_sbbusy_lp = 32'd1 << 21, dbg_sberror_lp = 32'h7 << 12;
// nscratch 2, dataaccess, datasize 2, dataaddr 0x380
localparam data_t dbg_hartinfo_exp_lp = (32'd2 << 20) | (32'd1 << 16) | (32'd2 << 12) | 32'h380;

localparam dbg_seq_wait_lp = 500;  // cycles for the halt sequence to land
localparam dbg_quiet_lp    = 1000; // cycles that must pass with nothing on its master port

// Its master port must see exactly these writes (and no reads) after the
// first w0 writes and r0 reads, counts taken before whatever triggers them
// (the debug module can start its halt sequence before the host's write that
// requested it gets its response)
task automatic dbg_expect_writes(input int w0, input int r0, input addr_t addrs [$], input data_t datas [$], input string what);
  for (int i = 0; i < dbg_seq_wait_lp && mon_debug_m.w_addr_log.size() - w0 < addrs.size(); i++) @(posedge clk);
  repeat (dbg_quiet_lp) @(posedge clk);
  if (mon_debug_m.r_addr_log.size() != r0)
    $fatal(1, "debug, %s: %0d reads on its master port, expected none", what, mon_debug_m.r_addr_log.size() - r0);
  if (mon_debug_m.w_addr_log.size() - w0 != addrs.size())
    $fatal(1, "debug, %s: %0d writes on its master port, expected %0d", what, mon_debug_m.w_addr_log.size() - w0, addrs.size());
  foreach (addrs[i])
    if (mon_debug_m.w_addr_log[w0+i] !== addrs[i] || mon_debug_m.w_data_log[w0+i] !== datas[i])
      $fatal(1, "debug, %s: write %0d is %h to %h, expected %h to %h", what, i
             , mon_debug_m.w_data_log[w0+i], mon_debug_m.w_addr_log[w0+i], datas[i], addrs[i]);
endtask

task automatic dbg_sb_wait(input string what);
  data_t sbcs;
  for (int i = 0; ; i++) begin
    if (i == 100) $fatal(1, "debug, %s: sbbusy never cleared", what);
    host_read(dbg_sbcs_lp, sbcs);
    if (sbcs & dbg_sberror_lp) $fatal(1, "debug, %s: sbcs %h reports an error", what, sbcs);
    if (!(sbcs & dbg_sbbusy_lp)) break;
  end
endtask

task automatic debug_test();
  automatic int halts = 0, sb_reads = 0, sb_writes = 0;
  // 1. Activate
  automatic int w0 = mon_debug_m.w_addr_log.size(), r0 = mon_debug_m.r_addr_log.size();
  host_write(dbg_dmcontrol_lp, dbg_dmactive_lp);
  host_check(dbg_dmcontrol_lp, dbg_dmactive_lp, dbg_dmactive_lp, "debug dmactive");
  host_check(dbg_dmstatus_lp, 32'h8f, 32'h80 | 32'h2, "debug dmstatus authenticated, version 0.13");
  host_check(dbg_hartinfo_lp, '1, dbg_hartinfo_exp_lp, "debug hartinfo");
  dbg_expect_writes(w0, r0, '{}, '{}, "after activating");
  // 2. Halt requests, each making the sequence once
  repeat (2) begin
    w0 = mon_debug_m.w_addr_log.size(); r0 = mon_debug_m.r_addr_log.size();
    host_write(dbg_dmcontrol_lp, dbg_haltreq_lp | dbg_dmactive_lp);
    dbg_expect_writes(w0, r0, '{debug_npc_addr_lp, debug_irq_addr_lp, debug_irq_addr_lp}
                      , '{debug_npc_data_lp, 32'd1, 32'd0}, "halt request");
    w0 = mon_debug_m.w_addr_log.size(); r0 = mon_debug_m.r_addr_log.size();
    host_write(dbg_dmcontrol_lp, dbg_dmactive_lp);
    dbg_expect_writes(w0, r0, '{}, '{}, "halt request dropped");
    halts++;
  end
  // 3. System bus: reads on address, then writes
  host_write(dbg_sbcs_lp, dbg_sbcs_cfg_lp);
  for (int i = 0; i < 8; i++) begin
    automatic addr_t addr = 32'h0080_1000 + 32'(i * 'h44);
    automatic int r0 = mon_debug_m.r_addr_log.size();
    host_write(dbg_sbaddress0_lp, addr);
    dbg_sb_wait("system bus read");
    host_check(dbg_sbdata0_lp, '1, mem.init_data(addr), "debug system bus read data");
    if (mon_debug_m.r_addr_log.size() != r0 + 1 || mon_debug_m.r_addr_log[r0] !== addr)
      $fatal(1, "debug, system bus read %0d: %0d reads on its master port, last at %h, expected 1 at %h", i
             , mon_debug_m.r_addr_log.size() - r0, mon_debug_m.r_addr_log[$], addr);
    sb_reads++;
  end
  host_write(dbg_sbcs_lp, dbg_sbcs_cfg_lp & ~(32'd1 << 20));
  for (int i = 0; i < 8; i++) begin
    automatic addr_t addr = 32'h0080_2000 + 32'(i * 'h24);
    automatic data_t wdata = $urandom();
    host_write(dbg_sbaddress0_lp, addr);
    host_write(dbg_sbdata0_lp, wdata);
    dbg_sb_wait("system bus write");
    if (mem.load(addr) !== wdata)
      $fatal(1, "debug, system bus write %0d: memory at %h is %h, expected %h", i, addr, mem.load(addr), wdata);
    sb_writes++;
  end
  // 4. Data registers, through the DMI and the debug memory
  host_write(dbg_data0_lp, 32'hcafe_f00d);
  host_write(dbg_data1_lp, 32'h1234_5678);
  host_check(dbg_mem_data0_lp, '1, 32'hcafe_f00d, "debug data0 in the debug memory");
  host_check(dbg_mem_data1_lp, '1, 32'h1234_5678, "debug data1 in the debug memory");
  host_write(dbg_mem_data0_lp, 32'h0bad_beef);
  host_check(dbg_data0_lp, '1, 32'h0bad_beef, "debug data0 written through the debug memory");
  host_check(dbg_data1_lp, '1, 32'h1234_5678, "debug data1 unchanged");
  // 5. Reads queued back to back, alternating between the DMI and the debug
  // memory, each answered with its own data in order
  begin
    automatic addr_t addrs [4] = '{dbg_data0_lp, dbg_mem_data1_lp, dbg_hartinfo_lp, dbg_mem_data0_lp};
    automatic data_t exps [4]  = '{32'h0bad_beef, 32'h1234_5678, dbg_hartinfo_exp_lp, 32'h0bad_beef};
    automatic int r0 = host.rdata_log.size();
    for (int i = 0; i < 40; i++) host.post_read(addrs[i % 4]);
    host.wait_idle();
    for (int i = 0; i < 40; i++)
      if (host.rdata_log[r0+i] !== exps[i % 4] || host.rresp_log[r0+i] !== 2'b00)
        $fatal(1, "debug: queued read %0d of %h returned %h (resp %b), expected %h", i, addrs[i % 4]
               , host.rdata_log[r0+i], host.rresp_log[r0+i], exps[i % 4]);
  end
  $display("[PASS] debug_top: %0d halt sequences, %0d system bus reads, %0d writes, %0d DMI/memory accesses"
           , halts, sb_reads, sb_writes, mon_debug_d.w_addr_log.size() + mon_debug_d.r_addr_log.size());
endtask

