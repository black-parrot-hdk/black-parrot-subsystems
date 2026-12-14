// bp_me_manycore_bridge: the BedRock CSR block of the manycore BlackParrot
// tile (DRAM offset, DRAM pod, own and host coordinates, and a scratchpad).
//
// Random BedRock writes (8-byte and 4-byte) to the four registers must show
// on their outputs, truncated to the output widths, and reads must return
// them (replicated across the bus for a 4-byte read). Scratchpad words must
// read back what was written. Every response must echo its request header.
// Random delays on the request channel.
//
// The scratchpad only answers at exactly 0x1000: bp_me_manycore_bridge.sv
// gives bp_me_bedrock_register the single address 20'h0_1000 rather than a
// 0x1??? match, so every other word of the documented 0x1000-0x1fff window
// is a "Command to non-existent register". By default only word 0 is used;
// +scratchpad_all exercises the whole window.
//
// Scratchpad read data is only valid in the cycle after the read: the
// bsg_mem_1rw_sync has latch_last_read_p = 0, but bp_me_bedrock_register
// keeps offering its response until BlackParrot takes it. So the response
// channel here has no backpressure (+rev_backpressure adds it back).

`include "bp_common_defines.svh"

module testbench
 import bp_common_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_unicore_hammerblade_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_bedrock_if_widths(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p)
   );

  `declare_bp_bedrock_if(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p);

  localparam x_cord_width_lp     = 7;
  localparam y_cord_width_lp     = 7;
  localparam pod_x_cord_width_lp = 3;
  localparam pod_y_cord_width_lp = 4;
  localparam data_width_lp       = 32;
  localparam addr_width_lp       = 28;
  localparam scratchpad_els_lp   = 1024;
  localparam num_ops_lp          = 1000;

  localparam [paddr_width_p-1:0] base_lp = 'h40_0000;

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

  logic [pod_x_cord_width_lp+pod_y_cord_width_lp-1:0] dram_pod;
  logic [addr_width_lp-1:0] dram_offset;
  logic [x_cord_width_lp+y_cord_width_lp-1:0] my_cord, host_cord;

  bp_me_manycore_bridge
   #(.bp_params_p(bp_params_p)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.pod_x_cord_width_p(pod_x_cord_width_lp)
     ,.pod_y_cord_width_p(pod_y_cord_width_lp)
     ,.data_width_p(data_width_lp)
     ,.addr_width_p(addr_width_lp)
     ,.scratchpad_els_p(scratchpad_els_lp)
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

     ,.dram_pod_o(dram_pod)
     ,.dram_offset_o(dram_offset)
     ,.my_cord_o(my_cord)
     ,.host_cord_o(host_cord)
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

  // Register values as the test expects them: {dram_offset, dram_pod, my_cord, host_cord}
  localparam int reg_width_lp [4] = '{data_width_lp, pod_x_cord_width_lp+pod_y_cord_width_lp
                                      , x_cord_width_lp+y_cord_width_lp, x_cord_width_lp+y_cord_width_lp};
  logic [63:0] regs [4] = '{default: '0};
  logic [data_width_lp-1:0] scratchpad [logic [19:0]];

  bp_bedrock_mem_fwd_header_s sent_headers [$];
  logic [63:0] expected_data [$];
  bp_bedrock_msg_size_e expected_size [$];

  function automatic bp_bedrock_mem_fwd_header_s header(bp_bedrock_fwd_type_e msg_type
                                                        , logic [19:0] offset
                                                        , bp_bedrock_msg_size_e size);
    automatic bp_bedrock_mem_fwd_header_s h = '0;
    h.msg_type.fwd = msg_type;
    h.addr         = base_lp | offset;
    h.size         = size;
    h.payload.lce_id  = lce_id_width_p'($urandom());
    h.payload.src_did = did_width_p'($urandom());
    return h;
  endfunction

  task automatic op(bp_bedrock_fwd_type_e msg_type, logic [19:0] offset, bp_bedrock_msg_size_e size
                    , logic [63:0] wdata, logic [63:0] rdata);
    automatic bp_bedrock_mem_fwd_header_s h = header(msg_type, offset, size);
    automatic logic [bedrock_fill_width_p-1:0] beats [$];
    beats.push_back(master.fill(bedrock_fill_width_p'(wdata), size));
    master.send(h, beats);
    sent_headers.push_back(h);
    expected_data.push_back(rdata);
    expected_size.push_back(size);
  endtask

  initial begin
    automatic int reg_writes = 0, reg_reads = 0, sp_writes = 0, sp_reads = 0;
    automatic int sp_words = $test$plusargs("scratchpad_all") ? scratchpad_els_lp : 1;

    master.rev_backpressure = $test$plusargs("rev_backpressure");

    repeat (5) @(posedge clk);
    reset = 1'b0;
    repeat (5) @(posedge clk);

    for (int i = 0; i < num_ops_lp; i++) begin
      automatic bit write = $urandom_range(1);
      if ($urandom_range(3) != 0) begin
        automatic int r = $urandom_range(3);
        automatic bp_bedrock_msg_size_e size = $urandom_range(1) ? e_bedrock_msg_size_8 : e_bedrock_msg_size_4;
        automatic logic [19:0] offset = 20'(8*r);
        if (write) begin
          automatic logic [63:0] d = {$urandom(), $urandom()};
          if (size == e_bedrock_msg_size_4) d[63:32] = '0;
          regs[r] = d & ((64'b1 << reg_width_lp[r]) - 1);
          op(e_bedrock_mem_wr, offset, size, d, '0);
          reg_writes++;
        end else begin
          op(e_bedrock_mem_rd, offset, size, '0, regs[r]);
          reg_reads++;
        end
      end else begin
        automatic logic [19:0] offset = 20'h1000 + 20'(4*$urandom_range(sp_words-1));
        if (write || !scratchpad.exists(offset)) begin
          automatic logic [31:0] d = $urandom();
          scratchpad[offset] = d;
          op(e_bedrock_mem_wr, offset, e_bedrock_msg_size_4, 64'(d), '0);
          sp_writes++;
        end else begin
          op(e_bedrock_mem_rd, offset, e_bedrock_msg_size_4, '0, 64'(scratchpad[offset]));
          sp_reads++;
        end
      end
      // Check the outputs once the write has landed
      if ($urandom_range(7) == 0) begin
        master.wait_beats(sent_headers.size());
        if (dram_offset !== addr_width_lp'(regs[0])) $fatal(1, "dram_offset_o is %h, expected %h", dram_offset, regs[0]);
        if (dram_pod !== 7'(regs[1]))                $fatal(1, "dram_pod_o is %h, expected %h", dram_pod, regs[1]);
        if (my_cord !== 14'(regs[2]))                $fatal(1, "my_cord_o is %h, expected %h", my_cord, regs[2]);
        if (host_cord !== 14'(regs[3]))              $fatal(1, "host_cord_o is %h, expected %h", host_cord, regs[3]);
      end
    end
    master.wait_beats(sent_headers.size());
    repeat (20) @(posedge clk);

    if (master.rev_header_log.size() != sent_headers.size())
      $fatal(1, "%0d responses for %0d requests", master.rev_header_log.size(), sent_headers.size());
    foreach (sent_headers[i]) begin
      if (master.rev_header_log[i] !== sent_headers[i])
        $fatal(1, "response %0d header %h, expected %h", i, master.rev_header_log[i], sent_headers[i]);
      if (sent_headers[i].msg_type.fwd == e_bedrock_mem_rd
          && master.rev_data_log[i] !== master.fill(bedrock_fill_width_p'(expected_data[i]), expected_size[i]))
        $fatal(1, "read %0d of %h returned %h, expected %h", i, sent_headers[i].addr
               , master.rev_data_log[i], expected_data[i]);
    end

    $display("[PASS] bp_me_manycore_bridge: %0d register writes, %0d reads; %0d scratchpad writes, %0d reads (%0d words)"
             , reg_writes, reg_reads, sp_writes, sp_reads, sp_words);
    $finish;
  end

  initial begin
    #20us;
    $fatal(1, "timed out");
  end

endmodule
