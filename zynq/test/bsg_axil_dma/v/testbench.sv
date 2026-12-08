// bsg_axil_dma: CSRs programmed over the AXI4-Lite client port, data moved
// through the AXI4-Lite master port into a memory BFM (random backpressure on
// both ports). Five transfers:
//   1. word copy with the interrupt enabled: completion raises interrupt_o and
//      sets STA=DONE/INT=1, and clearing INT returns STA to IDLE
//   2. strided read (every other word), first/last byte masks, completion
//      polled through STA with the interrupt disabled
//   3. widely spaced writes (16-byte stride)
//   4. CTL.fixed_ra: every read from the base address (fills the destination)
//   5. CTL.fixed_wa: every write to the base address, so the last write of
//      each byte its mask selects is what stays
// Each must read exactly the source words, write exactly the destination
// words in order, and leave every destination byte as the masks select.

module testbench;

  localparam addr_width_lp = 32;
  localparam data_width_lp = 32;
  localparam strb_width_lp = data_width_lp/8;

  // CSR byte offsets (bsg_mla_dma_controller_core)
  localparam sta_lp = 'h00;
  localparam ctl_lp = 'h04;
  localparam int_lp = 'h08;
  localparam rba_lp = 'h0c;
  localparam wba_lp = 'h10;
  localparam ms0_lp = 'h14;
  localparam me0_lp = 'h18;
  localparam ls0_lp = 'h1c;

  // STA states and CTL bits
  localparam sta_idle_lp = 0, sta_busy_lp = 1, sta_done_lp = 3;
  localparam ctl_start_lp = 1 << 0, ctl_int_lp = 1 << 1;
  localparam ctl_fixed_ra_lp = 1 << 2, ctl_fixed_wa_lp = 1 << 3;

  localparam timeout_lp = 2000; // cycles allowed per CSR access / transfer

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

  // Ports named <prefix><signal><dir>, e.g. m_axil_awaddr_o
  `define AXIL_CONNECT(prefix, dir_o, dir_i, w) \
    .prefix``awaddr``dir_o(w``_awaddr), .prefix``awprot``dir_o(w``_awprot) \
    ,.prefix``awvalid``dir_o(w``_awvalid), .prefix``awready``dir_i(w``_awready) \
    ,.prefix``wdata``dir_o(w``_wdata), .prefix``wstrb``dir_o(w``_wstrb) \
    ,.prefix``wvalid``dir_o(w``_wvalid), .prefix``wready``dir_i(w``_wready) \
    ,.prefix``bresp``dir_i(w``_bresp), .prefix``bvalid``dir_i(w``_bvalid) \
    ,.prefix``bready``dir_o(w``_bready) \
    ,.prefix``araddr``dir_o(w``_araddr), .prefix``arprot``dir_o(w``_arprot) \
    ,.prefix``arvalid``dir_o(w``_arvalid), .prefix``arready``dir_i(w``_arready) \
    ,.prefix``rdata``dir_i(w``_rdata), .prefix``rresp``dir_i(w``_rresp) \
    ,.prefix``rvalid``dir_i(w``_rvalid), .prefix``rready``dir_o(w``_rready)

  `define BFM_CONNECT(dir_o, dir_i, w) \
    .awaddr``dir_o(w``_awaddr), .awprot``dir_o(w``_awprot) \
    ,.awvalid``dir_o(w``_awvalid), .awready``dir_i(w``_awready) \
    ,.wdata``dir_o(w``_wdata), .wstrb``dir_o(w``_wstrb) \
    ,.wvalid``dir_o(w``_wvalid), .wready``dir_i(w``_wready) \
    ,.bresp``dir_i(w``_bresp), .bvalid``dir_i(w``_bvalid) \
    ,.bready``dir_o(w``_bready) \
    ,.araddr``dir_o(w``_araddr), .arprot``dir_o(w``_arprot) \
    ,.arvalid``dir_o(w``_arvalid), .arready``dir_i(w``_arready) \
    ,.rdata``dir_i(w``_rdata), .rresp``dir_i(w``_rresp) \
    ,.rvalid``dir_i(w``_rvalid), .rready``dir_o(w``_rready)

  logic interrupt;

  bsg_axil_dma
   #(.m_axil_data_width_p(data_width_lp), .m_axil_addr_width_p(addr_width_lp)
     ,.s_axil_data_width_p(data_width_lp), .s_axil_addr_width_p(addr_width_lp)
     )
   dut
    (.clk_i(clk), .reset_i(reset)
     ,`AXIL_CONNECT(m_axil_, _o, _i, m)
     ,`AXIL_CONNECT(s_axil_, _i, _o, s)
     ,.interrupt_o(interrupt)
     );

  bsg_nonsynth_axil_master
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   master
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_o, _i, s));

  bsg_nonsynth_axil_mem
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   mem
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_i, _o, m));

  task automatic csr_write(input logic [addr_width_lp-1:0] addr, input logic [data_width_lp-1:0] data);
    int idx = master.writes_posted;
    master.post_write(addr, data);
    for (int i = 0; master.bresp_log.size() <= idx; i++) begin
      if (i == timeout_lp) $fatal(1, "CSR write of %h to offset %h got no write response", data, addr);
      @(posedge clk);
    end
    if (master.bresp_log[idx] !== 2'b00) $fatal(1, "CSR write to offset %h responded %b", addr, master.bresp_log[idx]);
  endtask

  task automatic csr_read(input logic [addr_width_lp-1:0] addr, output logic [data_width_lp-1:0] data);
    int idx = master.reads_posted;
    master.post_read(addr);
    for (int i = 0; master.rdata_log.size() <= idx; i++) begin
      if (i == timeout_lp) $fatal(1, "CSR read of offset %h got no read response", addr);
      @(posedge clk);
    end
    if (master.rresp_log[idx] !== 2'b00) $fatal(1, "CSR read of offset %h responded %b", addr, master.rresp_log[idx]);
    data = master.rdata_log[idx];
  endtask

  task automatic csr_expect(input logic [addr_width_lp-1:0] addr, input logic [data_width_lp-1:0] expected, input string what);
    logic [data_width_lp-1:0] data;
    csr_read(addr, data);
    if (data !== expected) $fatal(1, "%s: CSR at offset %h reads %h, expected %h", what, addr, data, expected);
  endtask

  int transfers_done = 0, words_moved = 0;

  // Programs and runs one transfer, then checks every request on the master
  // port and the memory contents it left. Source and destination words are
  // never written before, so the memory holds init_data() there.
  task automatic transfer(input logic [addr_width_lp-1:0] rba, input logic [addr_width_lp-1:0] wba
                          , input int length, input int rd_stride, input int wr_stride
                          , input logic [strb_width_lp-1:0] ms0, input logic [strb_width_lp-1:0] me0
                          , input logic [data_width_lp-1:0] ctl);
    logic [data_width_lp-1:0] ls0 = {16'(length), 8'(wr_stride), 8'(rd_stride)};
    logic [data_width_lp-1:0] data;
    int r_first = mem.r_addr_log.size(), w_first = mem.w_addr_log.size();
    bit int_en = (ctl & ctl_int_lp) != 0;

    csr_write(rba_lp, rba);
    csr_write(wba_lp, wba);
    csr_write(ms0_lp, data_width_lp'(ms0));
    csr_write(me0_lp, data_width_lp'(me0));
    csr_write(ls0_lp, ls0);
    csr_expect(rba_lp, rba, "RBA readback");
    csr_expect(wba_lp, wba, "WBA readback");
    csr_expect(ms0_lp, data_width_lp'(ms0), "MS0 readback");
    csr_expect(me0_lp, data_width_lp'(me0), "ME0 readback");
    csr_expect(ls0_lp, ls0, "LS0 readback");
    csr_expect(sta_lp, sta_idle_lp, "STA before start");

    csr_write(ctl_lp, ctl | ctl_start_lp);
    csr_expect(sta_lp, sta_busy_lp, "STA right after start");

    // Wait for completion: through interrupt_o if enabled, else by polling STA
    if (int_en) begin
      for (int i = 0; !interrupt; i++) begin
        if (i == timeout_lp*length) $fatal(1, "transfer %0d: no interrupt", transfers_done);
        @(posedge clk);
      end
      csr_expect(sta_lp, sta_done_lp, "STA after interrupt");
    end else begin
      for (int i = 0; ; i++) begin
        if (i == length) $fatal(1, "transfer %0d: STA never reached DONE", transfers_done);
        csr_read(sta_lp, data);
        if (interrupt) $fatal(1, "transfer %0d: interrupt_o raised with the interrupt disabled", transfers_done);
        if (data == sta_done_lp) break;
        if (data != sta_busy_lp) $fatal(1, "transfer %0d: STA is %0d while running", transfers_done, data);
        repeat (20) @(posedge clk);
      end
    end
    csr_expect(int_lp, 1, "INT after completion");

    // Clearing INT returns to IDLE and drops the interrupt
    csr_write(int_lp, 0);
    csr_expect(sta_lp, sta_idle_lp, "STA after clearing INT");
    csr_expect(int_lp, 0, "INT after clearing");
    if (interrupt) $fatal(1, "transfer %0d: interrupt_o still high after clearing INT", transfers_done);

    // Master port traffic: exactly the expected reads and writes, in order
    if (mem.r_addr_log.size() - r_first != length)
      $fatal(1, "transfer %0d: %0d reads, expected %0d", transfers_done, mem.r_addr_log.size() - r_first, length);
    if (mem.w_addr_log.size() - w_first != length)
      $fatal(1, "transfer %0d: %0d writes, expected %0d", transfers_done, mem.w_addr_log.size() - w_first, length);
    // Memory: each destination word is its initial value with each write's
    // masked bytes applied in order (a fixed write address takes them all)
    begin
      automatic logic [data_width_lp-1:0] expected [logic [addr_width_lp-1:0]];
      for (int i = 0; i < length; i++) begin
        automatic logic [addr_width_lp-1:0] ra = (ctl & ctl_fixed_ra_lp) ? rba : rba + (i << rd_stride);
        automatic logic [addr_width_lp-1:0] wa = (ctl & ctl_fixed_wa_lp) ? wba : wba + (i << wr_stride);
        automatic logic [strb_width_lp-1:0] strb = (i == 0) ? ms0 : (i == length-1) ? me0 : '1;
        automatic logic [data_width_lp-1:0] src = mem.init_data(ra);
        if (mem.r_addr_log[r_first+i] !== ra)
          $fatal(1, "transfer %0d: read %0d of %h, expected %h", transfers_done, i, mem.r_addr_log[r_first+i], ra);
        if (mem.w_addr_log[w_first+i] !== wa)
          $fatal(1, "transfer %0d: write %0d to %h, expected %h", transfers_done, i, mem.w_addr_log[w_first+i], wa);
        if (!expected.exists(wa)) expected[wa] = mem.init_data(wa);
        for (int b = 0; b < strb_width_lp; b++)
          if (strb[b]) expected[wa][8*b+:8] = src[8*b+:8];
      end
      foreach (expected[wa])
        if (mem.load(wa) !== expected[wa])
          $fatal(1, "transfer %0d: word at %h is %h, expected %h", transfers_done, wa, mem.load(wa), expected[wa]);
    end
    transfers_done++;
    words_moved += length;
  endtask

  initial begin
    repeat (5) @(posedge clk);
    reset = 1'b0;

    transfer('h0001_0000, 'h0002_0000, 48, 2, 2, 4'b1111, 4'b1111, ctl_int_lp);
    transfer('h0003_0000, 'h0004_0004, 33, 3, 2, 4'b1100, 4'b0011, 0);
    transfer('h0005_0008, 'h0006_0000, 8, 2, 4, 4'b1111, 4'b1111, 0);
    transfer('h0007_0004, 'h0008_0000, 6, 2, 2, 4'b1111, 4'b1111, ctl_fixed_ra_lp);
    transfer('h0009_0000, 'h000a_0010, 7, 2, 2, 4'b0011, 4'b1000, ctl_fixed_wa_lp);

    $display("[PASS] bsg_axil_dma: %0d transfers, %0d words moved, %0d CSR writes, %0d CSR reads",
             transfers_done, words_moved, master.writes_posted, master.reads_posted);
    $finish;
  end

  initial begin
    #10ms;
    $fatal(1, "timed out");
  end

endmodule
