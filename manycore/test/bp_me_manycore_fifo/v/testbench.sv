// bp_me_manycore_fifo: BlackParrot's memory-mapped FIFO interface to a
// manycore link (bsg_manycore_endpoint_to_fifos behind BedRock registers),
// with a BedRock master on one side and a manycore network model on the link.
//
// Host -> network: BlackParrot pushes byte-aligned 128-bit packets (stores,
// masked stores, byte/half/word loads) as two 64-bit writes to REQ FIFO,
// checking REQ CREDITS first. Each must reach the network as packed, each
// load's response must be readable from RESP FIFO (two 64-bit reads, after
// RESP ENTRIES says it is there), and ENDPOINT CREDITS must count requests
// in flight and drain to 0.
// Network -> host: stores sent to the tile must be readable from the incoming
// REQ FIFO (after its ENTRIES says so) with every field, and each must get a
// credit back with its tracking id.
//
// Configuration: e_bp_unicore_hammerblade_cfg (manycore/v/
// bp_common_hammerblade_pkg.sv), the one the module is built for. It splits
// each 128-bit packet into bedrock_fill_width_p-wide FIFO beats but moves
// 64-bit register data, so it needs that configuration's 64-bit fills.
//
// The FIFO register reads are only right if BlackParrot takes the response
// in the cycle it is offered: the read dequeues the FIFO a cycle after the
// register read, and the response data is the FIFO head, which moves on.
// So the response channel here has no backpressure (+rev_backpressure adds
// it back); requests still have random delays.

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

  localparam x_cord_width_lp = 7;
  localparam y_cord_width_lp = 7;
  localparam addr_width_lp   = 28;
  localparam data_width_lp   = 32;
  localparam num_reqs_lp     = 150;

  localparam [x_cord_width_lp-1:0] my_x_lp = 7'h11;
  localparam [y_cord_width_lp-1:0] my_y_lp = 7'h08;

  localparam [paddr_width_p-1:0] base_lp = 'h50_0000;
  localparam bp_req_fifo_lp      = 20'h0_1000;
  localparam bp_req_credits_lp   = 20'h0_2000;
  localparam mc_rsp_fifo_lp      = 20'h0_3000;
  localparam mc_rsp_entries_lp   = 20'h0_4000;
  localparam mc_req_fifo_lp      = 20'h0_5000;
  localparam mc_req_entries_lp   = 20'h0_6000;
  localparam ep_credits_lp       = 20'h0_9000;

  `declare_bsg_manycore_packet_s(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);
  localparam link_sif_width_lp =
    `bsg_manycore_link_sif_width(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);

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

  bp_me_manycore_fifo
   #(.bp_params_p(bp_params_p)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.data_width_p(data_width_lp)
     ,.addr_width_p(addr_width_lp)
     ,.icache_block_size_in_words_p(4)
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
     )
   net
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.link_sif_i(dut_link_lo)
     ,.link_sif_o(dut_link_li)
     );

  // Byte-aligned packet layouts (bsg_manycore_endpoint_to_fifos.svh)
  function automatic logic [127:0] req_aligned(bsg_manycore_packet_s p);
    return {16'b0, 32'(p.addr), 8'(p.op_v2), 8'(p.reg_id), 32'(p.payload)
            , 8'(p.src_y_cord), 8'(p.src_x_cord), 8'(p.y_cord), 8'(p.x_cord)};
  endfunction

  function automatic logic [127:0] rsp_aligned(logic [data_width_lp-1:0] d, logic [4:0] reg_id);
    return {64'b0, 8'(e_return_int_wb), d, 8'(reg_id), 8'(my_y_lp), 8'(my_x_lp)};
  endfunction

  // One register access at a time; returns the (read) data
  int ops = 0;
  task automatic access(bp_bedrock_fwd_type_e msg_type, logic [19:0] offset, logic [63:0] wdata
                        , output logic [63:0] rdata);
    automatic bp_bedrock_mem_fwd_header_s h = '0;
    automatic logic [bedrock_fill_width_p-1:0] beats [$];
    h.msg_type.fwd = msg_type;
    h.addr = base_lp | offset;
    h.size = e_bedrock_msg_size_8;
    beats.push_back(bedrock_fill_width_p'(wdata));
    master.send(h, beats);
    master.wait_beats(++ops);
    if (master.rev_header_log[ops-1] !== h)
      $fatal(1, "access to %h answered with header %h", offset, master.rev_header_log[ops-1]);
    rdata = master.rev_data_log[ops-1][63:0];
  endtask

  task automatic wr(logic [19:0] offset, logic [63:0] d);
    automatic logic [63:0] unused;
    access(e_bedrock_mem_wr, offset, d, unused);
  endtask

  task automatic rd(logic [19:0] offset, output logic [63:0] d);
    access(e_bedrock_mem_rd, offset, '0, d);
  endtask

  task automatic poll(logic [19:0] offset, logic [63:0] value);
    automatic logic [63:0] d;
    do rd(offset, d); while (d !== value);
  endtask

  // Two 64-bit halves of a 128-bit FIFO entry, low half first
  task automatic rd128(logic [19:0] offset, output logic [127:0] d);
    rd(offset, d[63:0]);
    rd(offset, d[127:64]);
  endtask

  logic [data_width_lp-1:0] model [logic [41:0]];

  function automatic logic [data_width_lp-1:0] model_word(bsg_manycore_packet_s p);
    automatic logic [41:0] k = {p.y_cord, p.x_cord, p.addr};
    return model.exists(k) ? model[k] : net.init_data(k);
  endfunction

  initial begin
    automatic bsg_manycore_packet_s host_reqs [$], net_reqs [$];
    automatic int loads = 0;
    automatic logic [63:0] d;
    automatic int max_credits = 0;

    master.rev_backpressure = $test$plusargs("rev_backpressure");
    repeat (5) @(posedge clk);
    reset = 1'b0;
    repeat (5) @(posedge clk);

    // Host -> network, one request in flight at a time (the endpoint's
    // response FIFO must not fill up while BlackParrot is slow to read it)
    for (int i = 0; i < num_reqs_lp; i++) begin
      automatic bsg_manycore_packet_s p = '0;
      automatic logic [127:0] a;
      automatic logic [41:0] k;
      p.addr       = addr_width_lp'($urandom_range(15));
      p.x_cord     = x_cord_width_lp'($urandom_range(3));
      p.y_cord     = y_cord_width_lp'($urandom_range(2) + 2);
      p.src_x_cord = my_x_lp;
      p.src_y_cord = my_y_lp;
      p.reg_id     = 5'(i);
      k = {p.y_cord, p.x_cord, p.addr};
      case ($urandom_range(2))
        0: begin
          p.op_v2 = e_remote_sw;
          p.payload.data = $urandom();
          model[k] = p.payload.data;
        end
        1: begin
          automatic logic [3:0] mask = 4'($urandom_range(13) + 1);
          automatic logic [data_width_lp-1:0] w = model_word(p);
          p.op_v2  = e_remote_store;
          p.reg_id = {1'b0, mask};
          p.payload.data = $urandom();
          for (int b = 0; b < 4; b++)
            if (mask[b]) w[8*b+:8] = p.payload.data[8*b+:8];
            else p.payload.data[8*b+:8] = 8'(5'(i));
          model[k] = w;
        end
        default: begin
          p.op_v2 = e_remote_load;
          if ($urandom_range(1)) begin
            p.payload.load_info_s.load_info.is_byte_op = 1'b1;
            p.payload.load_info_s.load_info.is_unsigned_op = 1'b1;
            p.payload.load_info_s.load_info.part_sel = 2'($urandom_range(3));
          end
        end
      endcase
      a = req_aligned(p);
      poll(bp_req_credits_lp, 64'd1);
      wr(bp_req_fifo_lp, a[63:0]);
      poll(bp_req_credits_lp, 64'd1);
      wr(bp_req_fifo_lp, a[127:64]);
      host_reqs.push_back(p);

      if (p.op_v2 == e_remote_load) begin
        automatic logic [data_width_lp-1:0] w = model_word(p);
        automatic logic [127:0] r;
        if (p.payload.load_info_s.load_info.is_byte_op)
          w = 32'(8'(w >> (8*p.payload.load_info_s.load_info.part_sel)));
        poll(mc_rsp_entries_lp, 64'd1);
        rd128(mc_rsp_fifo_lp, r);
        if (r !== rsp_aligned(w, p.reg_id))
          $fatal(1, "load %0d (%h): RESP FIFO gave %h, expected %h", i, p, r, rsp_aligned(w, p.reg_id));
        loads++;
      end
      // ENDPOINT CREDITS counts the request until its response is back
      rd(ep_credits_lp, d);
      if (d > max_credits) max_credits = d;
      poll(ep_credits_lp, 64'd0);
    end
    if (net.req_log.size() != host_reqs.size())
      $fatal(1, "%0d host requests reached the network, sent %0d", net.req_log.size(), host_reqs.size());
    foreach (host_reqs[i])
      if (net.req_log[i] !== host_reqs[i])
        $fatal(1, "host request %0d reached the network as %h, expected %h", i, net.req_log[i], host_reqs[i]);
    if (max_credits == 0) $fatal(1, "ENDPOINT CREDITS never counted a request");

    // Network -> host
    for (int i = 0; i < num_reqs_lp; i++) begin
      automatic bsg_manycore_packet_s p = '0;
      p.addr       = addr_width_lp'($urandom());
      p.x_cord     = my_x_lp;
      p.y_cord     = my_y_lp;
      p.src_x_cord = x_cord_width_lp'($urandom_range(3));
      p.src_y_cord = y_cord_width_lp'($urandom_range(2) + 2);
      p.op_v2      = e_remote_sw;
      p.reg_id     = 5'(i);
      p.payload.data = $urandom();
      net.send(p);
      net_reqs.push_back(p);
    end
    foreach (net_reqs[i]) begin
      automatic bsg_manycore_packet_s h = net_reqs[i];
      automatic logic [127:0] r;
      // The host sees a store-word as e_remote_store with a full mask
      h.op_v2  = e_remote_store;
      h.reg_id = 5'b01111;
      poll(mc_req_entries_lp, 64'd1);
      rd128(mc_req_fifo_lp, r);
      if (r !== req_aligned(h))
        $fatal(1, "network request %0d: REQ FIFO gave %h, expected %h", i, r, req_aligned(h));
    end
    net.wait_responses();
    foreach (net_reqs[i])
      if (net.rsp_log[i].pkt_type !== e_return_credit || net.rsp_log[i].reg_id !== 5'(i)
          || net.rsp_log[i].x_cord !== net_reqs[i].src_x_cord || net.rsp_log[i].y_cord !== net_reqs[i].src_y_cord)
        $fatal(1, "network request %0d got response %h", i, net.rsp_log[i]);

    $display("[PASS] bp_me_manycore_fifo: %0d host requests (%0d loads), %0d network stores, %0d register accesses"
             , num_reqs_lp, loads, num_reqs_lp, ops);
    $finish;
  end

  initial begin
    #20us;
    $fatal(1, "timed out");
  end

endmodule
