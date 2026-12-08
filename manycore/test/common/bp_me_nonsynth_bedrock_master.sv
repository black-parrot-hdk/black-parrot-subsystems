// Nonsynthesizable BedRock stream master for testbenches: it drives a
// mem_fwd channel and takes the mem_rev channel.
//
// Tasks, called hierarchically from the testbench:
//   send(header, data)   queues one message: data holds its beats, low first,
//                        and every beat carries the same header (BedRock
//                        stream). A message without data is one beat with
//                        data[0] (or 0 if data is empty).
//   wait_beats(n)        waits until n mem_rev beats have arrived in all
//
// Every mem_rev beat is logged, in order, in rev_header_log and rev_data_log.
// With random_delay_p, valid and ready wait a random number of cycles; the
// run-time knobs fwd_backpressure and rev_backpressure turn that off or on
// per channel.
//
// fill(data, size) replicates a value narrower than the bus across it, as
// BlackParrot does for messages smaller than bedrock_fill_width_p.

`include "bp_common_defines.svh"

module bp_me_nonsynth_bedrock_master
 import bp_common_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_default_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_bedrock_if_widths(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p)
   , parameter random_delay_p = 1
   )
  (input                                        clk_i
   , input                                      reset_i

   , output logic [mem_fwd_header_width_lp-1:0] mem_fwd_header_o
   , output logic [bedrock_fill_width_p-1:0]    mem_fwd_data_o
   , output logic                               mem_fwd_v_o
   , input                                      mem_fwd_ready_and_i

   , input [mem_rev_header_width_lp-1:0]        mem_rev_header_i
   , input [bedrock_fill_width_p-1:0]           mem_rev_data_i
   , input                                      mem_rev_v_i
   , output logic                               mem_rev_ready_and_o
   );

  `declare_bp_bedrock_if(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p);

  bit fwd_backpressure = (random_delay_p != 0);
  bit rev_backpressure = (random_delay_p != 0);

  function automatic bit go(bit backpressure);
    return !backpressure || ($urandom_range(3) != 0);
  endfunction

  logic [mem_fwd_header_width_lp-1:0] header_q [$];
  logic [bedrock_fill_width_p-1:0]    data_q [$];

  bp_bedrock_mem_rev_header_s      rev_header_log [$];
  logic [bedrock_fill_width_p-1:0] rev_data_log [$];

  function automatic logic [bedrock_fill_width_p-1:0] fill(logic [bedrock_fill_width_p-1:0] d
                                                          , bp_bedrock_msg_size_e size);
    automatic int bits = 8 << size;
    automatic logic [bedrock_fill_width_p-1:0] r;
    if (bits >= bedrock_fill_width_p) return d;
    for (int i = 0; i < bedrock_fill_width_p; i++) r[i] = d[i % bits];
    return r;
  endfunction

  task automatic send(input bp_bedrock_mem_fwd_header_s header
                      , input logic [bedrock_fill_width_p-1:0] data [$]);
    if (data.size() == 0) begin
      header_q.push_back(header);
      data_q.push_back('0);
    end
    foreach (data[i]) begin
      header_q.push_back(header);
      data_q.push_back(data[i]);
    end
  endtask

  task automatic wait_beats(input int n);
    while (rev_header_log.size() < n) @(posedge clk_i);
  endtask

  always @(posedge clk_i) begin
    if (reset_i) begin
      mem_fwd_v_o <= 1'b0;
      mem_rev_ready_and_o <= 1'b0;
    end else begin
      if (mem_fwd_v_o & mem_fwd_ready_and_i) mem_fwd_v_o <= 1'b0;
      if ((~mem_fwd_v_o | mem_fwd_ready_and_i) && header_q.size() != 0 && go(fwd_backpressure)) begin
        mem_fwd_header_o <= header_q.pop_front();
        mem_fwd_data_o   <= data_q.pop_front();
        mem_fwd_v_o      <= 1'b1;
      end

      if (mem_rev_v_i & mem_rev_ready_and_o) begin
        rev_header_log.push_back(mem_rev_header_i);
        rev_data_log.push_back(mem_rev_data_i);
      end
      mem_rev_ready_and_o <= go(rev_backpressure);
    end
  end

endmodule
