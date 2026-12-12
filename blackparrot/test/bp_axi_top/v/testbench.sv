// bp_axi_top and bp_axil_top (e_bp_default_cfg) each run prog.S to its end,
// side by side in one simulation, wired the way zynq-parrot wires them.
//
// bp_axi_top (unicore with its 2-slice L2): an AXI4-Lite master BFM on
// s_axil writes the program to DRAM addresses (it is allocated in the L2 and
// stays there), reads it back, sets the I$/D$ modes and npc and unfreezes
// the core. m_axil goes to a host device model (putchar, putint, finish,
// getchar); m_axi to bsg_nonsynth_axi_mem.
// bp_axil_top (unicore_lite: write-back L1s, no L2, boot_pc_p = DRAM base):
// its two AXI4-Lite ports merge in bsg_axil_mux and split in bsg_axil_demux
// to the same device model and an AXI4-Lite memory preloaded with the
// program. The AXI4-Lite BFMs and models add random delays.
//
// Tests:
//  - each top boots and runs the program: prints "BlackParrot\n", writes the
//    word getchar returned to putint, finishes with 0 (every doubleword of
//    its 16 lines read back right)
//  - each top's I/O: only putchar/putint/finish writes, one getchar read
//  - bp_axi_top s_axil: posted 32-bit writes to DRAM, read back
//  - bp_axi_top m_axi: every burst is one aligned 64-byte INCR line of
//    L2-fill-width beats, wlast on the last only, all strobes; every
//    written doubleword is the one the program or loader stored there; some
//    of the program's lines are written back
//  - bp_axil_top: memory writes only to the program's 16 lines, which end
//    holding what the program stored
//
// Does not test:
//  - other configs or port widths; axi_core_clk_async_p or separate clocks
//  - error responses: every memory and device model answers OKAY
//  - m_axi stalls or latency, or more than one burst in flight each way
//    (the memory model takes one at a time and is always ready)
//  - m_axi IDs, cache, prot, lock, qos (bp_axi_top leaves awqos, arqos and
//    wid undriven); partial m_axi strobes
//  - fetching code over m_axi (the program never leaves the L2)
//  - L1 uncached modes, AMOs, LR/SC; interrupts (bp_axil_top's irq inputs
//    are tied 0)
//  - AXI4-Lite byte lanes other than 0, halfword or doubleword I/O; s_axil
//    partial strobes, reads and writes in flight together, host accesses
//    other than DRAM and four config registers
//  - bp_axil_top's default boot_pc_p (the bootrom); reset while running
//  - any assertion in the simulation until bp_axi_top's first s_axil write
//    response: Verilator's $assertoff ignores its scope argument

`include "bp_common_defines.svh"
`include "bp_me_defines.svh"

module testbench
 import bp_common_pkg::*;
 import bp_be_pkg::*;
 import bp_me_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_default_cfg
   `declare_bp_proc_params(bp_params_p)
   );

  `include "prog.svh"

  // The program's addresses (prog.S)
  localparam logic [31:0] dram_base_lp = 32'h8000_0000;
  localparam logic [31:0] getchar_lp   = 32'h0010_0000;
  localparam logic [31:0] region_lp    = 32'h8010_0200;
  localparam logic [31:0] stride_lp    = 32'h4000;
  localparam lines_lp                  = 16;
  localparam logic [63:0] magic_lp     = 64'h5a5a_a5a5;
  localparam string       message_lp   = "BlackParrot\n";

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
    $display("bp_axi_top: printed \"%s\", finish %0d; s_axil %0d writes, %0d reads answered; m_axi %0d write, %0d read bursts"
             , a_dev_ctx.out, a_dev_ctx.finish, a_host.bresp_log.size(), a_host.rdata_log.size(), axi_writes, axi_reads);
    $display("bp_axil_top: printed \"%s\", finish %0d; memory %0d writes, %0d reads"
             , b_dev_ctx.out, b_dev_ctx.finish, b_dram.w_addr_log.size(), b_dram.r_addr_log.size());
    $fatal(1, "timed out after %0d cycles", timeout_cycles_lp);
  end

  `define AXIL_WIRES(w, aw, dw) \
    logic [aw-1:0] w``_awaddr, w``_araddr; \
    logic [2:0] w``_awprot, w``_arprot; \
    logic w``_awvalid, w``_awready, w``_wvalid, w``_wready, w``_bvalid, w``_bready; \
    logic w``_arvalid, w``_arready, w``_rvalid, w``_rready; \
    logic [dw-1:0] w``_wdata, w``_rdata; \
    logic [dw/8-1:0] w``_wstrb; \
    logic [1:0] w``_bresp, w``_rresp;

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

  `define AXIL_PORT(port, w) `AXIL_CONNECT(port``_axil_, , , w)

  //==========================================================================
  // bp_axi_top
  //==========================================================================
  localparam a_axil_aw_lp = 32, a_axil_dw_lp = 32;
  // bp_axi_top passes L2 fill beats straight to bsg_cache_to_axi, so its
  // AXI data width must be the L2 fill width
  localparam axi_aw_lp = 32, axi_dw_lp = l2_fill_width_p, axi_id_lp = 6;

  `AXIL_WIRES(a_host, a_axil_aw_lp, a_axil_dw_lp)   // host -> s_axil
  `AXIL_WIRES(a_io, a_axil_aw_lp, a_axil_dw_lp)     // m_axil -> host device

  logic [axi_aw_lp-1:0] axi_awaddr, axi_araddr;
  logic [axi_id_lp-1:0] axi_awid, axi_wid, axi_bid, axi_arid, axi_rid;
  logic [7:0] axi_awlen, axi_arlen;
  logic [2:0] axi_awsize, axi_arsize, axi_awprot, axi_arprot;
  logic [1:0] axi_awburst, axi_arburst, axi_bresp, axi_rresp;
  logic [3:0] axi_awcache, axi_arcache, axi_awqos, axi_arqos;
  logic axi_awlock, axi_arlock;
  logic axi_awvalid, axi_awready, axi_wvalid, axi_wready, axi_wlast, axi_bvalid, axi_bready;
  logic axi_arvalid, axi_arready, axi_rvalid, axi_rready, axi_rlast;
  logic [axi_dw_lp-1:0] axi_wdata, axi_rdata;
  logic [axi_dw_lp/8-1:0] axi_wstrb;

  bp_axi_top
   #(.bp_params_p(bp_params_p)
     ,.m_axil_addr_width_p(a_axil_aw_lp), .m_axil_data_width_p(a_axil_dw_lp)
     ,.s_axil_addr_width_p(a_axil_aw_lp), .s_axil_data_width_p(a_axil_dw_lp)
     ,.axi_addr_width_p(axi_aw_lp), .axi_data_width_p(axi_dw_lp), .axi_id_width_p(axi_id_lp)
     )
   axi_top
    (.axi_clk_i(clk), .core_clk_i(clk), .rt_clk_i(rt_clk), .async_reset_i(reset)
     ,`AXIL_CONNECT(m_axil_, _o, _i, a_io)
     ,`AXIL_CONNECT(s_axil_, _i, _o, a_host)
     ,.m_axi_awaddr_o(axi_awaddr), .m_axi_awvalid_o(axi_awvalid), .m_axi_awready_i(axi_awready)
     ,.m_axi_awid_o(axi_awid), .m_axi_awlock_o(axi_awlock), .m_axi_awcache_o(axi_awcache)
     ,.m_axi_awprot_o(axi_awprot), .m_axi_awlen_o(axi_awlen), .m_axi_awsize_o(axi_awsize)
     ,.m_axi_awburst_o(axi_awburst), .m_axi_awqos_o(axi_awqos)
     ,.m_axi_wdata_o(axi_wdata), .m_axi_wvalid_o(axi_wvalid), .m_axi_wready_i(axi_wready)
     ,.m_axi_wid_o(axi_wid), .m_axi_wlast_o(axi_wlast), .m_axi_wstrb_o(axi_wstrb)
     ,.m_axi_bvalid_i(axi_bvalid), .m_axi_bready_o(axi_bready), .m_axi_bid_i(axi_bid), .m_axi_bresp_i(axi_bresp)
     ,.m_axi_araddr_o(axi_araddr), .m_axi_arvalid_o(axi_arvalid), .m_axi_arready_i(axi_arready)
     ,.m_axi_arid_o(axi_arid), .m_axi_arlock_o(axi_arlock), .m_axi_arcache_o(axi_arcache)
     ,.m_axi_arprot_o(axi_arprot), .m_axi_arlen_o(axi_arlen), .m_axi_arsize_o(axi_arsize)
     ,.m_axi_arburst_o(axi_arburst), .m_axi_arqos_o(axi_arqos)
     ,.m_axi_rdata_i(axi_rdata), .m_axi_rvalid_i(axi_rvalid), .m_axi_rready_o(axi_rready)
     ,.m_axi_rid_i(axi_rid), .m_axi_rlast_i(axi_rlast), .m_axi_rresp_i(axi_rresp)
     );

  bsg_nonsynth_axil_master
   #(.addr_width_p(a_axil_aw_lp), .data_width_p(a_axil_dw_lp))
   a_host
    (.clk_i(clk), .reset_i(reset), `AXIL_CONNECT(, _o, _i, a_host));

  bsg_nonsynth_axil_mem
   #(.addr_width_p(a_axil_aw_lp), .data_width_p(a_axil_dw_lp))
   a_dev
    (.clk_i(clk), .reset_i(reset), `AXIL_CONNECT(, _i, _o, a_io));

  // 2 MiB from the DRAM base (the memory indexes by the low address bits)
  localparam axi_mem_els_lp = (1 << 21) / (axi_dw_lp/8);
  bsg_nonsynth_axi_mem
   #(.axi_id_width_p(axi_id_lp), .axi_addr_width_p(axi_aw_lp), .axi_data_width_p(axi_dw_lp)
     ,.axi_len_width_p(8), .mem_els_p(axi_mem_els_lp)
     )
   a_dram
    (.clk_i(clk), .reset_i(reset)
     ,.axi_awid_i(axi_awid), .axi_awaddr_i(axi_awaddr), .axi_awlen_i(axi_awlen), .axi_awburst_i(axi_awburst)
     ,.axi_awvalid_i(axi_awvalid), .axi_awready_o(axi_awready)
     ,.axi_wdata_i(axi_wdata), .axi_wstrb_i(axi_wstrb), .axi_wlast_i(axi_wlast)
     ,.axi_wvalid_i(axi_wvalid), .axi_wready_o(axi_wready)
     ,.axi_bid_o(axi_bid), .axi_bresp_o(axi_bresp), .axi_bvalid_o(axi_bvalid), .axi_bready_i(axi_bready)
     ,.axi_arid_i(axi_arid), .axi_araddr_i(axi_araddr), .axi_arlen_i(axi_arlen), .axi_arburst_i(axi_arburst)
     ,.axi_arvalid_i(axi_arvalid), .axi_arready_o(axi_arready)
     ,.axi_rid_o(axi_rid), .axi_rdata_o(axi_rdata), .axi_rresp_o(axi_rresp), .axi_rlast_o(axi_rlast)
     ,.axi_rvalid_o(axi_rvalid), .axi_rready_i(axi_rready)
     );

  //==========================================================================
  // bp_axil_top: ports 0 and 1 -> bsg_axil_mux -> bsg_axil_demux -> host
  // device (below the DRAM base) and memory
  //==========================================================================
  localparam b_axil_aw_lp = 32, b_axil_dw_lp = 64;

  `AXIL_WIRES(b0, b_axil_aw_lp, b_axil_dw_lp)
  `AXIL_WIRES(b1, b_axil_aw_lp, b_axil_dw_lp)
  `AXIL_WIRES(bm, b_axil_aw_lp, b_axil_dw_lp)
  `AXIL_WIRES(b_io, b_axil_aw_lp, b_axil_dw_lp)
  `AXIL_WIRES(b_mem, b_axil_aw_lp, b_axil_dw_lp)

  // Its two ports as packed pairs
  `define PAIR(s) {b1_``s, b0_``s}
  bp_axil_top
   #(.bp_params_p(bp_params_p), .boot_pc_p(dram_base_lp)
     ,.axil_addr_width_p(b_axil_aw_lp), .axil_data_width_p(b_axil_dw_lp)
     )
   axil_top
    (.clk_i(clk), .reset_i(reset)
     ,.m_axil_awaddr_o(`PAIR(awaddr)), .m_axil_awprot_o(`PAIR(awprot))
     ,.m_axil_awvalid_o(`PAIR(awvalid)), .m_axil_awready_i(`PAIR(awready))
     ,.m_axil_wdata_o(`PAIR(wdata)), .m_axil_wstrb_o(`PAIR(wstrb))
     ,.m_axil_wvalid_o(`PAIR(wvalid)), .m_axil_wready_i(`PAIR(wready))
     ,.m_axil_bresp_i(`PAIR(bresp)), .m_axil_bvalid_i(`PAIR(bvalid)), .m_axil_bready_o(`PAIR(bready))
     ,.m_axil_araddr_o(`PAIR(araddr)), .m_axil_arprot_o(`PAIR(arprot))
     ,.m_axil_arvalid_o(`PAIR(arvalid)), .m_axil_arready_i(`PAIR(arready))
     ,.m_axil_rdata_i(`PAIR(rdata)), .m_axil_rresp_i(`PAIR(rresp))
     ,.m_axil_rvalid_i(`PAIR(rvalid)), .m_axil_rready_o(`PAIR(rready))
     ,.debug_irq_i(1'b0), .timer_irq_i(1'b0), .software_irq_i(1'b0)
     ,.m_external_irq_i(1'b0), .s_external_irq_i(1'b0)
     );

  bsg_axil_mux
   #(.addr_width_p(b_axil_aw_lp), .data_width_p(b_axil_dw_lp))
   b_mux
    (.clk_i(clk), .reset_i(reset), `AXIL_PORT(s00, b0), `AXIL_PORT(s01, b1), `AXIL_PORT(m00, bm));

  bsg_axil_demux
   #(.addr_width_p(b_axil_aw_lp), .data_width_p(b_axil_dw_lp), .split_addr_p(dram_base_lp))
   b_demux
    (.clk_i(clk), .reset_i(reset), `AXIL_PORT(s00, bm), `AXIL_PORT(m00, b_io), `AXIL_PORT(m01, b_mem));

  bsg_nonsynth_axil_mem
   #(.addr_width_p(b_axil_aw_lp), .data_width_p(b_axil_dw_lp))
   b_dev
    (.clk_i(clk), .reset_i(reset), `AXIL_CONNECT(, _i, _o, b_io));

  bsg_nonsynth_axil_mem
   #(.addr_width_p(b_axil_aw_lp), .data_width_p(b_axil_dw_lp))
   b_dram
    (.clk_i(clk), .reset_i(reset), `AXIL_CONNECT(, _i, _o, b_mem));

  //==========================================================================
  // What memory must hold: the program, and the program's lines
  //==========================================================================
  function automatic bit in_region(logic [31:0] a);
    automatic logic [31:0] off = a - region_lp;
    return (a >= region_lp) && (off / stride_lp < lines_lp) && (off % stride_lp < 64);
  endfunction

  function automatic bit in_prog(logic [31:0] a);
    return (a >= dram_base_lp) && (a < dram_base_lp + 4*prog_words_lp);
  endfunction

  // The doubleword at an 8-byte aligned address, once the program and
  // loader have written it; checked: whether it is one of theirs
  function automatic bit expected_dword(logic [31:0] a, output logic [63:0] d);
    if (in_region(a)) begin
      d = 64'(a) ^ magic_lp;
      return 1'b1;
    end
    if (in_prog(a)) begin
      automatic int i = (a - dram_base_lp) / 4;
      d = {(i+1 < prog_words_lp) ? prog_lp[i+1] : 32'h0, prog_lp[i]};
      return 1'b1;
    end
    return 1'b0;
  endfunction

  //==========================================================================
  // m_axi: every burst a whole line; every write the data that belongs there
  //==========================================================================
  localparam axi_bytes_lp = axi_dw_lp/8;
  localparam axi_beats_lp = l2_block_width_p/axi_dw_lp;
  logic [31:0] aw_q [$];
  int aw_beat = 0, axi_writes = 0, axi_reads = 0, region_writes = 0, region_reads = 0;
  `define CHECK_BURST(what, addr, len, size, burst) \
    if (len !== 8'(axi_beats_lp-1) || size !== 3'($clog2(axi_bytes_lp)) || burst !== 2'b01 \
        || addr % (l2_block_width_p/8) != 0 || addr - dram_base_lp >= axi_bytes_lp*axi_mem_els_lp) \
      $fatal(1, "m_axi: %s burst at %h len %0d size %0d burst %b, expected an aligned INCR line of %0d x %0d bytes in the memory" \
             , what, addr, len, size, burst, axi_beats_lp, axi_bytes_lp);
  always @(posedge clk)
    if (!reset) begin
      if (axi_awvalid & axi_awready) begin
        `CHECK_BURST("write", axi_awaddr, axi_awlen, axi_awsize, axi_awburst)
        aw_q.push_back(axi_awaddr);
        axi_writes++;
        region_writes += in_region(axi_awaddr);
      end
      if (axi_wvalid & axi_wready) begin
        automatic logic [31:0] a;
        if (aw_q.size() == 0) $fatal(1, "m_axi: write data before its address");
        a = aw_q[0] + axi_bytes_lp*aw_beat;
        if (axi_wstrb !== '1) $fatal(1, "m_axi: write to %h strobes %b", a, axi_wstrb);
        if (axi_wlast !== (aw_beat == axi_beats_lp-1)) $fatal(1, "m_axi: wlast %b on beat %0d", axi_wlast, aw_beat);
        for (int d = 0; d < axi_bytes_lp/8; d++) begin
          automatic logic [63:0] exp;
          if (!expected_dword(a + 8*d, exp))
            $fatal(1, "m_axi: write to %h, which neither the program nor the loader wrote", a + 8*d);
          if (axi_wdata[64*d+:64] !== exp)
            $fatal(1, "m_axi: write to %h data %h, expected %h", a + 8*d, axi_wdata[64*d+:64], exp);
        end
        if (++aw_beat == axi_beats_lp) begin
          aw_beat = 0;
          void'(aw_q.pop_front());
        end
      end
      if (axi_arvalid & axi_arready) begin
        `CHECK_BURST("read", axi_araddr, axi_arlen, axi_arsize, axi_arburst)
        axi_reads++;
        region_reads += in_region(axi_araddr);
      end
    end

  //==========================================================================
  // Host device: putchar, putint, finish (and getchar, read by the program)
  //==========================================================================
  `include "host.svh"

  //==========================================================================
  // bp_axi_top's boot through its host port
  //==========================================================================
  // The config registers of core 0, through BlackParrot's I/O
  function automatic logic [31:0] cfg_addr(logic [dev_addr_width_gp-1:0] r);
    return 32'(cfg_base_addr_gp) + 32'(r);
  endfunction

  task automatic host_write(logic [31:0] a, logic [31:0] d);
    logic [1:0] resp;
    a_host.write(a, d, '1, resp);
    if (resp !== 2'b00) $fatal(1, "bp_axi_top: s_axil write of %h to %h responded %b", d, a, resp);
  endtask

  task automatic boot_axi_top();
    automatic int r0;
    // Its logic leaves reset a few edges after async_reset_i drops
    // (bsg_sync_sync), and a request it accepts before then is lost
    repeat (10) @(posedge clk);
    for (int i = 0; i < prog_words_lp; i++) a_host.post_write(dram_base_lp + 4*i, prog_lp[i], '1);
    a_host.wait_idle();
    r0 = a_host.rdata_log.size();
    for (int i = 0; i < prog_words_lp; i++) a_host.post_read(dram_base_lp + 4*i);
    a_host.wait_idle();
    for (int i = 0; i < prog_words_lp; i++)
      if (a_host.rdata_log[r0+i] !== prog_lp[i])
        $fatal(1, "bp_axi_top: program word %0d read back through s_axil as %h, expected %h", i
               , a_host.rdata_log[r0+i], prog_lp[i]);
    host_write(cfg_addr(cfg_reg_icache_mode_gp), e_lce_mode_normal);
    host_write(cfg_addr(cfg_reg_dcache_mode_gp), e_lce_mode_normal);
    host_write(cfg_addr(cfg_reg_npc_gp), dram_base_lp);
    host_write(cfg_addr(cfg_reg_freeze_gp), e_core_status_run);
    foreach (a_host.bresp_log[i]) if (a_host.bresp_log[i] !== 2'b00) $fatal(1, "bp_axi_top: s_axil write %0d responded %b", i, a_host.bresp_log[i]);
    foreach (a_host.rresp_log[i]) if (a_host.rresp_log[i] !== 2'b00) $fatal(1, "bp_axi_top: s_axil read %0d responded %b", i, a_host.rresp_log[i]);
  endtask

  // BlackParrot's assertions only mean something once it is set up:
  //  - it synchronizes async_reset_i (bsg_sync_sync), so its logic sees reset
  //    only a few edges in, with random state until then;
  //  - its L2 then sweeps its tags (TAGST), and bsg_cache checks the lock
  //    bits of a TAGST too, though it doesn't read them: random memory
  //    contents can show a set with every way locked.
  // The host's first write response comes only after both. (Verilator turns
  // off every assertion in the simulation, not only BlackParrot's.)
  initial begin
    $assertoff(0, axi_top.processor);
    wait (a_host.bresp_log.size() > 0);
    $asserton(0, axi_top.processor);
  end

  initial begin
    // bp_axil_top's memory holds the program from the start
    for (int i = 0; i < prog_words_lp; i += 2)
      b_dram.mem[dram_base_lp + 4*i] = {(i+1 < prog_words_lp) ? prog_lp[i+1] : 32'h0, prog_lp[i]};

    repeat (20) @(posedge clk);
    reset = 1'b0;

    fork
      begin
        boot_axi_top();
        `WAIT_FINISH(a_dev_ctx);
      end
      `WAIT_FINISH(b_dev_ctx);
    join
    repeat (100) @(posedge clk);

    `CHECK_DEVICE(a_dev_ctx, a_dev, "bp_axi_top", a_dev.init_data(getchar_lp))
    `CHECK_DEVICE(b_dev_ctx, b_dev, "bp_axil_top", 32'(b_dev.init_data(getchar_lp)))
    if (region_writes == 0 || region_reads < lines_lp)
      $fatal(1, "bp_axi_top: the program's lines made %0d writes and %0d reads on m_axi, expected some writes and at least %0d reads"
             , region_writes, region_reads, lines_lp);
    foreach (b_dram.w_addr_log[i])
      begin
        automatic logic [31:0] a = b_dram.w_addr_log[i];
        if (!in_region(a))
          $fatal(1, "bp_axil_top: write to %h, which the program doesn't write", a);
      end
    foreach (b_dram.w_addr_log[i])
      if (in_region(b_dram.w_addr_log[i]) && b_dram.load(b_dram.w_addr_log[i]) !== (64'(b_dram.w_addr_log[i] & ~32'h7) ^ magic_lp))
        $fatal(1, "bp_axil_top: memory at %h is %h", b_dram.w_addr_log[i], b_dram.load(b_dram.w_addr_log[i]));

    $display("[PASS] bp_axi_top: %0d cycles; m_axi %0d write and %0d read bursts (%0d and %0d of the program's lines)"
             , a_dev_ctx.finish_cycle, axi_writes, axi_reads, region_writes, region_reads);
    $display("[PASS] bp_axil_top: %0d cycles; %0d memory writes, %0d reads", b_dev_ctx.finish_cycle
             , b_dram.w_addr_log.size(), b_dram.r_addr_log.size());
    $finish;
  end

endmodule
