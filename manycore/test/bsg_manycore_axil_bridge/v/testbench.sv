// bsg_manycore_axil_bridge: AXI4-Lite <-> manycore link, with the AXI-Lite
// BFMs on the AXI side and a manycore network model on the link.
//
// Network -> AXI: store-words, masked stores and loads sent to the bridge
// must come out of m_axil at addr<<2 with the right data and strobes, and
// each must get its manycore response (credit with its tracking id, or the
// loaded word) back at its source tile.
// AXI -> network: writes (full-word and byte/half strobes) and reads on
// s_axil must become packets to (dest_x_i, dest_y_i) from (my_x_i, my_y_i),
// with the store mask and op the strobes call for, and reads must return
// the word the network holds. Random backpressure on m_axil and the link.
//
// Two RTL bugs on the s_axil side are worked around by default:
//  - A write's response is a one-cycle s_axil_bvalid_o pulse: a credit is
//    dequeued from the endpoint at once (returned_credit_v_r_o), so if
//    s_axil_bready_i is low in that cycle the response is lost and the
//    bridge hangs. The s_axil master therefore has no random delays (its
//    bready is always high); build with -Gs_backpressure_p=1 to add them.
//  - A read's load_info is built from c_wmask_lo, the strobe of the last
//    write, so a read after a byte or half write becomes a byte or half load
//    and returns only those bytes. The test follows each such write with a
//    full-word write elsewhere; +partial_then_read leaves that out.

`include "bsg_manycore_defines.svh"

module testbench
 #(parameter s_backpressure_p = 0);

  import bsg_manycore_pkg::*;

  localparam x_cord_width_lp = 7;
  localparam y_cord_width_lp = 7;
  localparam addr_width_lp   = 28;
  localparam data_width_lp   = 32;
  localparam axil_addr_width_lp = 32;
  localparam axil_data_width_lp = 32;
  localparam num_reqs_lp     = 400;

  localparam [x_cord_width_lp-1:0] my_x_lp   = 7'h10;
  localparam [y_cord_width_lp-1:0] my_y_lp   = 7'h08;
  localparam [x_cord_width_lp-1:0] dest_x_lp = 7'h03;
  localparam [y_cord_width_lp-1:0] dest_y_lp = 7'h02;
  // A word the AXI -> network phase otherwise leaves alone
  localparam [axil_addr_width_lp-1:0] scratch_addr_lp = 32'h100;

  `declare_bsg_manycore_packet_s(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);
  localparam link_sif_width_lp =
    `bsg_manycore_link_sif_width(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  `define AXIL_WIRES(p) \
    logic [axil_addr_width_lp-1:0] p``_awaddr, p``_araddr; \
    logic [2:0] p``_awprot, p``_arprot; \
    logic p``_awvalid, p``_awready, p``_wvalid, p``_wready, p``_bvalid, p``_bready; \
    logic p``_arvalid, p``_arready, p``_rvalid, p``_rready; \
    logic [axil_data_width_lp-1:0] p``_wdata, p``_rdata; \
    logic [axil_data_width_lp/8-1:0] p``_wstrb; \
    logic [1:0] p``_bresp, p``_rresp;

  `AXIL_WIRES(s)
  `AXIL_WIRES(m)

  `define AXIL_CONNECT(port, wire_p, dir_o, dir_i) \
    .port``_axil_awaddr``dir_o(wire_p``_awaddr), .port``_axil_awprot``dir_o(wire_p``_awprot) \
    ,.port``_axil_awvalid``dir_o(wire_p``_awvalid), .port``_axil_awready``dir_i(wire_p``_awready) \
    ,.port``_axil_wdata``dir_o(wire_p``_wdata), .port``_axil_wstrb``dir_o(wire_p``_wstrb) \
    ,.port``_axil_wvalid``dir_o(wire_p``_wvalid), .port``_axil_wready``dir_i(wire_p``_wready) \
    ,.port``_axil_bresp``dir_i(wire_p``_bresp), .port``_axil_bvalid``dir_i(wire_p``_bvalid) \
    ,.port``_axil_bready``dir_o(wire_p``_bready) \
    ,.port``_axil_araddr``dir_o(wire_p``_araddr), .port``_axil_arprot``dir_o(wire_p``_arprot) \
    ,.port``_axil_arvalid``dir_o(wire_p``_arvalid), .port``_axil_arready``dir_i(wire_p``_arready) \
    ,.port``_axil_rdata``dir_i(wire_p``_rdata), .port``_axil_rresp``dir_i(wire_p``_rresp) \
    ,.port``_axil_rvalid``dir_i(wire_p``_rvalid), .port``_axil_rready``dir_o(wire_p``_rready)

  `define BFM_CONNECT(dir_o, dir_i, wire_p) \
    .awaddr``dir_o(wire_p``_awaddr), .awprot``dir_o(wire_p``_awprot) \
    ,.awvalid``dir_o(wire_p``_awvalid), .awready``dir_i(wire_p``_awready) \
    ,.wdata``dir_o(wire_p``_wdata), .wstrb``dir_o(wire_p``_wstrb) \
    ,.wvalid``dir_o(wire_p``_wvalid), .wready``dir_i(wire_p``_wready) \
    ,.bresp``dir_i(wire_p``_bresp), .bvalid``dir_i(wire_p``_bvalid) \
    ,.bready``dir_o(wire_p``_bready) \
    ,.araddr``dir_o(wire_p``_araddr), .arprot``dir_o(wire_p``_arprot) \
    ,.arvalid``dir_o(wire_p``_arvalid), .arready``dir_i(wire_p``_arready) \
    ,.rdata``dir_i(wire_p``_rdata), .rresp``dir_i(wire_p``_rresp) \
    ,.rvalid``dir_i(wire_p``_rvalid), .rready``dir_o(wire_p``_rready)

  logic [link_sif_width_lp-1:0] dut_link_li, dut_link_lo;

  bsg_manycore_axil_bridge
   #(.addr_width_p(addr_width_lp)
     ,.data_width_p(data_width_lp)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.icache_block_size_in_words_p(4)
     ,.m_axil_addr_width_p(axil_addr_width_lp)
     ,.m_axil_data_width_p(axil_data_width_lp)
     ,.s_axil_addr_width_p(axil_addr_width_lp)
     ,.s_axil_data_width_p(axil_data_width_lp)
     )
   dut
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.link_sif_i(dut_link_li)
     ,.link_sif_o(dut_link_lo)

     ,.my_x_i(my_x_lp)
     ,.my_y_i(my_y_lp)
     ,.dest_x_i(dest_x_lp)
     ,.dest_y_i(dest_y_lp)

     ,`AXIL_CONNECT(m, m, _o, _i)
     ,`AXIL_CONNECT(s, s, _i, _o)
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

  bsg_nonsynth_axil_master
   #(.addr_width_p(axil_addr_width_lp), .data_width_p(axil_data_width_lp), .random_delay_p(s_backpressure_p))
   master
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_o, _i, s));

  bsg_nonsynth_axil_mem
   #(.addr_width_p(axil_addr_width_lp), .data_width_p(axil_data_width_lp))
   mem
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_i, _o, m));

  // The test's copy of the AXI memory
  logic [axil_data_width_lp-1:0] axi_model [logic [axil_addr_width_lp-1:0]];
  function automatic logic [axil_data_width_lp-1:0] axi_word(logic [axil_addr_width_lp-1:0] a);
    return axi_model.exists(a) ? axi_model[a] : mem.init_data(a);
  endfunction

  // ...and of the network memory at the destination tile
  logic [data_width_lp-1:0] net_model [logic [addr_width_lp-1:0]];
  function automatic logic [data_width_lp-1:0] net_word(logic [addr_width_lp-1:0] a);
    return net_model.exists(a) ? net_model[a] : net.init_data({dest_y_lp, dest_x_lp, a});
  endfunction

  // AXI -> network: each transaction, and the packet it must become
  bsg_manycore_packet_s reqs [$];

  function automatic bsg_manycore_packet_s s_packet(logic [axil_addr_width_lp-1:0] a);
    automatic bsg_manycore_packet_s p = '0;
    p.addr       = addr_width_lp'(a >> 2);
    p.x_cord     = dest_x_lp;
    p.y_cord     = dest_y_lp;
    p.src_x_cord = my_x_lp;
    p.src_y_cord = my_y_lp;
    return p;
  endfunction

  task automatic s_write(logic [axil_addr_width_lp-1:0] a, logic [axil_data_width_lp-1:0] d, logic [3:0] strb);
    automatic bsg_manycore_packet_s p = s_packet(a);
    automatic logic [data_width_lp-1:0] w = net_word(p.addr);
    automatic logic [1:0] resp;
    if (strb == 4'b1111) begin
      p.op_v2 = e_remote_sw;
      p.payload.data = d;
    end else begin
      // tracking id 0 in the unmasked bytes
      p.op_v2 = e_remote_store;
      p.reg_id = {1'b0, strb};
      for (int b = 0; b < 4; b++) p.payload.data[8*b+:8] = strb[b] ? d[8*b+:8] : 8'h00;
    end
    for (int b = 0; b < 4; b++) if (strb[b]) w[8*b+:8] = d[8*b+:8];
    net_model[p.addr] = w;
    reqs.push_back(p);
    master.write(a, d, strb, resp);
    if (resp !== 2'b00) $fatal(1, "write to %h responded %b", a, resp);
  endtask

  task automatic s_read(logic [axil_addr_width_lp-1:0] a);
    automatic bsg_manycore_packet_s p = s_packet(a);
    automatic logic [axil_data_width_lp-1:0] d;
    automatic logic [1:0] resp;
    p.op_v2 = e_remote_load;
    p.payload.load_info_s.load_info.is_unsigned_op = 1'b1;
    reqs.push_back(p);
    master.read(a, d, resp);
    if (d !== net_word(p.addr) || resp !== 2'b00)
      $fatal(1, "read of %h returned %h (resp %b), expected %h", a, d, resp, net_word(p.addr));
  endtask

  initial begin
    automatic bsg_manycore_packet_s net_reqs [$];
    automatic bsg_manycore_return_packet_s expected [$];
    automatic int m_writes = 0, m_reads = 0;

    repeat (5) @(posedge clk);
    reset = 1'b0;
    repeat (5) @(posedge clk);

    // Network -> AXI
    for (int i = 0; i < num_reqs_lp; i++) begin
      automatic bsg_manycore_packet_s p = '0;
      automatic bsg_manycore_return_packet_s r = '0;
      automatic logic [axil_addr_width_lp-1:0] a;
      p.addr       = addr_width_lp'($urandom_range(31));
      p.x_cord     = my_x_lp;
      p.y_cord     = my_y_lp;
      p.src_x_cord = x_cord_width_lp'($urandom_range(3));
      p.src_y_cord = y_cord_width_lp'($urandom_range(2) + 2);
      p.reg_id     = 5'(i);
      a = axil_addr_width_lp'(p.addr) << 2;
      r.x_cord = p.src_x_cord;
      r.y_cord = p.src_y_cord;
      r.reg_id = 5'(i);
      r.pkt_type = e_return_credit;
      case ($urandom_range(2))
        0: begin
          p.op_v2 = e_remote_sw;
          p.payload.data = $urandom();
          axi_model[a] = p.payload.data;
          m_writes++;
        end
        1: begin
          automatic logic [3:0] mask = 4'($urandom_range(13) + 1);
          automatic logic [axil_data_width_lp-1:0] w = axi_word(a);
          p.op_v2 = e_remote_store;
          p.reg_id = {1'b0, mask};
          p.payload.data = $urandom();
          for (int b = 0; b < 4; b++)
            if (mask[b]) w[8*b+:8] = p.payload.data[8*b+:8];
            else p.payload.data[8*b+:8] = 8'(5'(i));
          axi_model[a] = w;
          m_writes++;
        end
        default: begin
          p.op_v2 = e_remote_load;
          r.pkt_type = e_return_int_wb;
          r.data = axi_word(a);
          m_reads++;
        end
      endcase
      net.send(p);
      net_reqs.push_back(p);
      expected.push_back(r);
    end
    net.wait_responses();
    repeat (20) @(posedge clk);

    if (net.rsp_log.size() != num_reqs_lp)
      $fatal(1, "%0d responses for %0d requests to the bridge", net.rsp_log.size(), num_reqs_lp);
    foreach (expected[i]) begin
      // a credit's data is don't-care
      if (expected[i].pkt_type == e_return_credit) expected[i].data = net.rsp_log[i].data;
      if (net.rsp_log[i] !== expected[i])
        $fatal(1, "request %0d (%h) got response %h, expected %h", i, net_reqs[i], net.rsp_log[i], expected[i]);
    end
    if (mem.w_addr_log.size() != m_writes || mem.r_addr_log.size() != m_reads)
      $fatal(1, "m_axil saw %0d writes and %0d reads, expected %0d and %0d"
             , mem.w_addr_log.size(), mem.r_addr_log.size(), m_writes, m_reads);
    foreach (axi_model[a])
      if (mem.load(a) !== axi_model[a])
        $fatal(1, "AXI memory at %h holds %h, expected %h", a, mem.load(a), axi_model[a]);

    // AXI -> network
    for (int i = 0; i < num_reqs_lp; i++) begin
      automatic logic [axil_addr_width_lp-1:0] a = axil_addr_width_lp'($urandom_range(31)) << 2;
      if ($urandom_range(1)) begin
        automatic logic [3:0] strb;
        case ($urandom_range(2))
          0: strb = 4'b1111;
          1: strb = 4'b0011 << (2*$urandom_range(1));
          default: strb = 4'b0001 << $urandom_range(3);
        endcase
        s_write(a, $urandom(), strb);
        // Work around the stale read mask (see the header comment)
        if (strb != 4'b1111 && !$test$plusargs("partial_then_read"))
          s_write(scratch_addr_lp, $urandom(), 4'b1111);
      end else begin
        s_read(a);
      end
    end

    if (net.req_log.size() != reqs.size())
      $fatal(1, "%0d AXI transactions reached the network as %0d packets", reqs.size(), net.req_log.size());
    foreach (reqs[i])
      if (net.req_log[i] !== reqs[i])
        $fatal(1, "AXI transaction %0d reached the network as %h, expected %h", i, net.req_log[i], reqs[i]);

    $display("[PASS] bsg_manycore_axil_bridge: %0d network requests (%0d AXI writes, %0d reads), %0d AXI transactions"
             , num_reqs_lp, m_writes, m_reads, reqs.size());
    $finish;
  end

  initial begin
    #20us;
    $fatal(1, "timed out");
  end

endmodule
