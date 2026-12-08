// bp_axil_master: a BedRock requester drives mem_fwd and an AXI4-Lite memory
// sits on the master's AXI side. Random byte, halfword, word and doubleword
// writes and reads (several outstanding, random backpressure everywhere) must
// reach the AXI address of their BedRock address, writes must change exactly
// their bytes (strobes), reads must return the addressed bytes at the LSB of
// mem_rev data, and every response must carry its request's header.

`include "bp_common_defines.svh"
`include "bp_me_defines.svh"

module testbench
 import bp_common_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_default_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_bedrock_if_widths(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p)
   );

  `declare_bp_bedrock_if(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p);

  localparam addr_width_lp = 32;
  localparam data_width_lp = 64;
  localparam strb_width_lp = data_width_lp/8;
  localparam num_words_lp  = 32;
  localparam num_msgs_lp   = 2000;

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  initial begin
    #5_000_000;
    $fatal(1, "timed out");
  end

  logic [addr_width_lp-1:0] awaddr, araddr;
  logic [2:0] awprot, arprot;
  logic awvalid, awready, wvalid, wready, bvalid, bready;
  logic arvalid, arready, rvalid, rready;
  logic [data_width_lp-1:0] wdata, rdata;
  logic [strb_width_lp-1:0] wstrb;
  logic [1:0] bresp, rresp;

  logic [mem_fwd_header_width_lp-1:0] mem_fwd_header;
  logic [bedrock_fill_width_p-1:0] mem_fwd_data;
  logic mem_fwd_v, mem_fwd_ready_and;
  logic [mem_rev_header_width_lp-1:0] mem_rev_header;
  logic [bedrock_fill_width_p-1:0] mem_rev_data;
  logic mem_rev_v, mem_rev_ready_and;

  bp_axil_master
   #(.bp_params_p(bp_params_p)
     ,.axil_data_width_p(data_width_lp)
     ,.axil_addr_width_p(addr_width_lp)
     )
   dut
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.mem_fwd_header_i(mem_fwd_header)
     ,.mem_fwd_data_i(mem_fwd_data)
     ,.mem_fwd_v_i(mem_fwd_v)
     ,.mem_fwd_ready_and_o(mem_fwd_ready_and)

     ,.mem_rev_header_o(mem_rev_header)
     ,.mem_rev_data_o(mem_rev_data)
     ,.mem_rev_v_o(mem_rev_v)
     ,.mem_rev_ready_and_i(mem_rev_ready_and)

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

  bp_nonsynth_bedrock_master
   #(.bp_params_p(bp_params_p))
   master
    (.clk_i(clk), .reset_i(reset)
     ,.mem_fwd_header_o(mem_fwd_header), .mem_fwd_data_o(mem_fwd_data)
     ,.mem_fwd_v_o(mem_fwd_v), .mem_fwd_ready_and_i(mem_fwd_ready_and)
     ,.mem_rev_header_i(mem_rev_header), .mem_rev_data_i(mem_rev_data)
     ,.mem_rev_v_i(mem_rev_v), .mem_rev_ready_and_o(mem_rev_ready_and)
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

  // Byte-level model of the AXI memory
  logic [7:0] model [logic [addr_width_lp-1:0]];

  function automatic logic [7:0] expected_byte(logic [addr_width_lp-1:0] a);
    logic [data_width_lp-1:0] w = mem.init_data(mem.word(a));
    return model.exists(a) ? model[a] : w[8*(a % strb_width_lp)+:8];
  endfunction

  function automatic logic [bedrock_fill_width_p-1:0] rand_fill();
    logic [bedrock_fill_width_p-1:0] r;
    for (int i = 0; i < bedrock_fill_width_p; i += 32) r[i+:32] = $urandom();
    return r;
  endfunction

  bp_bedrock_mem_fwd_header_s  sent_header [$];
  logic [data_width_lp-1:0]    exp_rdata [$];
  logic [addr_width_lp-1:0]    exp_waddr [$], exp_raddr [$];

  logic [addr_width_lp-1:0] words [num_words_lp];

  int rd;

  initial begin
    words[0] = '0;
    words[1] = {addr_width_lp{1'b1}} << 3;
    for (int i = 2; i < num_words_lp; i++)
      words[i] = {$urandom()} & ~(addr_width_lp'(strb_width_lp-1));

    repeat (5) @(posedge clk);
    reset = 1'b0;

    for (int i = 0; i < num_msgs_lp; i++) begin
      automatic bp_bedrock_mem_fwd_header_s h;
      automatic logic [bedrock_fill_width_p-1:0] d = rand_fill();
      automatic int lg = $urandom_range(3);
      automatic logic [addr_width_lp-1:0] a =
        words[$urandom_range(num_words_lp-1)] + ($urandom_range(strb_width_lp-1) & ~((1 << lg) - 1));
      h = rand_fill();
      h.msg_type = '0;
      h.msg_type.fwd = $urandom_range(1) ? e_bedrock_mem_wr : e_bedrock_mem_rd;
      h.subop = e_bedrock_store;
      h.addr = a;
      h.size = bp_bedrock_msg_size_e'(lg);
      if (h.msg_type.fwd == e_bedrock_mem_wr) begin
        // BedRock data starts at the LSB, replicated across the bus
        for (int b = (1 << lg); b < bedrock_fill_width_p/8; b++) d[8*b+:8] = d[8*(b % (1 << lg))+:8];
        for (int b = 0; b < (1 << lg); b++) model[a+b] = d[8*b+:8];
        exp_waddr.push_back(a);
      end else begin
        automatic logic [data_width_lp-1:0] r = 'x;
        for (int b = 0; b < (1 << lg); b++) r[8*b+:8] = expected_byte(a+b);
        exp_rdata.push_back(r);
        exp_raddr.push_back(a);
      end
      sent_header.push_back(h);
      master.post(h, d);
    end
    master.wait_idle();

    // The AXI side answers in order, so mem_rev does too
    foreach (sent_header[i]) begin
      automatic bp_bedrock_mem_rev_header_s rh = master.rev_header_log[i];
      if (rh !== sent_header[i])
        $fatal(1, "response %0d header %p, expected %p", i, rh, sent_header[i]);
    end
    rd = 0;
    for (int i = 0; i < sent_header.size(); i++)
      if (sent_header[i].msg_type.fwd == e_bedrock_mem_rd) begin
        automatic int n = 1 << sent_header[i].size;
        for (int b = 0; b < n; b++)
          if (master.rev_data_log[i][8*b+:8] !== exp_rdata[rd][8*b+:8])
            $fatal(1, "read %0d of %h size %0d returned %h, expected %h", i, sent_header[i].addr, n
                   , master.rev_data_log[i][0+:data_width_lp], exp_rdata[rd]);
        rd++;
      end

    if (mem.w_addr_log.size() != exp_waddr.size() || mem.r_addr_log.size() != exp_raddr.size())
      $fatal(1, "%0d AXI writes and %0d reads, expected %0d and %0d"
             , mem.w_addr_log.size(), mem.r_addr_log.size(), exp_waddr.size(), exp_raddr.size());
    foreach (exp_waddr[i])
      if (mem.w_addr_log[i] !== exp_waddr[i])
        $fatal(1, "AXI write %0d to %h, expected %h", i, mem.w_addr_log[i], exp_waddr[i]);
    foreach (exp_raddr[i])
      if (mem.word(mem.r_addr_log[i]) !== mem.word(exp_raddr[i]))
        $fatal(1, "AXI read %0d from %h, expected %h", i, mem.r_addr_log[i], exp_raddr[i]);

    // Final memory contents, byte by byte
    foreach (words[i])
      for (int b = 0; b < strb_width_lp; b++) begin
        automatic logic [data_width_lp-1:0] w = mem.load(words[i]);
        automatic logic [7:0] got = w[8*b+:8];
        if (got !== expected_byte(words[i]+b))
          $fatal(1, "memory byte %h is %h, expected %h", words[i]+b, got, expected_byte(words[i]+b));
      end

    $display("[PASS] bp_axil_master: %0d writes and %0d reads of 1-8 bytes over AXI-lite"
             , exp_waddr.size(), exp_raddr.size());
    $finish;
  end

endmodule
