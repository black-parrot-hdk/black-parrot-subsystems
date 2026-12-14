// Nonsynthesizable BedRock requester for testbenches: drives mem_fwd and
// collects mem_rev (the side a BlackParrot cache engine or I/O master sits on).
//
// Tasks, called hierarchically from the testbench (e.g. master.post(...)):
//   post(header, data)   queues one single-beat mem_fwd message, returns at once
//   wait_idle()          waits until every queued message has its response
//
// Queued messages go out in order, at most max_outstanding_p without a
// response. Responses are logged in arrival order in rev_header_log and
// rev_data_log (a DUT may answer out of order; match them by header). With
// random_delay_p, valid and ready wait a random number of cycles. While no
// message is offered, header and data carry random values (idle_junk_p = 1),
// so a DUT that looks at them without valid is caught, or hold the last
// message (idle_junk_p = 0), as many real senders do.
`include "bp_common_defines.svh"
`include "bp_me_defines.svh"

module bp_nonsynth_bedrock_master
 import bp_common_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_default_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_bedrock_if_widths(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p)

   , parameter random_delay_p    = 1
   , parameter max_outstanding_p = 4
   , parameter idle_junk_p       = 1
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

  logic [mem_fwd_header_width_lp-1:0] header_q [$];
  logic [bedrock_fill_width_p-1:0]    data_q [$];

  logic [mem_rev_header_width_lp-1:0] rev_header_log [$];
  logic [bedrock_fill_width_p-1:0]    rev_data_log [$];

  int posted = 0;

  function automatic bit go();
    return (random_delay_p == 0) || ($urandom_range(3) != 0);
  endfunction

  function automatic logic [mem_fwd_header_width_lp+bedrock_fill_width_p-1:0] junk();
    logic [mem_fwd_header_width_lp+bedrock_fill_width_p-1:0] r;
    for (int i = 0; i < $bits(r); i += 32)
      r[i+:32] = $urandom();
    return r;
  endfunction

  always @(posedge clk_i) begin
    if (reset_i) begin
      mem_fwd_v_o         <= 1'b0;
      mem_rev_ready_and_o <= 1'b0;
      {mem_fwd_header_o, mem_fwd_data_o} <= junk();
    end else begin
      if (mem_fwd_v_o & mem_fwd_ready_and_i) begin
        mem_fwd_v_o <= 1'b0;
        if (idle_junk_p) {mem_fwd_header_o, mem_fwd_data_o} <= junk();
      end
      if ((~mem_fwd_v_o | mem_fwd_ready_and_i) && header_q.size() != 0 && go()) begin
        mem_fwd_header_o <= header_q.pop_front();
        mem_fwd_data_o   <= data_q.pop_front();
        mem_fwd_v_o      <= 1'b1;
      end

      if (mem_rev_v_i & mem_rev_ready_and_o) begin
        rev_header_log.push_back(mem_rev_header_i);
        rev_data_log.push_back(mem_rev_data_i);
      end
      mem_rev_ready_and_o <= go();
    end
  end

  task automatic post(input logic [mem_fwd_header_width_lp-1:0] header
                      , input logic [bedrock_fill_width_p-1:0] data);
    while (posted - rev_header_log.size() >= max_outstanding_p) @(posedge clk_i);
    header_q.push_back(header);
    data_q.push_back(data);
    posted++;
  endtask

  task automatic wait_idle();
    while (rev_header_log.size() < posted) @(posedge clk_i);
  endtask

endmodule
