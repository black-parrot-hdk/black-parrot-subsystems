// Nonsynthesizable manycore network node for testbenches: it sits on the far
// end of one manycore link (bsg_manycore_link_sif_s) and plays the rest of the
// network, so it accepts packets for any destination coordinates.
//
// As a target, it serves every request that arrives on its link from a sparse
// word memory keyed by {y_cord, x_cord, addr}: loads (with the byte/half
// select and sign extension of load_info), masked stores, store-words and
// AMOs, each answered with the return packet the manycore protocol specifies.
// Words never written read as init_data(). Requests take effect in arrival
// order; with reorder_p their responses go back in random order.
//
// As a requester, send(packet) queues a request; the responses that come back
// are logged in rsp_log, in arrival order.
//
// Flow control. Outgoing requests are valid/ready. For incoming requests:
//   out_fwd_credits_p = 0: link_sif_o.fwd.ready_and_rev is a ready.
//     N > 0: the node acts as a router port that uses credits
//     (fwd_use_credits_p) with an N-entry FIFO: it takes every request, fails
//     if one arrives with all N entries held, and pulses
//     link_sif_o.fwd.ready_and_rev once for each entry it frees. Each cycle
//     it frees one with probability fwd_free_pct percent (a run-time knob,
//     default 75; lower models a congested router).
// For responses:
//   out_rev_credit_p = 1: the node acts as a router port that uses credits
//     (rev_use_credits_p): it pulses link_sif_o.rev.ready_and_rev once for each
//     response it has consumed, as bsg_manycore_endpoint_fc expects.
//     0: it holds link_sif_o.rev.ready_and_rev high, as an endpoint does.
//   in_rev_credits_p = 0: link_sif_i.rev.ready_and_rev is a ready.
//     N > 0: it is a credit return, and the node starts with N credits.
//
// Every request received is logged in req_log; every response received in
// rsp_log. With random_delay_p (or the run-time knob `backpressure`), valid,
// ready and credit returns wait a random number of cycles; the knob
// `req_backpressure` alone controls the ready for incoming requests.

`include "bsg_manycore_defines.svh"

module bsg_nonsynth_manycore_node
 import bsg_manycore_pkg::*;
 #(parameter `BSG_INV_PARAM(addr_width_p)
   , parameter `BSG_INV_PARAM(data_width_p)
   , parameter `BSG_INV_PARAM(x_cord_width_p)
   , parameter `BSG_INV_PARAM(y_cord_width_p)
   , parameter out_fwd_credits_p = 0
   , parameter out_rev_credit_p = 1
   , parameter in_rev_credits_p = 0
   , parameter reorder_p = 0
   , parameter random_delay_p = 1
   // Salt for init_data(), so separate nodes hold different data
   , parameter mem_id_p = 0
   , localparam link_sif_width_lp =
       `bsg_manycore_link_sif_width(addr_width_p, data_width_p, x_cord_width_p, y_cord_width_p)
   , localparam key_width_lp = y_cord_width_p + x_cord_width_p + addr_width_p
   )
  (input                                clk_i
   , input                              reset_i

   , input [link_sif_width_lp-1:0]      link_sif_i
   , output logic [link_sif_width_lp-1:0] link_sif_o
   );

  `declare_bsg_manycore_link_sif_s(addr_width_p, data_width_p, x_cord_width_p, y_cord_width_p);
  `declare_bsg_manycore_packet_s(addr_width_p, data_width_p, x_cord_width_p, y_cord_width_p);

  bsg_manycore_link_sif_s link_i, link_o;
  assign link_i = link_sif_i;
  assign link_sif_o = link_o;

  bit backpressure = (random_delay_p != 0);
  bit req_backpressure = (random_delay_p != 0);
  int fwd_free_pct = 75;

  function automatic bit go();
    return !backpressure || ($urandom_range(3) != 0);
  endfunction

  // Memory
  logic [data_width_p-1:0] mem [logic [key_width_lp-1:0]];

  function automatic logic [key_width_lp-1:0] key(logic [x_cord_width_p-1:0] x
                                                  , logic [y_cord_width_p-1:0] y
                                                  , logic [addr_width_p-1:0] addr);
    return {y, x, addr};
  endfunction

  function automatic logic [data_width_p-1:0] init_data(logic [key_width_lp-1:0] k);
    return data_width_p'((k * 32'h9e37_79b9) ^ (mem_id_p * 32'h0101_0101) ^ 32'h5a5a_0f0f);
  endfunction

  function automatic logic [data_width_p-1:0] load_word(logic [x_cord_width_p-1:0] x
                                                        , logic [y_cord_width_p-1:0] y
                                                        , logic [addr_width_p-1:0] addr);
    automatic logic [key_width_lp-1:0] k = key(x, y, addr);
    return mem.exists(k) ? mem[k] : init_data(k);
  endfunction

  // Response to a request, applying its effect on the memory
  function automatic bsg_manycore_return_packet_s serve(bsg_manycore_packet_s p);
    automatic bsg_manycore_return_packet_s r = '0;
    automatic logic [key_width_lp-1:0] k = key(p.x_cord, p.y_cord, p.addr);
    automatic logic [data_width_p-1:0] old = mem.exists(k) ? mem[k] : init_data(k);
    automatic logic [data_width_p-1:0] arg = p.payload.data;
    automatic bsg_manycore_load_info_s li = p.payload.load_info_s.load_info;
    automatic logic [data_width_p-1:0] sh = old >> (8*li.part_sel);
    automatic logic [(data_width_p>>3)-1:0] mask = p.reg_id.store_mask_s.mask;

    r.x_cord = p.src_x_cord;
    r.y_cord = p.src_y_cord;
    r.reg_id = p.reg_id;
    r.pkt_type = e_return_int_wb;
    r.data = old;
    case (p.op_v2)
      e_remote_load, e_remote_uncached_load: begin
        if (li.is_byte_op)
          r.data = li.is_unsigned_op ? data_width_p'(sh[7:0]) : data_width_p'($signed(sh[7:0]));
        else if (li.is_hex_op)
          r.data = li.is_unsigned_op ? data_width_p'(sh[15:0]) : data_width_p'($signed(sh[15:0]));
        else
          r.data = old;
        r.pkt_type = li.icache_fetch ? e_return_ifetch : li.float_wb ? e_return_float_wb : e_return_int_wb;
      end
      e_remote_store: begin
        for (int b = 0; b < data_width_p/8; b++)
          if (mask[b]) old[8*b+:8] = arg[8*b+:8];
        mem[k] = old;
        // The tracking id travels in the unmasked bytes
        r.reg_id = '0;
        for (int b = 0; b < data_width_p/8; b++)
          if (!mask[b]) r.reg_id |= arg[8*b+:bsg_manycore_reg_id_width_gp];
        r.pkt_type = e_return_credit;
        r.data = '0;
      end
      e_remote_sw, e_remote_uncached_store: begin
        mem[k] = arg;
        r.pkt_type = e_return_credit;
        r.data = '0;
      end
      e_remote_amoswap: mem[k] = arg;
      e_remote_amoadd:  mem[k] = old + arg;
      e_remote_amoxor:  mem[k] = old ^ arg;
      e_remote_amoand:  mem[k] = old & arg;
      e_remote_amoor:   mem[k] = old | arg;
      e_remote_amomin:  mem[k] = ($signed(old) < $signed(arg)) ? old : arg;
      e_remote_amomax:  mem[k] = ($signed(old) > $signed(arg)) ? old : arg;
      e_remote_amominu: mem[k] = (old < arg) ? old : arg;
      e_remote_amomaxu: mem[k] = (old > arg) ? old : arg;
      default: $fatal(1, "%m: request with unknown op %0d", p.op_v2);
    endcase
    return r;
  endfunction

  // Logs
  bsg_manycore_packet_s        req_log [$];
  bsg_manycore_return_packet_s rsp_log [$];
  int sent = 0;

  bsg_manycore_packet_s        send_q [$];
  bsg_manycore_return_packet_s ret_q  [$];
  int rev_credits, credits_owed, fwd_held;

  task automatic send(input bsg_manycore_packet_s p);
    send_q.push_back(p);
    sent++;
  endtask

  // Waits until every request sent has its response (store credits included)
  task automatic wait_responses();
    while (rsp_log.size() < sent) @(posedge clk_i);
  endtask

  always @(posedge clk_i) begin
    if (reset_i) begin
      link_o <= '0;
      link_o.rev.ready_and_rev <= (out_rev_credit_p == 0);
      rev_credits  <= in_rev_credits_p;
      credits_owed <= 0;
      fwd_held     <= 0;
      send_q.delete();
      ret_q.delete();
    end else begin
      automatic int credits = rev_credits;

      // Incoming requests
      if (out_fwd_credits_p == 0) begin
        if (link_i.fwd.v & link_o.fwd.ready_and_rev) begin
          req_log.push_back(link_i.fwd.data);
          ret_q.push_back(serve(link_i.fwd.data));
        end
        link_o.fwd.ready_and_rev <= req_backpressure ? go() : 1'b1;
      end else begin
        automatic int held = fwd_held;
        if (link_i.fwd.v) begin
          if (held == out_fwd_credits_p)
            $fatal(1, "%m: request arrived with all %0d credits used", held);
          req_log.push_back(link_i.fwd.data);
          ret_q.push_back(serve(link_i.fwd.data));
          held++;
        end
        link_o.fwd.ready_and_rev <= 1'b0;
        if (held != 0 && (!req_backpressure || ($urandom_range(99) < fwd_free_pct))) begin
          link_o.fwd.ready_and_rev <= 1'b1;
          held--;
        end
        fwd_held <= held;
      end

      // Outgoing requests
      if (link_o.fwd.v & link_i.fwd.ready_and_rev) link_o.fwd.v <= 1'b0;
      if ((~link_o.fwd.v | link_i.fwd.ready_and_rev) && send_q.size() != 0 && go()) begin
        link_o.fwd.data <= send_q.pop_front();
        link_o.fwd.v    <= 1'b1;
      end

      // Outgoing responses
      if (in_rev_credits_p == 0) begin
        if (link_o.rev.v & link_i.rev.ready_and_rev) link_o.rev.v <= 1'b0;
        if ((~link_o.rev.v | link_i.rev.ready_and_rev) && ret_q.size() != 0 && go()) begin
          automatic int i = reorder_p ? $urandom_range(ret_q.size()-1) : 0;
          link_o.rev.data <= ret_q[i];
          link_o.rev.v    <= 1'b1;
          ret_q.delete(i);
        end
      end else begin
        if (link_i.rev.ready_and_rev) credits++;
        link_o.rev.v <= 1'b0;
        if (credits != 0 && ret_q.size() != 0 && go()) begin
          automatic int i = reorder_p ? $urandom_range(ret_q.size()-1) : 0;
          link_o.rev.data <= ret_q[i];
          link_o.rev.v    <= 1'b1;
          ret_q.delete(i);
          credits--;
        end
        rev_credits <= credits;
      end

      // Incoming responses
      // (always ready, or guaranteed space by the credits)
      if (link_i.rev.v) rsp_log.push_back(link_i.rev.data);
      if (out_rev_credit_p != 0) begin
        automatic int owed = credits_owed + (link_i.rev.v ? 1 : 0);
        link_o.rev.ready_and_rev <= 1'b0;
        if (owed != 0 && go()) begin
          link_o.rev.ready_and_rev <= 1'b1;
          owed--;
        end
        credits_owed <= owed;
      end
    end
  end

endmodule

`BSG_ABSTRACT_MODULE(bsg_nonsynth_manycore_node)
