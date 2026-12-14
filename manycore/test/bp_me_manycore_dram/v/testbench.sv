// bp_me_manycore_dram: BlackParrot's cached-memory path into the manycore's
// DRAM (vcache) address space, with a BedRock master on the BlackParrot side
// and a manycore network model on the link.
//
// BedRock line writes and reads (64 bytes) and 4- and 8-byte writes and reads
// to DRAM must be split into one 32-bit manycore request per word (store-word
// or load), each sent to the vcache and EPA that the manycore DRAM hash
// assigns to (address + dram_offset_i) in pod dram_pod_i, from the tile's own
// coordinates. The network answers in random order; every BedRock response
// must come back in request order with the request header, and reads must
// return the data last written (or what the vcache held).
//
// The test computes the hash itself (ipoly_hashing_p = 0): word offset
// eva[4:2], x subcoord eva[8:5], north/south row eva[9], index eva[30:10].

`include "bp_common_defines.svh"
`include "bsg_manycore_defines.svh"

module testbench
 import bp_common_pkg::*;
 import bsg_manycore_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_unicore_hammerblade_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_bedrock_if_widths(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p)
   );

  `declare_bp_bedrock_if(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p);

  localparam x_cord_width_lp     = 7;
  localparam y_cord_width_lp     = 7;
  localparam pod_x_cord_width_lp = 3;
  localparam pod_y_cord_width_lp = 4;
  localparam addr_width_lp       = 28;
  localparam data_width_lp       = 32;
  localparam num_msgs_lp         = 400;
  localparam beats_per_line_lp   = 512 / bedrock_fill_width_p;

  localparam [x_cord_width_lp-1:0] my_x_lp = 7'h12;
  localparam [y_cord_width_lp-1:0] my_y_lp = 7'h38;
  localparam [pod_x_cord_width_lp-1:0] pod_x_lp = 3'd1;
  localparam [pod_y_cord_width_lp-1:0] pod_y_lp = 4'd2;
  localparam [addr_width_lp-1:0] dram_offset_lp = 28'h040_1240;

  `declare_bsg_manycore_packet_s(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);
  localparam link_sif_width_lp =
    `bsg_manycore_link_sif_width(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);

  initial if (bedrock_block_width_p != 512) $fatal(1, "the test assumes 64-byte lines");

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  bp_bedrock_mem_fwd_header_s fwd_header;
  bp_bedrock_mem_rev_header_s rev_header;
  logic [bedrock_fill_width_p-1:0] fwd_data, rev_data;
  logic fwd_v, fwd_ready_and, rev_v, rev_ready_and;
  logic [link_sif_width_lp-1:0] dut_link_li, dut_link_lo;

  bp_me_manycore_dram
   #(.bp_params_p(bp_params_p)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.pod_x_cord_width_p(pod_x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.pod_y_cord_width_p(pod_y_cord_width_lp)
     ,.data_width_p(data_width_lp)
     ,.addr_width_p(addr_width_lp)
     ,.icache_block_size_in_words_p(4)
     ,.vcache_block_size_in_words_p(8)
     ,.vcache_size_p(2048)
     ,.vcache_sets_p(64)
     ,.num_tiles_x_p(16)
     ,.num_tiles_y_p(8)
     ,.ipoly_hashing_p(0)
     ,.outstanding_words_p(32)
     )
   dut
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.mem_fwd_header_i(fwd_header)
     ,.mem_fwd_data_i(fwd_data)
     ,.mem_fwd_v_i(fwd_v)
     ,.mem_fwd_ready_and_o(fwd_ready_and)

     ,.mem_rev_header_o(rev_header)
     ,.mem_rev_data_o(rev_data)
     ,.mem_rev_v_o(rev_v)
     ,.mem_rev_ready_and_i(rev_ready_and)

     ,.link_sif_i(dut_link_li)
     ,.link_sif_o(dut_link_lo)

     ,.global_x_i(my_x_lp)
     ,.global_y_i(my_y_lp)
     ,.dram_pod_i({pod_x_lp, pod_y_lp})
     ,.dram_offset_i(dram_offset_lp)
     );

  bp_me_nonsynth_bedrock_master
   #(.bp_params_p(bp_params_p))
   master
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.mem_fwd_header_o(fwd_header)
     ,.mem_fwd_data_o(fwd_data)
     ,.mem_fwd_v_o(fwd_v)
     ,.mem_fwd_ready_and_i(fwd_ready_and)

     ,.mem_rev_header_i(rev_header)
     ,.mem_rev_data_i(rev_data)
     ,.mem_rev_v_i(rev_v)
     ,.mem_rev_ready_and_o(rev_ready_and)
     );

  bsg_nonsynth_manycore_node
   #(.addr_width_p(addr_width_lp)
     ,.data_width_p(data_width_lp)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.reorder_p(1)
     )
   net
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.link_sif_i(dut_link_lo)
     ,.link_sif_o(dut_link_li)
     );

  // Where a BlackParrot word address lives in the manycore
  typedef struct packed {
    logic [y_cord_width_lp-1:0] y;
    logic [x_cord_width_lp-1:0] x;
    logic [addr_width_lp-1:0]   epa;
  } npa_s;

  function automatic npa_s hash(logic [paddr_width_p-1:0] paddr);
    automatic logic [31:0] eva = {1'b1, 31'(paddr + dram_offset_lp)};
    automatic npa_s n;
    n.x   = {pod_x_lp, eva[8:5]};
    n.y   = eva[9] ? {4'(pod_y_lp + 1), 3'b000} : {4'(pod_y_lp - 1), 3'b111};
    n.epa = addr_width_lp'({eva[30:10], eva[4:2]});
    return n;
  endfunction

  logic [31:0] model [logic [paddr_width_p-1:0]];
  function automatic logic [31:0] word(logic [paddr_width_p-1:0] a);
    return model.exists(a) ? model[a] : net.init_data(hash(a));
  endfunction

  initial begin
    automatic bp_bedrock_mem_fwd_header_s sent [$], expected_rev_headers [$];
    automatic logic [bedrock_fill_width_p-1:0] expected_rev_data [$], expected_rev_mask [$];
    automatic bsg_manycore_packet_s expected_pkts [$];
    automatic int line_rd = 0, line_wr = 0, small_rd = 0, small_wr = 0;

    repeat (5) @(posedge clk);
    reset = 1'b0;
    repeat (5) @(posedge clk);

    for (int i = 0; i < num_msgs_lp; i++) begin
      automatic bp_bedrock_mem_fwd_header_s h = '0;
      automatic logic [bedrock_fill_width_p-1:0] beats [$];
      automatic bit line = $urandom_range(1);
      automatic bit write = $urandom_range(1);
      automatic int words;
      h.msg_type.fwd = write ? e_bedrock_mem_wr : e_bedrock_mem_rd;
      h.size = line ? e_bedrock_msg_size_64 : ($urandom_range(1) ? e_bedrock_msg_size_8 : e_bedrock_msg_size_4);
      words = (1 << h.size) / 4;
      // 32 lines, so words are written and read many times
      h.addr = paddr_width_p'(40'h00_8000_0000 + 64*$urandom_range(31) + (line ? 0 : (4 << (h.size - 2))*$urandom_range(64/(1 << h.size)-1)));
      h.payload.lce_id  = lce_id_width_p'($urandom());
      h.payload.src_did = did_width_p'($urandom());

      for (int w = 0; w < words; w++) begin
        automatic logic [paddr_width_p-1:0] a = h.addr + 4*w;
        automatic npa_s n = hash(a);
        automatic bsg_manycore_packet_s p = '0;
        p.addr = n.epa;
        p.x_cord = n.x;
        p.y_cord = n.y;
        p.src_x_cord = my_x_lp;
        p.src_y_cord = my_y_lp;
        if (write) begin
          p.op_v2 = e_remote_sw;
          p.payload.data = $urandom();
          model[a] = p.payload.data;
        end else begin
          p.op_v2 = e_remote_load;
        end
        expected_pkts.push_back(p);
      end

      if (write) begin
        automatic logic [511:0] d = '0;
        for (int w = 0; w < words; w++) d[32*w+:32] = expected_pkts[expected_pkts.size()-words+w].payload.data;
        if (line)
          for (int b = 0; b < beats_per_line_lp; b++) beats.push_back(d[b*bedrock_fill_width_p+:bedrock_fill_width_p]);
        else
          beats.push_back(master.fill(bedrock_fill_width_p'(d), h.size));
        expected_rev_headers.push_back(h);
        expected_rev_data.push_back('0);
        expected_rev_mask.push_back('0);
        line_wr += line;
        small_wr += !line;
      end else begin
        automatic logic [511:0] d = '0;
        for (int w = 0; w < words; w++) d[32*w+:32] = word(h.addr + 4*w);
        if (line) begin
          for (int b = 0; b < beats_per_line_lp; b++) begin
            expected_rev_headers.push_back(h);
            expected_rev_data.push_back(d[b*bedrock_fill_width_p+:bedrock_fill_width_p]);
            expected_rev_mask.push_back('1);
          end
        end else begin
          expected_rev_headers.push_back(h);
          expected_rev_data.push_back(bedrock_fill_width_p'(d));
          expected_rev_mask.push_back(bedrock_fill_width_p'((1 << (8 << h.size)) - 1));
        end
        line_rd += line;
        small_rd += !line;
      end
      master.send(h, beats);
      sent.push_back(h);
      // Vary the load: now and then let everything drain
      if ($urandom_range(7) == 0) master.wait_beats(expected_rev_headers.size());
    end
    master.wait_beats(expected_rev_headers.size());
    repeat (50) @(posedge clk);

    if (net.req_log.size() != expected_pkts.size())
      $fatal(1, "%0d words of BedRock traffic became %0d packets", expected_pkts.size(), net.req_log.size());
    foreach (expected_pkts[i]) begin
      automatic bsg_manycore_packet_s exp = expected_pkts[i];
      // reg_id is the transaction id the module picks
      if (net.req_log[i].reg_id >= 32)
        $fatal(1, "packet %0d: reg_id %0d is not a transaction id", i, net.req_log[i].reg_id);
      exp.reg_id = net.req_log[i].reg_id;
      if (net.req_log[i] !== exp)
        $fatal(1, "packet %0d is %h, expected %h", i, net.req_log[i], exp);
    end
    if (master.rev_header_log.size() != expected_rev_headers.size())
      $fatal(1, "%0d response beats, expected %0d", master.rev_header_log.size(), expected_rev_headers.size());
    foreach (expected_rev_headers[i]) begin
      if (master.rev_header_log[i] !== expected_rev_headers[i])
        $fatal(1, "response beat %0d has header %h, expected %h", i, master.rev_header_log[i], expected_rev_headers[i]);
      if ((master.rev_data_log[i] & expected_rev_mask[i]) !== expected_rev_data[i])
        $fatal(1, "response beat %0d to %h has data %h, expected %h (mask %h)", i, expected_rev_headers[i]
               , master.rev_data_log[i], expected_rev_data[i], expected_rev_mask[i]);
    end

    $display("[PASS] bp_me_manycore_dram: %0d line writes, %0d line reads, %0d small writes, %0d small reads (%0d packets)"
             , line_wr, line_rd, small_wr, small_rd, expected_pkts.size());
    $finish;
  end

  initial begin
    #20us;
    $fatal(1, "timed out");
  end

endmodule
