// bp_me_manycore_mmio: BlackParrot's uncached path to and from the manycore.
// A BedRock master drives the BlackParrot side, a BedRock memory model
// answers the requests the manycore makes of BlackParrot, and a manycore
// network model sits on the link.
//
// BlackParrot -> manycore: loads (1, 2 and 4 bytes at every legal offset),
// stores and AMOs (add, or, swap) to the compute-tile window
// (paddr[39:38] = 2'b11), the vcache window (2'b10) and the host (anything
// else) must become manycore packets to the coordinates and EPA each window
// encodes, with the right op, load info, store mask and data. Responses come
// back from the network in random order and must return to BlackParrot in
// request order, echoing the request header, with the loaded (or old AMO)
// value replicated across the bus.
// Manycore -> BlackParrot: loads and store-words to each device of the
// tile's EPA map must reach BlackParrot as 4-byte BedRock reads and writes
// to that device, carrying the source coordinates and reg_id in src_did, and
// each response must go back to its source tile with the right type, data
// and reg_id.
//
// Configuration: e_bp_unicore_hammerblade_cfg (manycore/v/
// bp_common_hammerblade_pkg.sv), the one the module is built for. It carries
// {reg_id, src_y, src_x} (5+7+7 bits) of an incoming request in the BedRock
// src_did field, which needs its 19-bit did_width_p: with the default (3)
// every response to the manycore would go to the wrong tile.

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
  localparam outstanding_lp      = 8;
  localparam num_reqs_lp         = 600;

  localparam [x_cord_width_lp-1:0] my_x_lp   = 7'h10;
  localparam [y_cord_width_lp-1:0] my_y_lp   = 7'h38;
  localparam [x_cord_width_lp-1:0] host_x_lp = 7'h0f;
  localparam [y_cord_width_lp-1:0] host_y_lp = 7'h00;

  `declare_bsg_manycore_packet_s(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);
  localparam link_sif_width_lp =
    `bsg_manycore_link_sif_width(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);

  initial if (did_width_p < 19) $fatal(1, "did_width_p is %0d: needs e_bp_unicore_hammerblade_cfg", did_width_p);

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  bp_bedrock_mem_fwd_header_s fwd_header_li, fwd_header_lo;
  bp_bedrock_mem_rev_header_s rev_header_lo, rev_header_li;
  logic [bedrock_fill_width_p-1:0] fwd_data_li, fwd_data_lo, rev_data_lo, rev_data_li;
  logic fwd_v_li, fwd_ready_and_lo, rev_v_lo, rev_ready_and_li;
  logic fwd_v_lo, fwd_ready_and_li, rev_v_li, rev_ready_and_lo;
  logic [link_sif_width_lp-1:0] dut_link_li, dut_link_lo;

  bp_me_manycore_mmio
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
     ,.outstanding_words_p(outstanding_lp)
     )
   dut
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.mem_fwd_header_i(fwd_header_li)
     ,.mem_fwd_data_i(fwd_data_li)
     ,.mem_fwd_v_i(fwd_v_li)
     ,.mem_fwd_ready_and_o(fwd_ready_and_lo)

     ,.mem_rev_header_o(rev_header_lo)
     ,.mem_rev_data_o(rev_data_lo)
     ,.mem_rev_v_o(rev_v_lo)
     ,.mem_rev_ready_and_i(rev_ready_and_li)

     ,.mem_fwd_header_o(fwd_header_lo)
     ,.mem_fwd_data_o(fwd_data_lo)
     ,.mem_fwd_v_o(fwd_v_lo)
     ,.mem_fwd_ready_and_i(fwd_ready_and_li)

     ,.mem_rev_header_i(rev_header_li)
     ,.mem_rev_data_i(rev_data_li)
     ,.mem_rev_v_i(rev_v_li)
     ,.mem_rev_ready_and_o(rev_ready_and_lo)

     ,.link_sif_i(dut_link_li)
     ,.link_sif_o(dut_link_lo)

     ,.host_x_i(host_x_lp)
     ,.host_y_i(host_y_lp)
     ,.global_x_i(my_x_lp)
     ,.global_y_i(my_y_lp)
     );

  bp_me_nonsynth_bedrock_master
   #(.bp_params_p(bp_params_p))
   master
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.mem_fwd_header_o(fwd_header_li)
     ,.mem_fwd_data_o(fwd_data_li)
     ,.mem_fwd_v_o(fwd_v_li)
     ,.mem_fwd_ready_and_i(fwd_ready_and_lo)

     ,.mem_rev_header_i(rev_header_lo)
     ,.mem_rev_data_i(rev_data_lo)
     ,.mem_rev_v_i(rev_v_lo)
     ,.mem_rev_ready_and_o(rev_ready_and_li)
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

  // BlackParrot's devices, as seen by requests from the manycore: a word
  // memory that answers in order after a random delay
  bp_bedrock_mem_fwd_header_s bp_req_log [$];
  logic [bedrock_fill_width_p-1:0] bp_req_data_log [$];
  bp_bedrock_mem_fwd_header_s bp_pending [$];
  logic [31:0] bp_mem [logic [paddr_width_p-1:0]];

  function automatic logic [31:0] bp_init(logic [paddr_width_p-1:0] a);
    return 32'(a * 32'h0102_0305) ^ 32'hc001_d00d;
  endfunction

  function automatic logic [31:0] bp_word(logic [paddr_width_p-1:0] a);
    return bp_mem.exists(a) ? bp_mem[a] : bp_init(a);
  endfunction

  always @(posedge clk) begin
    if (reset) begin
      fwd_ready_and_li <= 1'b0;
      rev_v_li <= 1'b0;
    end else begin
      if (fwd_v_lo & fwd_ready_and_li) begin
        bp_req_log.push_back(fwd_header_lo);
        bp_req_data_log.push_back(fwd_data_lo);
        bp_pending.push_back(fwd_header_lo);
      end
      fwd_ready_and_li <= ($urandom_range(3) != 0);

      if (rev_v_li & rev_ready_and_lo) rev_v_li <= 1'b0;
      if ((~rev_v_li | rev_ready_and_lo) && bp_pending.size() != 0 && $urandom_range(3) == 0) begin
        automatic bp_bedrock_mem_fwd_header_s h = bp_pending.pop_front();
        automatic int i = bp_req_log.size() - bp_pending.size() - 1;
        rev_header_li <= h;
        if (h.msg_type.fwd == e_bedrock_mem_wr) begin
          bp_mem[h.addr] = bp_req_data_log[i][31:0];
          rev_data_li <= {bedrock_fill_width_p/32{32'hdead_beef}};
        end else begin
          rev_data_li <= {bedrock_fill_width_p/32{bp_word(h.addr)}};
        end
        rev_v_li <= 1'b1;
      end
    end
  end

  // The test's copy of the network memory
  logic [data_width_lp-1:0] net_model [logic [41:0]];
  function automatic logic [data_width_lp-1:0] net_word(logic [41:0] k);
    return net_model.exists(k) ? net_model[k] : net.init_data(k);
  endfunction

  function automatic logic [bedrock_fill_width_p-1:0] fill(logic [31:0] d, bp_bedrock_msg_size_e size);
    return master.fill(bedrock_fill_width_p'(d), size);
  endfunction

  initial begin
    automatic bp_bedrock_mem_fwd_header_s sent [$];
    automatic bsg_manycore_packet_s expected_pkts [$];
    automatic logic [bedrock_fill_width_p-1:0] expected_data [$];
    automatic int windows [3] = '{0, 0, 0};
    automatic bsg_manycore_packet_s in_reqs [$];

    repeat (5) @(posedge clk);
    reset = 1'b0;
    repeat (5) @(posedge clk);

    // BlackParrot -> manycore
    for (int i = 0; i < num_reqs_lp; i++) begin
      automatic bp_bedrock_mem_fwd_header_s h = '0;
      automatic bsg_manycore_packet_s p = '0;
      automatic logic [bedrock_fill_width_p-1:0] beats [$];
      automatic logic [31:0] d = $urandom();
      automatic int window = $urandom_range(2);
      automatic int kind = $urandom_range(2);
      automatic logic [paddr_width_p-1:0] a;
      automatic logic [41:0] k;
      automatic logic [31:0] old;

      // size and offset
      h.size = (kind == 2) ? e_bedrock_msg_size_4 : bp_bedrock_msg_size_e'($urandom_range(2));
      a = '0;
      a[1:0] = (h.size == e_bedrock_msg_size_1) ? 2'($urandom_range(3))
             : (h.size == e_bedrock_msg_size_2) ? 2'($urandom_range(1) * 2) : 2'b00;
      p.src_x_cord = my_x_lp;
      p.src_y_cord = my_y_lp;
      case (window)
        0: begin // compute tile: {2'b11, ..., y[31:25], x[24:18], epa[17:2]}
          p.x_cord = x_cord_width_lp'($urandom());
          p.y_cord = y_cord_width_lp'($urandom());
          p.addr   = addr_width_lp'(16'($urandom()));
          a[39:38] = 2'b11;
          a[31:25] = p.y_cord;
          a[24:18] = p.x_cord;
          a[17:2]  = 16'(p.addr);
        end
        1: begin // vcache: {2'b10, pod_y[37:36], x[35:29], epa[28:2]}; vcache
                 // pods are even, and the row is the south one of pod_y-1
                 // (subcord all ones) or the north one of pod_y+1 (zeros)
          automatic logic [1:0] pod = 2'($urandom());
          p.x_cord = x_cord_width_lp'($urandom());
          p.addr   = addr_width_lp'(27'($urandom()));
          p.y_cord = {1'b0, pod, 1'b0, pod[0] ? 3'b000 : 3'b111};
          a[39:38] = 2'b10;
          a[37:36] = pod;
          a[35:29] = p.x_cord;
          a[28:2]  = 27'(p.addr);
        end
        default: begin // host
          p.x_cord = host_x_lp;
          p.y_cord = host_y_lp;
          p.addr   = addr_width_lp'($urandom());
          a[39:38] = 2'(window == 2 ? $urandom_range(1) : 0);
          a[29:2]  = p.addr;
        end
      endcase
      h.addr = a;
      h.payload.lce_id  = lce_id_width_p'($urandom());
      h.payload.src_did = did_width_p'($urandom());
      k = {p.y_cord, p.x_cord, p.addr};
      old = net_word(k);
      case (kind)
        0: begin
          h.msg_type.fwd = e_bedrock_mem_rd;
          p.op_v2 = e_remote_load;
          p.payload.load_info_s.load_info.is_byte_op = (h.size == e_bedrock_msg_size_1);
          p.payload.load_info_s.load_info.is_hex_op  = (h.size == e_bedrock_msg_size_2);
          p.payload.load_info_s.load_info.part_sel   = a[1:0];
          // loads are signed
          case (h.size)
            e_bedrock_msg_size_1: expected_data.push_back(fill(32'($signed(8'(old >> (8*a[1:0])))), h.size));
            e_bedrock_msg_size_2: expected_data.push_back(fill(32'($signed(16'(old >> (8*a[1:0])))), h.size));
            default:              expected_data.push_back(fill(old, h.size));
          endcase
        end
        1: begin
          automatic logic [3:0] mask = (h.size == e_bedrock_msg_size_1) ? 4'h1 << a[1:0]
                                     : (h.size == e_bedrock_msg_size_2) ? 4'h3 << a[1:0] : 4'hf;
          automatic logic [31:0] lanes = 32'(fill(d, h.size));
          h.msg_type.fwd = e_bedrock_mem_wr;
          if (mask == 4'hf) begin
            p.op_v2 = e_remote_sw;
            p.payload.data = lanes;
          end else begin
            p.op_v2 = e_remote_store;
            p.reg_id = {1'b0, mask};
            p.payload.data = lanes;
          end
          for (int b = 0; b < 4; b++) if (mask[b]) old[8*b+:8] = lanes[8*b+:8];
          net_model[k] = old;
          expected_data.push_back('0);
        end
        default: begin
          h.msg_type.fwd = e_bedrock_mem_amo;
          p.payload.data = d;
          case ($urandom_range(2))
            0: begin h.subop = e_bedrock_amoadd;  p.op_v2 = e_remote_amoadd;  net_model[k] = old + d; end
            1: begin h.subop = e_bedrock_amoor;   p.op_v2 = e_remote_amoor;   net_model[k] = old | d; end
            default: begin h.subop = e_bedrock_amoswap; p.op_v2 = e_remote_amoswap; net_model[k] = d; end
          endcase
          expected_data.push_back(fill(old, h.size));
        end
      endcase
      beats.push_back(fill(d, h.size));
      master.send(h, beats);
      sent.push_back(h);
      expected_pkts.push_back(p);
      windows[window]++;
      // Vary the load: now and then let everything drain
      if ($urandom_range(3) == 0) master.wait_beats(sent.size());
    end
    master.wait_beats(sent.size());
    repeat (20) @(posedge clk);

    if (net.req_log.size() != sent.size())
      $fatal(1, "%0d BlackParrot requests became %0d packets", sent.size(), net.req_log.size());
    foreach (expected_pkts[i]) begin
      automatic bsg_manycore_packet_s got = net.req_log[i];
      automatic bsg_manycore_packet_s exp = expected_pkts[i];
      // The reg_id is the transaction id the module picks; for a masked store
      // it is the mask, and the id travels in the unmasked bytes instead
      if (exp.op_v2 == e_remote_store) begin
        automatic logic [7:0] id = 8'(got.payload.data >> (exp.reg_id[0] ? (exp.reg_id[1] ? 16 : 8) : 0));
        if (id >= outstanding_lp)
          $fatal(1, "request %0d: tracking id %0d is not a transaction id", i, id);
        for (int b = 0; b < 4; b++) if (!exp.reg_id[b]) exp.payload.data[8*b+:8] = id;
      end else begin
        if (got.reg_id >= outstanding_lp)
          $fatal(1, "request %0d: reg_id %0d is not a transaction id", i, got.reg_id);
        exp.reg_id = got.reg_id;
      end
      if (got !== exp)
        $fatal(1, "BlackParrot request %0d (%h) became packet %h, expected %h", i, sent[i], got, exp);
    end
    foreach (sent[i]) begin
      if (master.rev_header_log[i] !== sent[i])
        $fatal(1, "response %0d has header %h, expected %h", i, master.rev_header_log[i], sent[i]);
      if (sent[i].msg_type.fwd != e_bedrock_mem_wr && master.rev_data_log[i] !== expected_data[i])
        $fatal(1, "response %0d to %h has data %h, expected %h", i, sent[i], master.rev_data_log[i], expected_data[i]);
    end

    // Manycore -> BlackParrot
    for (int i = 0; i < num_reqs_lp; i++) begin
      automatic bsg_manycore_packet_s p = '0;
      automatic logic [3:0] dev = 4'($urandom_range(6));
      p.addr       = addr_width_lp'({dev, 12'(4*$urandom_range(1023))} >> 2);
      p.x_cord     = my_x_lp;
      p.y_cord     = my_y_lp;
      p.src_x_cord = x_cord_width_lp'($urandom());
      p.src_y_cord = y_cord_width_lp'($urandom());
      p.reg_id     = 5'($urandom());
      if ($urandom_range(1)) begin
        p.op_v2 = e_remote_sw;
        p.payload.data = $urandom();
      end else begin
        p.op_v2 = e_remote_load;
      end
      net.send(p);
      in_reqs.push_back(p);
    end
    net.wait_responses();
    repeat (20) @(posedge clk);

    if (bp_req_log.size() != in_reqs.size())
      $fatal(1, "%0d manycore requests became %0d BedRock requests", in_reqs.size(), bp_req_log.size());
    bp_mem.delete();
    foreach (in_reqs[i]) begin
      automatic bsg_manycore_packet_s p = in_reqs[i];
      automatic bp_bedrock_mem_fwd_header_s h = '0;
      automatic bsg_manycore_return_packet_s r = '0;
      automatic logic [15:0] epa = 16'(p.addr << 2);
      automatic logic [paddr_width_p-1:0] base;
      case (epa[15:12])
        1, 2, 3, 4, 5: base = paddr_width_p'(epa[15:12]) << 20;
        default:       base = 'h40_0000; // unknown devices go to the bridge
      endcase
      h.msg_type.fwd = (p.op_v2 == e_remote_load) ? e_bedrock_mem_rd : e_bedrock_mem_wr;
      h.size = e_bedrock_msg_size_4;
      h.addr = base + epa[11:0];
      h.payload.lce_id = lce_id_width_p'(2'b10);
      h.payload.src_did = did_width_p'({p.reg_id, p.src_y_cord, p.src_x_cord});
      if (bp_req_log[i] !== h)
        $fatal(1, "manycore request %0d (%h) became BedRock header %h, expected %h", i, p, bp_req_log[i], h);
      if (p.op_v2 == e_remote_sw && bp_req_data_log[i][31:0] !== p.payload.data)
        $fatal(1, "manycore store %0d wrote %h, expected %h", i, bp_req_data_log[i][31:0], p.payload.data);
      r.x_cord = p.src_x_cord;
      r.y_cord = p.src_y_cord;
      r.reg_id = p.reg_id;
      if (p.op_v2 == e_remote_load) begin
        r.pkt_type = e_return_int_wb;
        r.data = bp_word(h.addr);
      end else begin
        r.pkt_type = e_return_credit;
        r.data = net.rsp_log[i].data; // don't care
        bp_mem[h.addr] = p.payload.data;
      end
      if (net.rsp_log[i] !== r)
        $fatal(1, "manycore request %0d (%h) got response %h, expected %h", i, p, net.rsp_log[i], r);
    end

    $display("[PASS] bp_me_manycore_mmio: %0d BlackParrot requests (compute %0d, vcache %0d, host %0d), %0d manycore requests"
             , sent.size(), windows[0], windows[1], windows[2], in_reqs.size());
    $finish;
  end

  initial begin
    #20us;
    $fatal(1, "timed out");
  end

endmodule
