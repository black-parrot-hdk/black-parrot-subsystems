// Nonsynthesizable BedRock monitor for testbenches: watches one mem_fwd/mem_rev
// stream pair and logs every beat that is accepted, driving nothing.
//
// Logs, in order (one entry per beat, as bp_nonsynth_bedrock_mem and
// bp_nonsynth_bedrock_master keep them):
//   fwd_header_log, fwd_data_log   each mem_fwd beat
//   rev_header_log, rev_data_log   each mem_rev beat
// So a testbench can check what a block put on a link between two others.
`include "bp_common_defines.svh"
`include "bp_me_defines.svh"

module bp_nonsynth_bedrock_monitor
 import bp_common_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_default_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_bedrock_if_widths(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p)
   )
  (input                                 clk_i
   , input                               reset_i

   , input [mem_fwd_header_width_lp-1:0] mem_fwd_header_i
   , input [bedrock_fill_width_p-1:0]    mem_fwd_data_i
   , input                               mem_fwd_v_i
   , input                               mem_fwd_ready_and_i

   , input [mem_rev_header_width_lp-1:0] mem_rev_header_i
   , input [bedrock_fill_width_p-1:0]    mem_rev_data_i
   , input                               mem_rev_v_i
   , input                               mem_rev_ready_and_i
   );

  logic [mem_fwd_header_width_lp-1:0] fwd_header_log [$];
  logic [bedrock_fill_width_p-1:0]    fwd_data_log [$];
  logic [mem_rev_header_width_lp-1:0] rev_header_log [$];
  logic [bedrock_fill_width_p-1:0]    rev_data_log [$];

  always @(posedge clk_i)
    if (!reset_i) begin
      if (mem_fwd_v_i & mem_fwd_ready_and_i) begin
        fwd_header_log.push_back(mem_fwd_header_i);
        fwd_data_log.push_back(mem_fwd_data_i);
      end
      if (mem_rev_v_i & mem_rev_ready_and_i) begin
        rev_header_log.push_back(mem_rev_header_i);
        rev_data_log.push_back(mem_rev_data_i);
      end
    end

endmodule
