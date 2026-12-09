// dma_top (bsg_axil_dma): CSRs programmed through the host, data moved
// through its master port in the shared memory. Transfers:
//   1. word copy with the interrupt enabled: completion raises interrupt_o and
//      sets STA=DONE/INT=1, and clearing INT returns STA to IDLE
//   2. strided read (every other word), first/last byte masks, completion
//      polled through STA with the interrupt disabled
//   3. widely spaced writes (16-byte stride)
//   4. CTL.fixed_ra: every read from the base address (fills the destination)
//   5. CTL.fixed_wa: every write to the base address, so the last write of
//      each byte its mask selects is what stays
//   6. two long copies, while the host keeps the memory busy with writes,
//      then with reads and writes (the interconnect check counts who got the
//      memory while both wanted it)
// Each must read exactly the source words, write exactly the destination
// words in order, and leave every destination byte as the masks select.

localparam addr_t dma_sta_lp = dma_win_lp + 'h00;
localparam addr_t dma_ctl_lp = dma_win_lp + 'h04;
localparam addr_t dma_int_lp = dma_win_lp + 'h08;
localparam addr_t dma_rba_lp = dma_win_lp + 'h0c;
localparam addr_t dma_wba_lp = dma_win_lp + 'h10;
localparam addr_t dma_ms0_lp = dma_win_lp + 'h14;
localparam addr_t dma_me0_lp = dma_win_lp + 'h18;
localparam addr_t dma_ls0_lp = dma_win_lp + 'h1c;

localparam dma_sta_idle_lp = 0, dma_sta_busy_lp = 1, dma_sta_done_lp = 3;
localparam dma_ctl_start_lp = 1 << 0, dma_ctl_int_lp = 1 << 1;
localparam dma_ctl_fixed_ra_lp = 1 << 2, dma_ctl_fixed_wa_lp = 1 << 3;

localparam dma_word_wait_lp = 2000; // cycles allowed per word moved

int dma_transfers_done = 0, dma_words_moved = 0;

task automatic dma_csr_expect(input addr_t addr, input data_t expected, input string what);
  data_t data;
  host_read(addr, data);
  if (data !== expected) $fatal(1, "dma, %s: CSR %h reads %h, expected %h", what, addr, data, expected);
endtask

// Programs and runs one transfer, then checks every request on its master
// port and the memory contents it left. Source and destination words are
// never written before, so the memory holds init_data() there.
task automatic dma_transfer(input addr_t rba, input addr_t wba
                            , input int length, input int rd_stride, input int wr_stride
                            , input strb_t ms0, input strb_t me0, input data_t ctl);
  data_t ls0 = {16'(length), 8'(wr_stride), 8'(rd_stride)};
  data_t data;
  int r_first = mon_dma_m.r_addr_log.size(), w_first = mon_dma_m.w_addr_log.size();
  bit int_en = (ctl & dma_ctl_int_lp) != 0;
  host_write(dma_rba_lp, rba);
  host_write(dma_wba_lp, wba);
  host_write(dma_ms0_lp, data_width_lp'(ms0));
  host_write(dma_me0_lp, data_width_lp'(me0));
  host_write(dma_ls0_lp, ls0);
  dma_csr_expect(dma_rba_lp, rba, "RBA readback");
  dma_csr_expect(dma_wba_lp, wba, "WBA readback");
  dma_csr_expect(dma_ms0_lp, data_width_lp'(ms0), "MS0 readback");
  dma_csr_expect(dma_me0_lp, data_width_lp'(me0), "ME0 readback");
  dma_csr_expect(dma_ls0_lp, ls0, "LS0 readback");
  dma_csr_expect(dma_sta_lp, dma_sta_idle_lp, "STA before start");
  host_write(dma_ctl_lp, ctl | dma_ctl_start_lp);
  dma_csr_expect(dma_sta_lp, dma_sta_busy_lp, "STA right after start");
  // Wait for completion: through interrupt_o if enabled, else by polling STA
  if (int_en) begin
    for (int i = 0; !dma_interrupt; i++) begin
      if (i == dma_word_wait_lp*length) $fatal(1, "dma, transfer %0d: no interrupt", dma_transfers_done);
      @(posedge clk);
    end
    dma_csr_expect(dma_sta_lp, dma_sta_done_lp, "STA after interrupt");
  end else begin
    for (int i = 0; ; i++) begin
      if (i == 100*length) $fatal(1, "dma, transfer %0d: STA never reached DONE", dma_transfers_done);
      host_read(dma_sta_lp, data);
      if (dma_interrupt) $fatal(1, "dma, transfer %0d: interrupt_o raised with the interrupt disabled", dma_transfers_done);
      if (data == dma_sta_done_lp) break;
      if (data != dma_sta_busy_lp) $fatal(1, "dma, transfer %0d: STA is %0d while running", dma_transfers_done, data);
      repeat (20) @(posedge clk);
    end
  end
  dma_csr_expect(dma_int_lp, 1, "INT after completion");
  // Clearing INT returns to IDLE and drops the interrupt
  host_write(dma_int_lp, 0);
  dma_csr_expect(dma_sta_lp, dma_sta_idle_lp, "STA after clearing INT");
  dma_csr_expect(dma_int_lp, 0, "INT after clearing");
  if (dma_interrupt) $fatal(1, "dma, transfer %0d: interrupt_o still high after clearing INT", dma_transfers_done);
  // Master port traffic: exactly the expected reads and writes, in order
  if (mon_dma_m.r_addr_log.size() - r_first != length)
    $fatal(1, "dma, transfer %0d: %0d reads, expected %0d", dma_transfers_done, mon_dma_m.r_addr_log.size() - r_first, length);
  if (mon_dma_m.w_addr_log.size() - w_first != length)
    $fatal(1, "dma, transfer %0d: %0d writes, expected %0d", dma_transfers_done, mon_dma_m.w_addr_log.size() - w_first, length);
  // Memory: each destination word is its initial value with each write's
  // masked bytes applied in order (a fixed write address takes them all)
  begin
    automatic data_t expected [addr_t];
    for (int i = 0; i < length; i++) begin
      automatic addr_t ra = (ctl & dma_ctl_fixed_ra_lp) ? rba : rba + (i << rd_stride);
      automatic addr_t wa = (ctl & dma_ctl_fixed_wa_lp) ? wba : wba + (i << wr_stride);
      automatic strb_t strb = (i == 0) ? ms0 : (i == length-1) ? me0 : '1;
      automatic data_t src = mem.init_data(ra);
      if (mon_dma_m.r_addr_log[r_first+i] !== ra)
        $fatal(1, "dma, transfer %0d: read %0d of %h, expected %h", dma_transfers_done, i, mon_dma_m.r_addr_log[r_first+i], ra);
      if (mon_dma_m.w_addr_log[w_first+i] !== wa)
        $fatal(1, "dma, transfer %0d: write %0d to %h, expected %h", dma_transfers_done, i, mon_dma_m.w_addr_log[w_first+i], wa);
      if (!expected.exists(wa)) expected[wa] = mem.init_data(wa);
      for (int b = 0; b < strb_width_lp; b++)
        if (strb[b]) expected[wa][8*b+:8] = src[8*b+:8];
    end
    foreach (expected[wa])
      if (mem.load(wa) !== expected[wa])
        $fatal(1, "dma, transfer %0d: word at %h is %h, expected %h", dma_transfers_done, wa, mem.load(wa), expected[wa]);
  end
  dma_transfers_done++;
  dma_words_moved += length;
endtask

task automatic dma_test();
  dma_transfer(32'h4100_0000, 32'h4200_0000, 1500, 2, 2, 4'b1111, 4'b1111, dma_ctl_int_lp);
  dma_transfer(32'h4001_0000, 32'h4002_0000, 48, 2, 2, 4'b1111, 4'b1111, dma_ctl_int_lp);
  dma_transfer(32'h4003_0000, 32'h4004_0004, 33, 3, 2, 4'b1100, 4'b0011, 0);
  dma_transfer(32'h4005_0008, 32'h4006_0000, 8, 2, 4, 4'b1111, 4'b1111, 0);
  dma_transfer(32'h4007_0004, 32'h4008_0000, 6, 2, 2, 4'b1111, 4'b1111, dma_ctl_fixed_ra_lp);
  dma_transfer(32'h4009_0000, 32'h400a_0010, 7, 2, 2, 4'b0011, 4'b1000, dma_ctl_fixed_wa_lp);
  while (hmem_phase < 2) @(posedge clk);
  dma_transfer(32'h4300_0000, 32'h4400_0000, 1500, 2, 2, 4'b1111, 4'b1111, dma_ctl_int_lp);
  $display("[PASS] dma_top: %0d transfers, %0d words moved", dma_transfers_done, dma_words_moved);
endtask
