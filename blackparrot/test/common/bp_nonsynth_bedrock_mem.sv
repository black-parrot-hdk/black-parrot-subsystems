// Nonsynthesizable BedRock memory for testbenches: a sparse byte memory on a
// mem_fwd/mem_rev stream pair (the side a BlackParrot memory or device sits on).
//
// Each mem_fwd beat is one whole message (size up to bedrock_fill_width_p);
// e_bedrock_mem_wr and e_bedrock_mem_rd are supported. Data follows the
// BedRock convention: a message's bytes start at the LSB of the data bus (a
// sender may replicate them across the bus). A write stores its 2^size bytes
// at addr..addr+2^size-1; a read returns them, replicated across the bus, with
// init_byte(a) for bytes never written. Every message is answered in order on
// mem_rev with the request's header; a write takes effect when its response
// is sent. With random_delay_p, ready and valid wait a random number of
// cycles. Every accepted message is logged (fwd_header_log, fwd_data_log), so
// a testbench can check the translation that produced it.
`include "bp_common_defines.svh"
`include "bp_me_defines.svh"

module bp_nonsynth_bedrock_mem
 import bp_common_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_default_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_bedrock_if_widths(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p)

   , parameter random_delay_p = 1
   , parameter max_pending_p  = 4
   )
  (input                                        clk_i
   , input                                      reset_i

   , input [mem_fwd_header_width_lp-1:0]        mem_fwd_header_i
   , input [bedrock_fill_width_p-1:0]           mem_fwd_data_i
   , input                                      mem_fwd_v_i
   , output logic                               mem_fwd_ready_and_o

   , output logic [mem_rev_header_width_lp-1:0] mem_rev_header_o
   , output logic [bedrock_fill_width_p-1:0]    mem_rev_data_o
   , output logic                               mem_rev_v_o
   , input                                      mem_rev_ready_and_i
   );

  `declare_bp_bedrock_if(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p);

  localparam fill_bytes_lp = bedrock_fill_width_p/8;

  logic [7:0] mem [logic [paddr_width_p-1:0]];

  bp_bedrock_mem_fwd_header_s       header_q [$];
  logic [bedrock_fill_width_p-1:0]  data_q [$];

  logic [mem_fwd_header_width_lp-1:0] fwd_header_log [$];
  logic [bedrock_fill_width_p-1:0]    fwd_data_log [$];

  function automatic bit go();
    return (random_delay_p == 0) || ($urandom_range(3) != 0);
  endfunction

  // Data for a byte that was never written: distinct for nearby addresses
  function automatic logic [7:0] init_byte(logic [paddr_width_p-1:0] addr);
    return 8'(addr) ^ 8'(addr >> 8) ^ 8'(addr >> 16) ^ 8'(addr >> 24) ^ 8'ha5;
  endfunction

  function automatic logic [7:0] load_byte(logic [paddr_width_p-1:0] addr);
    return mem.exists(addr) ? mem[addr] : init_byte(addr);
  endfunction

  always @(posedge clk_i) begin
    if (reset_i) begin
      mem_fwd_ready_and_o <= 1'b0;
      mem_rev_v_o         <= 1'b0;
    end else begin
      if (mem_fwd_v_i & mem_fwd_ready_and_o) begin
        automatic bp_bedrock_mem_fwd_header_s h = mem_fwd_header_i;
        if (!(h.msg_type.fwd inside {e_bedrock_mem_rd, e_bedrock_mem_wr}))
          $fatal(1, "%m: unsupported mem_fwd msg_type %b", h.msg_type);
        if ((1 << h.size) > fill_bytes_lp)
          $fatal(1, "%m: mem_fwd size %0d is wider than one beat", h.size);
        header_q.push_back(h);
        data_q.push_back(mem_fwd_data_i);
        fwd_header_log.push_back(mem_fwd_header_i);
        fwd_data_log.push_back(mem_fwd_data_i);
      end

      if (mem_rev_v_o & mem_rev_ready_and_i) mem_rev_v_o <= 1'b0;
      if ((~mem_rev_v_o | mem_rev_ready_and_i) && header_q.size() != 0 && go()) begin
        automatic bp_bedrock_mem_fwd_header_s       h = header_q.pop_front();
        automatic logic [bedrock_fill_width_p-1:0]  d = data_q.pop_front();
        automatic int                               n = 1 << h.size;
        automatic logic [bedrock_fill_width_p-1:0]  r = '0;
        if (h.msg_type.fwd == e_bedrock_mem_wr)
          for (int i = 0; i < n; i++)
            mem[h.addr+i] = d[8*i+:8];
        else
          for (int i = 0; i < fill_bytes_lp; i++)
            r[8*i+:8] = load_byte(h.addr + (i % n));
        mem_rev_header_o <= h;
        mem_rev_data_o   <= r;
        mem_rev_v_o      <= 1'b1;
      end

      mem_fwd_ready_and_o <= (header_q.size() < max_pending_p) && go();
    end
  end

endmodule
