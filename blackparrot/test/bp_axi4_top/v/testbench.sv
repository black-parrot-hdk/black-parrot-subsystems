// bp_axi4_top (e_bp_unicore_tinyparrot_cfg: 64-bit BedRock fills) with AXI4
// on all three ports: a host manager on s_axi, the host device (axi_dev.sv)
// on m_axi, and bsg_nonsynth_axi_mem on m01_axi. Every model adds random
// delays on every channel.
//
// With the core frozen, the host uses s_axi to:
//  - load the program into DRAM with 8-beat INCR bursts, the ID changing
//    every second burst (bsg_axi_fifo_client pipelines a run of one ID and
//    stalls on a change)
//  - read it back with WRAP bursts that start mid-line, 8 beats over a line
//    and 4 over a half line
//  - write a FIXED burst (the last beat stays) and read it back with one
//  - write every size at every offset of a doubleword, single transfers and
//    narrow INCR bursts that cross lanes, then read it all back, full width
//    and narrow
//  - set the cache modes and npc, and unfreeze the core
// Each response must have its burst's ID, rlast on its last beat, OKAY, and
// the data the testbench's byte model holds for the beat's address.
//
// The core then runs prog.S: prints "BlackParrot\n", passes getchar to
// putint, makes 8, 16, 32 and 64-bit accesses at every offset of a scratch
// page on m_axi (axi_dev checks each one's size, alignment and strobes; the
// program checks the data it reads back), streams lines through its L2 so
// that m01_axi sees line fills and writebacks, and finishes with 0.
// The device must see exactly the program's I/O, in order. m01_axi bursts
// must be aligned 8-beat WRAP lines of 64-bit beats with full strobes.
//
// Does not test:
//  - other configs or widths (bp_axi4_top only supports 64-bit fills and I/O);
//    so not the DMA packet's mask width either, which matters only when the
//    L2's data and fill widths differ
//  - bsg_axi_fifo_client's ID policy beyond responses' IDs and order: which
//    transactions it overlaps only changes throughput
//  - AXI error responses (every model answers OKAY), exclusive access
//  - s_axi reads and writes to anything but DRAM and the config registers
//  - m_axi requests in flight together (bp_axi_master takes one at a time)
//  - any assertion in the simulation until the host's first s_axi write
//    response: Verilator's $assertoff ignores its scope argument

`include "bp_common_defines.svh"
`include "bp_me_defines.svh"

module testbench
 import bp_common_pkg::*;
 import bp_be_pkg::*;
 import bp_me_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_unicore_tinyparrot_cfg
   `declare_bp_proc_params(bp_params_p)
   );

  `include "prog.svh"

  // The program's addresses (prog.S)
  localparam logic [31:0] dram_base_lp = 32'h8000_0000;
  localparam logic [31:0] getchar_lp   = 32'h0010_0000;
  localparam logic [31:0] scratch_lp   = 32'h0010_8000;
  localparam logic [63:0] d0_lp        = 64'h8877_6655_4433_2211;
  localparam logic [31:0] region_lp    = 32'h8010_0200;
  localparam logic [31:0] stride_lp    = 32'h2000;
  localparam lines_lp                  = 16;
  localparam logic [63:0] magic_lp     = 64'h5a5a_a5a5;
  localparam string       message_lp   = "BlackParrot\n";
  localparam logic [63:0] getchar_data_lp = 64'h1234_5678_9abc_def0;

  // The host's own DRAM test area, away from the program and its lines
  localparam logic [31:0] host_area_lp = dram_base_lp + 32'h1_0000;

  localparam aw_lp = 32, dw_lp = 64, id_lp = 4;
  localparam bytes_lp = dw_lp/8;
  localparam line_bytes_lp = 64;

  logic clk = 1'b0, rt_clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;
  always #50 rt_clk = ~rt_clk;

  int cycle = 0;
  always @(posedge clk) if (!reset) cycle <= cycle + 1;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  // In cycles, not time
  localparam timeout_cycles_lp = 500000;
  initial begin
    repeat (timeout_cycles_lp) @(posedge clk);
    $display("bp_axi4_top: printed \"%s\", finish %0d; s_axi %0d write bursts, %0d read beats answered; m01_axi %0d write, %0d read bursts"
             , out, finish, host.b_log.size(), host.r_log.size(), mem_writes, mem_reads);
    $fatal(1, "timed out after %0d cycles", timeout_cycles_lp);
  end

  `define AXI_WIRES(w) \
    logic [id_lp-1:0] w``_awid, w``_bid, w``_arid, w``_rid; \
    logic [aw_lp-1:0] w``_awaddr, w``_araddr; \
    logic [7:0] w``_awlen, w``_arlen; \
    logic [2:0] w``_awsize, w``_arsize, w``_awprot, w``_arprot; \
    logic [1:0] w``_awburst, w``_arburst, w``_bresp, w``_rresp; \
    logic [3:0] w``_awcache, w``_arcache, w``_awqos, w``_arqos, w``_awregion, w``_arregion; \
    logic w``_awlock, w``_arlock; \
    logic w``_awvalid, w``_awready, w``_wvalid, w``_wready, w``_wlast, w``_bvalid, w``_bready; \
    logic w``_arvalid, w``_arready, w``_rvalid, w``_rready, w``_rlast; \
    logic [dw_lp-1:0] w``_wdata, w``_rdata; \
    logic [bytes_lp-1:0] w``_wstrb;

  // A bp_axi4_top AXI port: prefix (m_axi_, s_axi_, m01_axi_), the suffix of
  // the signals it drives and of those it takes, and the wires
  `define AXI_PORT(p, o, i, w) \
    .p``awid``o(w``_awid), .p``awaddr``o(w``_awaddr), .p``awlen``o(w``_awlen), .p``awsize``o(w``_awsize) \
    ,.p``awburst``o(w``_awburst), .p``awlock``o(w``_awlock), .p``awcache``o(w``_awcache) \
    ,.p``awprot``o(w``_awprot), .p``awqos``o(w``_awqos), .p``awregion``o(w``_awregion) \
    ,.p``awvalid``o(w``_awvalid), .p``awready``i(w``_awready) \
    ,.p``wdata``o(w``_wdata), .p``wstrb``o(w``_wstrb), .p``wlast``o(w``_wlast) \
    ,.p``wvalid``o(w``_wvalid), .p``wready``i(w``_wready) \
    ,.p``bid``i(w``_bid), .p``bresp``i(w``_bresp), .p``bvalid``i(w``_bvalid), .p``bready``o(w``_bready) \
    ,.p``arid``o(w``_arid), .p``araddr``o(w``_araddr), .p``arlen``o(w``_arlen), .p``arsize``o(w``_arsize) \
    ,.p``arburst``o(w``_arburst), .p``arlock``o(w``_arlock), .p``arcache``o(w``_arcache) \
    ,.p``arprot``o(w``_arprot), .p``arqos``o(w``_arqos), .p``arregion``o(w``_arregion) \
    ,.p``arvalid``o(w``_arvalid), .p``arready``i(w``_arready) \
    ,.p``rid``i(w``_rid), .p``rdata``i(w``_rdata), .p``rresp``i(w``_rresp), .p``rlast``i(w``_rlast) \
    ,.p``rvalid``i(w``_rvalid), .p``rready``o(w``_rready)

  `AXI_WIRES(h)    // host -> s_axi
  `AXI_WIRES(io)   // m_axi -> host device
  `AXI_WIRES(mem)  // m01_axi -> memory

  bp_axi4_top
   #(.bp_params_p(bp_params_p)
     ,.m_axi_addr_width_p(aw_lp), .m_axi_data_width_p(dw_lp), .m_axi_id_width_p(id_lp)
     ,.s_axi_addr_width_p(aw_lp), .s_axi_data_width_p(dw_lp), .s_axi_id_width_p(id_lp)
     ,.m01_axi_addr_width_p(aw_lp), .m01_axi_data_width_p(dw_lp), .m01_axi_id_width_p(id_lp)
     )
   dut
    (.clk_i(clk), .reset_i(reset), .rt_clk_i(rt_clk)
     ,.my_did_i(did_width_p'(1)), .host_did_i('1)
     ,`AXI_PORT(m_axi_, _o, _i, io)
     ,`AXI_PORT(s_axi_, _i, _o, h)
     ,`AXI_PORT(m01_axi_, _o, _i, mem)
     );

  bsg_nonsynth_axi_master
   #(.addr_width_p(aw_lp), .data_width_p(dw_lp), .id_width_p(id_lp))
   host
    (.clk_i(clk), .reset_i(reset), `AXI_PORT(, _o, _i, h));

  axi_dev
   #(.addr_width_p(aw_lp), .data_width_p(dw_lp), .id_width_p(id_lp)
     ,.getchar_addr_p(getchar_lp), .getchar_data_p(getchar_data_lp)
     )
   dev
    (.clk_i(clk), .reset_i(reset)
     ,.awid_i(io_awid), .awaddr_i(io_awaddr), .awlen_i(io_awlen), .awsize_i(io_awsize), .awburst_i(io_awburst)
     ,.awvalid_i(io_awvalid), .awready_o(io_awready)
     ,.wdata_i(io_wdata), .wstrb_i(io_wstrb), .wlast_i(io_wlast), .wvalid_i(io_wvalid), .wready_o(io_wready)
     ,.bid_o(io_bid), .bresp_o(io_bresp), .bvalid_o(io_bvalid), .bready_i(io_bready)
     ,.arid_i(io_arid), .araddr_i(io_araddr), .arlen_i(io_arlen), .arsize_i(io_arsize), .arburst_i(io_arburst)
     ,.arvalid_i(io_arvalid), .arready_o(io_arready)
     ,.rid_o(io_rid), .rdata_o(io_rdata), .rresp_o(io_rresp), .rlast_o(io_rlast)
     ,.rvalid_o(io_rvalid), .rready_i(io_rready)
     );

  // 2 MiB from the DRAM base (the memory indexes by the low address bits)
  localparam mem_els_lp = (1 << 21) / bytes_lp;
  bsg_nonsynth_axi_mem
   #(.axi_id_width_p(id_lp), .axi_addr_width_p(aw_lp), .axi_data_width_p(dw_lp)
     ,.axi_len_width_p(8), .mem_els_p(mem_els_lp)
     )
   dram
    (.clk_i(clk), .reset_i(reset)
     ,.axi_awid_i(mem_awid), .axi_awaddr_i(mem_awaddr), .axi_awlen_i(mem_awlen), .axi_awburst_i(mem_awburst)
     ,.axi_awvalid_i(mem_awvalid), .axi_awready_o(mem_awready)
     ,.axi_wdata_i(mem_wdata), .axi_wstrb_i(mem_wstrb), .axi_wlast_i(mem_wlast)
     ,.axi_wvalid_i(mem_wvalid), .axi_wready_o(mem_wready)
     ,.axi_bid_o(mem_bid), .axi_bresp_o(mem_bresp), .axi_bvalid_o(mem_bvalid), .axi_bready_i(mem_bready)
     ,.axi_arid_i(mem_arid), .axi_araddr_i(mem_araddr), .axi_arlen_i(mem_arlen), .axi_arburst_i(mem_arburst)
     ,.axi_arvalid_i(mem_arvalid), .axi_arready_o(mem_arready)
     ,.axi_rid_o(mem_rid), .axi_rdata_o(mem_rdata), .axi_rresp_o(mem_rresp), .axi_rlast_o(mem_rlast)
     ,.axi_rvalid_o(mem_rvalid), .axi_rready_i(mem_rready)
     );

  //==========================================================================
  // m01_axi: every burst an aligned 8-beat WRAP line, every write beat whole
  //==========================================================================
  localparam mem_beats_lp = line_bytes_lp / bytes_lp;

  function automatic bit in_region(logic [31:0] a);
    automatic logic [31:0] off = a - region_lp;
    return (a >= region_lp) && (off / stride_lp < lines_lp) && (off % stride_lp < line_bytes_lp);
  endfunction

  int mem_writes = 0, mem_reads = 0, region_writes = 0, region_reads = 0, mem_w_beat = 0;
  `define CHECK_LINE(what, addr, len, size, burst) \
    if (len !== 8'(mem_beats_lp-1) || size !== 3'($clog2(bytes_lp)) || burst !== 2'b10 \
        || addr % line_bytes_lp != 0 || addr < dram_base_lp || addr - dram_base_lp >= bytes_lp*mem_els_lp) \
      $fatal(1, "m01_axi: %s burst at %h len %0d size %0d burst %b, expected an aligned WRAP line of %0d x %0d bytes in the memory" \
             , what, addr, len, size, burst, mem_beats_lp, bytes_lp);
  always @(posedge clk)
    if (!reset) begin
      if (mem_awvalid & mem_awready) begin
        `CHECK_LINE("write", mem_awaddr, mem_awlen, mem_awsize, mem_awburst)
        mem_writes++;
        region_writes += in_region(mem_awaddr);
      end
      if (mem_wvalid & mem_wready) begin
        if (mem_wstrb !== '1) $fatal(1, "m01_axi: write beat strobes %b", mem_wstrb);
        if (mem_wlast !== (mem_w_beat == mem_beats_lp-1)) $fatal(1, "m01_axi: wlast %b on beat %0d", mem_wlast, mem_w_beat);
        mem_w_beat = (mem_w_beat + 1) % mem_beats_lp;
      end
      if (mem_arvalid & mem_arready) begin
        `CHECK_LINE("read", mem_araddr, mem_arlen, mem_arsize, mem_arburst)
        mem_reads++;
        region_reads += in_region(mem_araddr);
      end
    end

  //==========================================================================
  // Host device: putchar, putint, finish; the scratch page's traffic
  //==========================================================================
  string out = "";
  logic [31:0] putints [$];
  int finish = -1, finish_cycle = 0, dev_w_seen = 0;
  typedef struct { logic [31:0] addr; logic [2:0] sz; logic [63:0] value; } io_s;
  io_s scratch_w [$];

  always @(posedge clk)
    if (!reset)
      while (dev_w_seen < dev.w_log.size()) begin
        automatic logic [31:0] a = dev.w_log[dev_w_seen].addr;
        automatic logic [63:0] v = dev.w_log[dev_w_seen].value;
        if (finish != -1) $fatal(1, "m_axi: write to %h after the program finished", a);
        case (a & 32'hffff_f000)
          32'h0010_1000: out = {out, string'(v[7:0])};
          32'h0010_5000: putints.push_back(v[31:0]);
          32'h0010_2000: begin finish = int'(v[7:0]); finish_cycle = cycle; end
          scratch_lp: scratch_w.push_back('{addr: a, sz: dev.w_log[dev_w_seen].sz, value: v});
          default: $fatal(1, "m_axi: write to %h, not a host device address", a);
        endcase
        dev_w_seen++;
      end

  //==========================================================================
  // The host's s_axi traffic, and what DRAM must then hold
  //==========================================================================
  // The bytes the host has written, and the program's doublewords
  logic [7:0] dram_bytes [logic [31:0]];

  function automatic logic [7:0] dram_byte(logic [31:0] a);
    automatic int w = (a - dram_base_lp) / 4;
    if (dram_bytes.exists(a)) return dram_bytes[a];
    if (a >= dram_base_lp && w < prog_words_lp) return prog_lp[w][8*(a%4)+:8];
    $fatal(1, "s_axi: read of %h, which the host never wrote", a);
    return 8'hxx;
  endfunction

  // A beat's address in a burst (AXI's A3.4.1)
  function automatic logic [31:0] beat_addr(logic [31:0] a, logic [7:0] len, logic [2:0] size
                                            , logic [1:0] burst, int i);
    automatic int nb = 1 << size;
    automatic logic [31:0] aligned = a - (a % nb);
    if (burst == 2'b00) return a;
    if (i == 0) return a;
    if (burst == 2'b01) return aligned + nb*i;
    begin
      automatic int dtsize = nb * (int'(len) + 1);
      automatic logic [31:0] lower = a - (a % dtsize);
      return lower + ((a - lower + nb*i) % dtsize);
    end
  endfunction

  // A beat's strobes: the bytes of its transfer within the bus
  function automatic logic [bytes_lp-1:0] beat_strb(logic [31:0] ba, logic [2:0] size);
    automatic int nb = 1 << size;
    automatic int lo = ba % bytes_lp;
    automatic int hi = (ba - (ba % nb)) % bytes_lp + nb;
    automatic logic [bytes_lp-1:0] s = '0;
    for (int b = lo; b < hi; b++) s[b] = 1'b1;
    return s;
  endfunction

  int b_seen = 0, r_seen = 0, bursts_written = 0, beats_read = 0;
  logic [id_lp-1:0] b_ids [$];
  typedef struct { logic [31:0] addr; logic [7:0] len; logic [2:0] sz; logic [1:0] burst; logic [id_lp-1:0] id; } burst_s;
  burst_s reads [$];

  // A burst write: the data of each beat's bytes come from bytes_of
  task automatic host_burst_write(logic [31:0] a, logic [id_lp-1:0] id, logic [7:0] len
                                  , logic [2:0] size, logic [1:0] burst, logic [7:0] bytes_of [logic [31:0]]);
    automatic logic [dw_lp-1:0] data [$];
    automatic logic [bytes_lp-1:0] strb [$];
    for (int i = 0; i <= int'(len); i++) begin
      automatic logic [31:0] ba = beat_addr(a, len, size, burst, i);
      automatic logic [bytes_lp-1:0] s = beat_strb(ba, size);
      automatic logic [dw_lp-1:0] d = '0;
      for (int b = 0; b < bytes_lp; b++)
        if (s[b]) begin
          automatic logic [31:0] byte_a = ba - (ba % bytes_lp) + b;
          d[8*b+:8] = bytes_of[byte_a];
          dram_bytes[byte_a] = bytes_of[byte_a];
        end
      data.push_back(d);
      strb.push_back(s);
    end
    host.post_write(a, id, len, size, burst, data, strb);
    b_ids.push_back(id);
  endtask

  task automatic host_burst_read(logic [31:0] a, logic [id_lp-1:0] id, logic [7:0] len
                                 , logic [2:0] size, logic [1:0] burst);
    host.post_read(a, id, len, size, burst);
    reads.push_back('{addr: a, len: len, sz: size, burst: burst, id: id});
  endtask

  // Checks every response that has arrived: IDs in order, OKAY, rlast on a
  // burst's last beat, and each read beat's bytes against the model
  task automatic check_host();
    while (b_seen < host.b_log.size()) begin
      if (host.b_log[b_seen].resp !== 2'b00 || host.b_log[b_seen].id !== b_ids[b_seen])
        $fatal(1, "s_axi: write burst %0d response id %h resp %b, expected id %h OKAY"
               , b_seen, host.b_log[b_seen].id, host.b_log[b_seen].resp, b_ids[b_seen]);
      b_seen++;
    end
    while (r_seen < host.r_log.size()) begin
      automatic burst_s r = reads[0];
      automatic logic [31:0] ba = beat_addr(r.addr, r.len, r.sz, r.burst, beats_read);
      automatic logic [bytes_lp-1:0] s = beat_strb(ba, r.sz);
      automatic bit last = (beats_read == int'(r.len));
      if (host.r_log[r_seen].resp !== 2'b00 || host.r_log[r_seen].id !== r.id || host.r_log[r_seen].last !== last)
        $fatal(1, "s_axi: read of %h beat %0d id %h resp %b last %b, expected id %h OKAY last %b"
               , r.addr, beats_read, host.r_log[r_seen].id, host.r_log[r_seen].resp, host.r_log[r_seen].last, r.id, last);
      for (int b = 0; b < bytes_lp; b++)
        if (s[b]) begin
          automatic logic [31:0] byte_a = ba - (ba % bytes_lp) + b;
          if (host.r_log[r_seen].data[8*b+:8] !== dram_byte(byte_a))
            $fatal(1, "s_axi: read of %h burst %b beat %0d (address %h): byte %h is %h, expected %h"
                   , r.addr, r.burst, beats_read, ba, byte_a, host.r_log[r_seen].data[8*b+:8], dram_byte(byte_a));
        end
      r_seen++;
      if (last) begin
        beats_read = 0;
        void'(reads.pop_front());
      end else
        beats_read++;
    end
  endtask

  task automatic host_sync();
    host.wait_idle();
    check_host();
  endtask

  // The config registers of core 0, through BlackParrot's I/O
  function automatic logic [31:0] cfg_addr(logic [dev_addr_width_gp-1:0] r);
    return 32'(cfg_base_addr_gp) + 32'(r);
  endfunction

  task automatic cfg_write(logic [dev_addr_width_gp-1:0] r, logic [31:0] v);
    automatic logic [7:0] b [logic [31:0]];
    automatic logic [31:0] a = cfg_addr(r);
    for (int i = 0; i < 8; i++) b[a+i] = (i < 4) ? v[8*i+:8] : 8'h00;
    host_burst_write(a, '0, 8'd0, 3'd3, 2'b01, b);
    host_sync();
  endtask

  task automatic host_tests();
    automatic logic [7:0] b [logic [31:0]];
    automatic int lines = (4*prog_words_lp + line_bytes_lp - 1) / line_bytes_lp;
    // Its logic needs a few cycles out of reset
    repeat (10) @(posedge clk);

    // 1. the program, in 8-beat INCR bursts; IDs 0 0 1 1 2 2 ...
    for (int i = 0; i < lines*line_bytes_lp; i++) begin
      automatic int w = i / 4;
      b[dram_base_lp + i] = (w < prog_words_lp) ? prog_lp[w][8*(i%4)+:8] : 8'h00;
    end
    for (int l = 0; l < lines; l++)
      host_burst_write(dram_base_lp + line_bytes_lp*l, id_lp'(l/2), 8'(mem_beats_lp-1), 3'd3, 2'b01, b);
    host_sync();

    // 2. read back: 8-beat WRAP from 0x18 into each line, 4-beat WRAP from 0x30
    for (int l = 0; l < lines; l++) begin
      host_burst_read(dram_base_lp + line_bytes_lp*l + 32'h18, id_lp'(l%3), 8'(mem_beats_lp-1), 3'd3, 2'b10);
      host_burst_read(dram_base_lp + line_bytes_lp*l + 32'h30, id_lp'(l%3), 8'd3, 3'd3, 2'b10);
    end
    host_sync();

    // 3. FIXED: four beats to one doubleword leave the last; four reads of it
    begin
      automatic logic [dw_lp-1:0] data [$];
      automatic logic [bytes_lp-1:0] strb [$];
      for (int i = 0; i < 4; i++) begin
        data.push_back(64'hf00d_0000_0000_0000 | 64'(i));
        strb.push_back('1);
      end
      host.post_write(host_area_lp, id_lp'(5), 8'd3, 3'd3, 2'b00, data, strb);
      b_ids.push_back(id_lp'(5));
      for (int i = 0; i < 8; i++) dram_bytes[host_area_lp+i] = data[3][8*i+:8];
      host_sync();
      host_burst_read(host_area_lp, id_lp'(6), 8'd3, 3'd3, 2'b00);
      host_sync();
    end

    // 4. every size at every offset of its own doubleword
    for (int s = 0; s < 4; s++) begin
      automatic logic [31:0] base = host_area_lp + 32'h10 + 8*s;
      for (int k = 0; k < 8; k += (1 << s)) begin
        automatic logic [7:0] nb [logic [31:0]];
        for (int i = 0; i < (1 << s); i++) nb[base+k+i] = 8'($urandom);
        host_burst_write(base + k, id_lp'(s), 8'd0, 3'(s), 2'b01, nb);
      end
    end
    host_sync();
    for (int s = 0; s < 4; s++) begin
      automatic logic [31:0] base = host_area_lp + 32'h10 + 8*s;
      for (int rs = 0; rs < 4; rs++)
        for (int k = 0; k < 8; k += (1 << rs))
          host_burst_read(base + k, id_lp'(rs), 8'd0, 3'(rs), 2'b01);
    end
    host_sync();

    // 5. narrow INCR bursts across lanes, over four doublewords written whole
    //    first: 4 words from offset 4, 4 halves from offset 2
    begin
      automatic logic [7:0] fb [logic [31:0]], nb [logic [31:0]];
      for (int i = 0; i < 32; i++) begin
        fb[host_area_lp + 32'h40 + i] = 8'($urandom);
        nb[host_area_lp + 32'h40 + i] = 8'($urandom);
      end
      host_burst_write(host_area_lp + 32'h40, id_lp'(7), 8'd3, 3'd3, 2'b01, fb);
      host_burst_write(host_area_lp + 32'h44, id_lp'(7), 8'd3, 3'd2, 2'b01, nb);
      host_burst_write(host_area_lp + 32'h52, id_lp'(7), 8'd3, 3'd1, 2'b01, nb);
      host_sync();
      host_burst_read(host_area_lp + 32'h40, id_lp'(8), 8'd3, 3'd3, 2'b01);
      host_burst_read(host_area_lp + 32'h46, id_lp'(8), 8'd3, 3'd1, 2'b01);
      host_burst_read(host_area_lp + 32'h4c, id_lp'(9), 8'd3, 3'd2, 2'b01);
      host_sync();
    end

    // 6. boot
    cfg_write(cfg_reg_icache_mode_gp, 32'(e_lce_mode_normal));
    cfg_write(cfg_reg_dcache_mode_gp, 32'(e_lce_mode_normal));
    cfg_write(cfg_reg_npc_gp, dram_base_lp);
    cfg_write(cfg_reg_freeze_gp, 32'(e_core_status_run));
  endtask

  // BlackParrot's assertions only mean something once its L2 has swept its
  // tags after reset; the host's first write response comes after that.
  // (Verilator turns off every assertion in the simulation, not only
  // BlackParrot's.)
  initial begin
    $assertoff(0, dut.processor);
    wait (host.b_log.size() > 0);
    $asserton(0, dut.processor);
  end

  // The program's scratch-page I/O, in order (prog.S, step 3)
  io_s exp_w [$], exp_r [$];
  initial begin
    exp_w.push_back('{addr: scratch_lp, sz: 3, value: d0_lp});
    for (int k = 0; k < 8; k++) exp_w.push_back('{addr: scratch_lp + 8 + k, sz: 0, value: 64'(8'ha0 + k)});
    for (int k = 0; k < 4; k++) exp_w.push_back('{addr: scratch_lp + 16 + 2*k, sz: 1, value: 64'(16'hb0b0 + k)});
    exp_w.push_back('{addr: scratch_lp + 24, sz: 2, value: 64'h0000_0000_c0c1_c2c3});
    exp_w.push_back('{addr: scratch_lp + 28, sz: 2, value: 64'h0000_0000_d0d1_d2d3});
    exp_r.push_back('{addr: getchar_lp, sz: 2, value: '0});
    for (int k = 0; k < 8; k++) exp_r.push_back('{addr: scratch_lp + k, sz: 0, value: '0});
    for (int k = 0; k < 8; k += 2) exp_r.push_back('{addr: scratch_lp + k, sz: 1, value: '0});
    for (int k = 0; k < 8; k += 4) exp_r.push_back('{addr: scratch_lp + k, sz: 2, value: '0});
    exp_r.push_back('{addr: scratch_lp + 7, sz: 0, value: '0});
    exp_r.push_back('{addr: scratch_lp + 6, sz: 1, value: '0});
    exp_r.push_back('{addr: scratch_lp + 4, sz: 2, value: '0});
    for (int k = 8; k < 32; k += 8) exp_r.push_back('{addr: scratch_lp + k, sz: 3, value: '0});
  end

  initial begin
    repeat (20) @(posedge clk);
    reset = 1'b0;

    host_tests();
    while (finish == -1) @(posedge clk);
    repeat (100) @(posedge clk);

    if (finish != 0)
      $fatal(1, "bp_axi4_top: finished with %0d: %s", finish
             , (finish == 2) ? "a narrow I/O read came back wrong" : "a doubleword of its lines read back wrong");
    if (out != message_lp)
      $fatal(1, "bp_axi4_top: printed \"%s\", expected \"%s\"", out, message_lp);
    if (putints.size() != 1 || (putints[0] !== getchar_data_lp[31:0]))
      $fatal(1, "bp_axi4_top: %0d putints (first %h), expected one of %h, the word getchar returned"
             , putints.size(), (putints.size() != 0) ? putints[0] : 32'h0, getchar_data_lp[31:0]);
    if (scratch_w.size() != exp_w.size())
      $fatal(1, "m_axi: %0d writes to the scratch page, expected %0d", scratch_w.size(), exp_w.size());
    foreach (exp_w[i])
      if (scratch_w[i].addr !== exp_w[i].addr || scratch_w[i].sz !== exp_w[i].sz || scratch_w[i].value !== exp_w[i].value)
        $fatal(1, "m_axi: scratch write %0d to %h size %0d value %h, expected %h size %0d value %h", i
               , scratch_w[i].addr, scratch_w[i].sz, scratch_w[i].value, exp_w[i].addr, exp_w[i].sz, exp_w[i].value);
    if (dev.r_log.size() != exp_r.size())
      $fatal(1, "m_axi: %0d reads, expected %0d", dev.r_log.size(), exp_r.size());
    foreach (exp_r[i])
      if (dev.r_log[i].addr !== exp_r[i].addr || dev.r_log[i].sz !== exp_r[i].sz)
        $fatal(1, "m_axi: read %0d of %h size %0d, expected %h size %0d", i
               , dev.r_log[i].addr, dev.r_log[i].sz, exp_r[i].addr, exp_r[i].sz);
    if (region_writes == 0 || region_reads < lines_lp)
      $fatal(1, "m01_axi: the program's lines made %0d write and %0d read bursts, expected some writes and at least %0d reads"
             , region_writes, region_reads, lines_lp);
    check_host();

    $display("[PASS] bp_axi4_top: %0d cycles; s_axi %0d write bursts, %0d read beats; m_axi %0d writes, %0d reads; m01_axi %0d write and %0d read bursts (%0d and %0d of the program's lines)"
             , finish_cycle, host.b_log.size(), host.r_log.size(), dev.w_log.size(), dev.r_log.size()
             , mem_writes, mem_reads, region_writes, region_reads);
    $finish;
  end

endmodule
