// bsg_manycore_endpoint_to_fifos: the host interface between 32-bit FIFOs
// carrying byte-aligned 128-bit packets and a manycore link, with a manycore
// network model (bsg_nonsynth_manycore_node) on the link.
//
// Host requests (stores, masked stores, and byte/half/word loads to several
// tiles) must reach the network exactly as the host packed them; each load's
// response must come back on mc_rsp with its data, reg_id and pkt_type, and
// out_credits_used_o must count requests until their responses return.
// Network stores to the host (store-words and masked stores) must come out on
// mc_req with every field, and each must be answered with a credit carrying
// its tracking id. Random backpressure on every FIFO and on the link.

`include "bsg_manycore_defines.svh"

module testbench;

  import bsg_manycore_pkg::*;

  localparam x_cord_width_lp = 7;
  localparam y_cord_width_lp = 7;
  localparam addr_width_lp   = 28;
  localparam data_width_lp   = 32;
  localparam fifo_width_lp   = 128;
  localparam host_width_lp   = 32;
  localparam beats_lp        = fifo_width_lp/host_width_lp;
  localparam credit_width_lp = `BSG_WIDTH(32);
  localparam num_reqs_lp     = 400;

  localparam [x_cord_width_lp-1:0] my_x_lp = 7'h10;
  localparam [y_cord_width_lp-1:0] my_y_lp = 7'h08;

  `declare_bsg_manycore_packet_s(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);
  localparam link_sif_width_lp =
    `bsg_manycore_link_sif_width(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  logic [host_width_lp-1:0] mc_req, ep_req, mc_rsp;
  logic mc_req_v, mc_req_ready, ep_req_v, ep_req_ready, mc_rsp_v, mc_rsp_ready;
  logic ep_rsp_ready;
  logic [link_sif_width_lp-1:0] dut_link_li, dut_link_lo;
  logic [credit_width_lp-1:0] credits_used;

  bsg_manycore_endpoint_to_fifos
   #(.fifo_width_p(fifo_width_lp)
     ,.host_width_p(host_width_lp)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.addr_width_p(addr_width_lp)
     ,.data_width_p(data_width_lp)
     ,.ep_fifo_els_p(4)
     ,.rev_fifo_els_p(3)
     ,.icache_block_size_in_words_p(4)
     ,.credit_counter_width_p(credit_width_lp)
     )
   dut
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.mc_req_o(mc_req)
     ,.mc_req_v_o(mc_req_v)
     ,.mc_req_ready_i(mc_req_ready)

     ,.endpoint_req_i(ep_req)
     ,.endpoint_req_v_i(ep_req_v)
     ,.endpoint_req_ready_o(ep_req_ready)

     ,.mc_rsp_o(mc_rsp)
     ,.mc_rsp_v_o(mc_rsp_v)
     ,.mc_rsp_ready_i(mc_rsp_ready)

     // Stores need no host response, and the host takes no loads
     ,.endpoint_rsp_i('0)
     ,.endpoint_rsp_v_i(1'b0)
     ,.endpoint_rsp_ready_o(ep_rsp_ready)

     ,.link_sif_i(dut_link_li)
     ,.link_sif_o(dut_link_lo)

     ,.global_x_i(my_x_lp)
     ,.global_y_i(my_y_lp)

     ,.out_credits_used_o(credits_used)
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
  function automatic logic [fifo_width_lp-1:0] req_aligned(bsg_manycore_packet_s p);
    return {16'b0, 32'(p.addr), 8'(p.op_v2), 8'(p.reg_id), 32'(p.payload)
            , 8'(p.src_y_cord), 8'(p.src_x_cord), 8'(p.y_cord), 8'(p.x_cord)};
  endfunction

  function automatic logic [fifo_width_lp-1:0] rsp_aligned(bsg_manycore_return_packet_type_e t
                                                           , logic [data_width_lp-1:0] d
                                                           , logic [4:0] reg_id);
    return {64'b0, 8'(t), d, 8'(reg_id), 8'(my_y_lp), 8'(my_x_lp)};
  endfunction

  // Host FIFO models: requests go out low beat first, and beats coming back
  // are assembled the same way
  logic [host_width_lp-1:0] ep_req_q [$];
  logic [fifo_width_lp-1:0] mc_rsp_log [$], mc_req_log [$];
  logic [fifo_width_lp-1:0] rsp_asm, req_asm;
  int rsp_beat = 0, req_beat = 0;

  function automatic bit go();
    return $urandom_range(3) != 0;
  endfunction

  always @(posedge clk) begin
    if (reset) begin
      ep_req_v <= 1'b0;
      mc_rsp_ready <= 1'b0;
      mc_req_ready <= 1'b0;
    end else begin
      if (ep_req_v & ep_req_ready) ep_req_v <= 1'b0;
      if ((~ep_req_v | ep_req_ready) && ep_req_q.size() != 0 && go()) begin
        ep_req   <= ep_req_q.pop_front();
        ep_req_v <= 1'b1;
      end

      if (mc_rsp_v & mc_rsp_ready) begin
        rsp_asm[rsp_beat*host_width_lp+:host_width_lp] = mc_rsp;
        if (++rsp_beat == beats_lp) begin
          mc_rsp_log.push_back(rsp_asm);
          rsp_beat = 0;
        end
      end
      mc_rsp_ready <= go();

      if (mc_req_v & mc_req_ready) begin
        req_asm[req_beat*host_width_lp+:host_width_lp] = mc_req;
        if (++req_beat == beats_lp) begin
          mc_req_log.push_back(req_asm);
          req_beat = 0;
        end
      end
      mc_req_ready <= go();
    end
  end

  int max_credits = 0;
  always @(posedge clk) if (!reset && credits_used > max_credits) max_credits = credits_used;

  // A random request from the host, to one of a few tiles
  function automatic bsg_manycore_packet_s host_request(int i);
    automatic bsg_manycore_packet_s p = '0;
    automatic logic [3:0] mask;
    p.addr       = addr_width_lp'($urandom_range(15));
    p.x_cord     = x_cord_width_lp'($urandom_range(3));
    p.y_cord     = y_cord_width_lp'($urandom_range(2) + 2);
    p.src_x_cord = my_x_lp;
    p.src_y_cord = my_y_lp;
    p.reg_id     = 5'(i);
    case ($urandom_range(2))
      0: begin
        p.op_v2        = e_remote_sw;
        p.payload.data = $urandom();
      end
      1: begin
        mask = 4'($urandom_range(13) + 1);
        p.op_v2  = e_remote_store;
        p.reg_id = {1'b0, mask};
        p.payload.data = $urandom();
        for (int b = 0; b < 4; b++)
          if (!mask[b]) p.payload.data[8*b+:8] = 8'(5'(i));
      end
      default: begin
        p.op_v2 = e_remote_load;
        p.payload.load_info_s.load_info.is_unsigned_op = 1'($urandom_range(1));
        case ($urandom_range(2))
          0: begin
            p.payload.load_info_s.load_info.is_byte_op = 1'b1;
            p.payload.load_info_s.load_info.part_sel   = 2'($urandom_range(3));
          end
          1: begin
            p.payload.load_info_s.load_info.is_hex_op = 1'b1;
            p.payload.load_info_s.load_info.part_sel  = 2'($urandom_range(1) * 2);
          end
          default: ;
        endcase
      end
    endcase
    return p;
  endfunction

  bsg_manycore_packet_s host_reqs [$], net_reqs [$];
  logic [fifo_width_lp-1:0] expected_rsps [$];
  logic [data_width_lp-1:0] model [logic [41:0]];

  // Expected load data, from the test's own copy of the stores
  function automatic logic [data_width_lp-1:0] model_word(bsg_manycore_packet_s p);
    automatic logic [41:0] k = {p.y_cord, p.x_cord, p.addr};
    return model.exists(k) ? model[k] : net.init_data(k);
  endfunction

  function automatic logic [fifo_width_lp-1:0] expected_load(bsg_manycore_packet_s p);
    automatic logic [data_width_lp-1:0] w = model_word(p) >> (8*p.payload.load_info_s.load_info.part_sel);
    automatic bit u = p.payload.load_info_s.load_info.is_unsigned_op;
    if (p.payload.load_info_s.load_info.is_byte_op)
      w = u ? 32'(w[7:0]) : 32'($signed(w[7:0]));
    else if (p.payload.load_info_s.load_info.is_hex_op)
      w = u ? 32'(w[15:0]) : 32'($signed(w[15:0]));
    return rsp_aligned(e_return_int_wb, w, p.reg_id);
  endfunction

  initial begin
    automatic int loads = 0;

    repeat (5) @(posedge clk);
    reset = 1'b0;
    repeat (5) @(posedge clk);
    if (credits_used !== '0) $fatal(1, "out_credits_used_o is %0d after reset", credits_used);

    // Host -> network. The host keeps one request in flight: the endpoint's
    // two-entry response FIFO must never be full while the host is slow.
    for (int i = 0; i < num_reqs_lp; i++) begin
      automatic bsg_manycore_packet_s p = host_request(i);
      automatic logic [fifo_width_lp-1:0] a = req_aligned(p);
      automatic logic [41:0] k = {p.y_cord, p.x_cord, p.addr};
      while (credits_used != 0 || host_reqs.size() != net.req_log.size() || ep_req_q.size() != 0)
        @(posedge clk);
      host_reqs.push_back(p);
      for (int b = 0; b < beats_lp; b++) ep_req_q.push_back(a[b*host_width_lp+:host_width_lp]);
      case (p.op_v2)
        e_remote_load: begin
          expected_rsps.push_back(expected_load(p));
          loads++;
        end
        e_remote_sw: model[k] = p.payload.data;
        default: begin
          automatic logic [data_width_lp-1:0] w = model_word(p);
          for (int b = 0; b < 4; b++) if (p.reg_id[b]) w[8*b+:8] = p.payload.data[8*b+:8];
          model[k] = w;
        end
      endcase
    end
    while (credits_used != 0 || host_reqs.size() != net.req_log.size() || mc_rsp_log.size() != loads)
      @(posedge clk);
    repeat (20) @(posedge clk);

    foreach (host_reqs[i])
      if (net.req_log[i] !== host_reqs[i])
        $fatal(1, "host request %0d reached the network as %h, expected %h", i, net.req_log[i], host_reqs[i]);
    if (mc_rsp_log.size() != loads)
      $fatal(1, "%0d responses on mc_rsp for %0d loads", mc_rsp_log.size(), loads);
    foreach (expected_rsps[i])
      if (mc_rsp_log[i] !== expected_rsps[i])
        $fatal(1, "load response %0d is %h, expected %h", i, mc_rsp_log[i], expected_rsps[i]);
    if (max_credits == 0) $fatal(1, "out_credits_used_o never counted a request");
    if (credits_used !== '0) $fatal(1, "out_credits_used_o is %0d with nothing in flight", credits_used);

    // Network -> host: stores from several tiles
    for (int i = 0; i < num_reqs_lp; i++) begin
      automatic bsg_manycore_packet_s p = '0;
      p.addr       = addr_width_lp'($urandom());
      p.x_cord     = my_x_lp;
      p.y_cord     = my_y_lp;
      p.src_x_cord = x_cord_width_lp'($urandom_range(3));
      p.src_y_cord = y_cord_width_lp'($urandom_range(2) + 2);
      p.payload.data = $urandom();
      if ($urandom_range(1)) begin
        p.op_v2  = e_remote_sw;
        p.reg_id = 5'(i);
      end else begin
        automatic logic [3:0] mask = 4'($urandom_range(13) + 1);
        p.op_v2  = e_remote_store;
        p.reg_id = {1'b0, mask};
        for (int b = 0; b < 4; b++) if (!mask[b]) p.payload.data[8*b+:8] = 8'(5'(i));
      end
      net.send(p);
      net_reqs.push_back(p);
    end
    net.wait_responses();
    while (mc_req_log.size() < num_reqs_lp) @(posedge clk);
    repeat (20) @(posedge clk);

    if (mc_req_log.size() != num_reqs_lp)
      $fatal(1, "%0d network requests reached the host, sent %0d", mc_req_log.size(), num_reqs_lp);
    if (net.rsp_log.size() != num_reqs_lp)
      $fatal(1, "%0d responses for %0d network requests", net.rsp_log.size(), num_reqs_lp);
    // The host sees every store as e_remote_store with its byte mask in reg_id
    foreach (net_reqs[i]) begin
      automatic bsg_manycore_packet_s p = net_reqs[i];
      automatic bsg_manycore_packet_s h = p;
      automatic bsg_manycore_return_packet_s r = net.rsp_log[i];
      h.op_v2  = e_remote_store;
      h.reg_id = (p.op_v2 == e_remote_sw) ? 5'b01111 : p.reg_id;
      if (mc_req_log[i] !== req_aligned(h))
        $fatal(1, "network request %0d reached the host as %h, expected %h", i, mc_req_log[i], req_aligned(h));
      if (r.pkt_type !== e_return_credit || r.reg_id !== 5'(i)
          || r.x_cord !== p.src_x_cord || r.y_cord !== p.src_y_cord)
        $fatal(1, "network request %0d got response %h", i, r);
    end

    $display("[PASS] bsg_manycore_endpoint_to_fifos: %0d host requests (%0d loads), %0d network stores"
             , num_reqs_lp, loads, num_reqs_lp);
    $finish;
  end

  initial begin
    #20us;
    $fatal(1, "timed out");
  end

endmodule
