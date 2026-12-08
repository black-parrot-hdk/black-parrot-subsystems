// bsg_manycore_switch_1x2: two endpoints (sides 0 and 1) sharing one network
// port (multi). A manycore network model (bsg_nonsynth_manycore_node) sits on
// each of the three links: the multi node acts as the router port (it returns
// response credits), the side nodes as endpoints (they spend them).
//
// Network -> sides: requests (loads and stores) from the multi port must go to
// side 0 when their EPA is below split_addr_p and to side 1 otherwise, and
// every response must come back to the multi port with the right data.
// Sides -> network: requests from either side must reach the multi port, and
// their responses must return to the side that sent them.
//
// Two limits of the RTL shape the traffic, and each has a plusarg that lifts
// it (and makes the test fail):
//  - Network -> sides: once the switch is sending to one side, it sends every
//    request to that side, whatever its address, until that side's
//    responses have all been credited and no request is waiting
//    (fwd_link_sif_cast_o[i].v is multi.v & is_send_i, with no address
//    check). So traffic changes sides only after the previous side's
//    requests are answered and their credits returned. +mixed interleaves
//    requests for both sides.
//  - Sides -> network: the count of requests awaiting responses goes up on
//    every cycle the switch offers a request (rfc up_i is
//    multi_fwd_link_sif_cast_o.v), not on every request taken, so if the
//    network stalls a request the count never drains and the other side is
//    locked out. So the multi port here always takes requests at once.
//    +rx_backpressure stalls them at random.

`include "bsg_manycore_defines.svh"

module testbench;

  import bsg_manycore_pkg::*;

  localparam x_cord_width_lp = 7;
  localparam y_cord_width_lp = 7;
  localparam addr_width_lp   = 28;
  localparam data_width_lp   = 32;
  localparam split_addr_lp   = 28'h000_1000; // EPA (byte address)
  localparam num_groups_lp   = 40;

  `declare_bsg_manycore_link_sif_s(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);
  `declare_bsg_manycore_packet_s(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);
  localparam fwd_width_lp = $bits(bsg_manycore_fwd_link_sif_s);
  localparam rev_width_lp = $bits(bsg_manycore_rev_link_sif_s);

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  bsg_manycore_link_sif_s multi_li, multi_lo;
  bsg_manycore_link_sif_s [1:0] side_li, side_lo;
  bsg_manycore_fwd_link_sif_s [1:0] sw_fwd_lo;
  bsg_manycore_rev_link_sif_s [1:0] sw_rev_lo;

  bsg_manycore_switch_1x2
   #(.addr_width_p(addr_width_lp)
     ,.data_width_p(data_width_lp)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.split_addr_p(split_addr_lp)
     )
   dut
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.fwd_link_sif_i({side_lo[1].fwd, side_lo[0].fwd})
     ,.rev_link_sif_o(sw_rev_lo)
     ,.fwd_link_sif_o(sw_fwd_lo)
     ,.rev_link_sif_i({side_lo[1].rev, side_lo[0].rev})

     ,.multi_fwd_link_sif_o(multi_li.fwd)
     ,.multi_fwd_link_sif_i(multi_lo.fwd)
     ,.multi_rev_link_sif_o(multi_li.rev)
     ,.multi_rev_link_sif_i(multi_lo.rev)
     );

  bsg_nonsynth_manycore_node
   #(.addr_width_p(addr_width_lp)
     ,.data_width_p(data_width_lp)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.out_rev_credit_p(1)
     ,.mem_id_p(0)
     )
   multi
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.link_sif_i(multi_li)
     ,.link_sif_o(multi_lo)
     );

  for (genvar i = 0; i < 2; i++) begin : s
    assign side_li[i].fwd = sw_fwd_lo[i];
    assign side_li[i].rev = sw_rev_lo[i];

    bsg_nonsynth_manycore_node
     #(.addr_width_p(addr_width_lp)
       ,.data_width_p(data_width_lp)
       ,.x_cord_width_p(x_cord_width_lp)
       ,.y_cord_width_p(y_cord_width_lp)
       ,.out_rev_credit_p(0)
       ,.in_rev_credits_p(3)
       ,.mem_id_p(i+1)
       )
     side
      (.clk_i(clk)
       ,.reset_i(reset)
       ,.link_sif_i(side_li[i])
       ,.link_sif_o(side_lo[i])
       );
  end

  // The test's copy of each node's memory, keyed by {node, key}: node 0 is
  // multi, 1 and 2 the sides
  logic [data_width_lp-1:0] model [logic [43:0]];

  function automatic logic [data_width_lp-1:0] init_data(int n, logic [41:0] k);
    case (n)
      0: return multi.init_data(k);
      1: return s[0].side.init_data(k);
      default: return s[1].side.init_data(k);
    endcase
  endfunction

  // A random load or store-word, and the response node n will give it
  function automatic bsg_manycore_packet_s request(int i, logic [addr_width_lp-1:0] addr
                                                   , logic [x_cord_width_lp-1:0] src_x
                                                   , logic [y_cord_width_lp-1:0] src_y);
    automatic bsg_manycore_packet_s p = '0;
    p.addr       = addr;
    p.x_cord     = x_cord_width_lp'($urandom_range(3));
    p.y_cord     = y_cord_width_lp'($urandom_range(3));
    p.src_x_cord = src_x;
    p.src_y_cord = src_y;
    p.reg_id     = 5'(i);
    if ($urandom_range(1)) begin
      p.op_v2 = e_remote_sw;
      p.payload.data = $urandom();
    end else begin
      p.op_v2 = e_remote_load;
    end
    return p;
  endfunction

  function automatic bsg_manycore_return_packet_s serve(int n, bsg_manycore_packet_s p);
    automatic bsg_manycore_return_packet_s r = '0;
    automatic logic [41:0] k = {p.y_cord, p.x_cord, p.addr};
    r.x_cord = p.src_x_cord;
    r.y_cord = p.src_y_cord;
    r.reg_id = p.reg_id;
    if (p.op_v2 == e_remote_sw) begin
      model[{2'(n), k}] = p.payload.data;
      r.pkt_type = e_return_credit;
    end else begin
      r.pkt_type = e_return_int_wb;
      r.data = model.exists({2'(n), k}) ? model[{2'(n), k}] : init_data(n, k);
    end
    return r;
  endfunction

  // Word addresses on either side of the split, edges included
  function automatic logic [addr_width_lp-1:0] side_addr(int side);
    automatic int edge_case = $urandom_range(7);
    if (side == 0)
      return (edge_case == 0) ? (split_addr_lp >> 2) - 1 : addr_width_lp'($urandom_range((split_addr_lp >> 2) - 1));
    else
      return (edge_case == 0) ? (split_addr_lp >> 2) : (split_addr_lp >> 2) + addr_width_lp'($urandom_range(1023));
  endfunction

  bsg_manycore_packet_s        expected_side_reqs [2][$], expected_multi_reqs [$];
  bsg_manycore_return_packet_s expected_multi_rsps [$], expected_side_rsps [2][$];
  int tx_reqs = 0, rx_reqs = 0;

  // Network -> side: n requests, all for one side (or for random sides, if
  // mixed), with as many in flight as the flow control allows
  task automatic tx(int side, int n, bit mixed = 0);
    for (int i = 0; i < n; i++) begin
      automatic int sd = mixed ? $urandom_range(1) : side;
      automatic bsg_manycore_packet_s p = request(tx_reqs++, side_addr(sd), 7'h01, 7'h01);
      expected_side_reqs[sd].push_back(p);
      expected_multi_rsps.push_back(serve(sd+1, p));
      multi.send(p);
    end
    multi.wait_responses();
    while (multi.credits_owed != 0) @(posedge clk);
    repeat (2) @(posedge clk);
  endtask

  // Side -> network: n requests from one side
  task automatic rx(int side, int n);
    for (int i = 0; i < n; i++) begin
      automatic bsg_manycore_packet_s p =
        request(rx_reqs++, addr_width_lp'($urandom_range(1023)), x_cord_width_lp'(side+2), 7'h05);
      expected_multi_reqs.push_back(p);
      expected_side_rsps[side].push_back(serve(0, p));
      if (side == 0) s[0].side.send(p); else s[1].side.send(p);
    end
    if (side == 0) s[0].side.wait_responses(); else s[1].side.wait_responses();
  endtask

  task automatic check();
    repeat (20) @(posedge clk);
    for (int sd = 0; sd < 2; sd++) begin
      automatic bsg_manycore_packet_s got [$];
      automatic bsg_manycore_return_packet_s got_rsps [$];
      if (sd == 0) begin
        got      = s[0].side.req_log;
        got_rsps = s[0].side.rsp_log;
      end else begin
        got      = s[1].side.req_log;
        got_rsps = s[1].side.rsp_log;
      end
      if (got.size() != expected_side_reqs[sd].size())
        $fatal(1, "side %0d received %0d requests, expected %0d", sd, got.size(), expected_side_reqs[sd].size());
      foreach (got[i])
        if (got[i] !== expected_side_reqs[sd][i])
          $fatal(1, "side %0d request %0d is %h, expected %h", sd, i, got[i], expected_side_reqs[sd][i]);
      if (got_rsps.size() != expected_side_rsps[sd].size())
        $fatal(1, "side %0d received %0d responses, expected %0d", sd, got_rsps.size(), expected_side_rsps[sd].size());
      foreach (got_rsps[i])
        if (got_rsps[i] !== expected_side_rsps[sd][i])
          $fatal(1, "side %0d response %0d is %h, expected %h", sd, i, got_rsps[i], expected_side_rsps[sd][i]);
    end
    if (multi.rsp_log.size() != expected_multi_rsps.size())
      $fatal(1, "multi received %0d responses, expected %0d", multi.rsp_log.size(), expected_multi_rsps.size());
    foreach (expected_multi_rsps[i])
      if (multi.rsp_log[i] !== expected_multi_rsps[i])
        $fatal(1, "multi response %0d is %h, expected %h", i, multi.rsp_log[i], expected_multi_rsps[i]);
    if (multi.req_log.size() != expected_multi_reqs.size())
      $fatal(1, "multi received %0d requests, expected %0d", multi.req_log.size(), expected_multi_reqs.size());
    foreach (expected_multi_reqs[i])
      if (multi.req_log[i] !== expected_multi_reqs[i])
        $fatal(1, "multi request %0d is %h, expected %h", i, multi.req_log[i], expected_multi_reqs[i]);
  endtask

  initial begin
    multi.req_backpressure = $test$plusargs("rx_backpressure");
    repeat (5) @(posedge clk);
    reset = 1'b0;
    repeat (5) @(posedge clk);

    for (int g = 0; g < num_groups_lp; g++) begin
      tx($urandom_range(1), $urandom_range(12, 1));
      rx($urandom_range(1), $urandom_range(12, 1));
    end
    check();

    if ($test$plusargs("mixed")) begin
      for (int g = 0; g < num_groups_lp; g++) tx(0, $urandom_range(12, 1), 1);
      check();
    end

    $display("[PASS] bsg_manycore_switch_1x2: %0d network->side requests (side 0 %0d, side 1 %0d), %0d side->network requests"
             , tx_reqs, expected_side_reqs[0].size(), expected_side_reqs[1].size(), rx_reqs);
    $finish;
  end

  initial begin
    #20us;
    $fatal(1, "timed out: %0d network->side requests sent, %0d answered; side 0 sent %0d, %0d answered; side 1 sent %0d, %0d answered"
           , multi.sent, multi.rsp_log.size(), s[0].side.sent, s[0].side.rsp_log.size(), s[1].side.sent, s[1].side.rsp_log.size());
  end

endmodule
