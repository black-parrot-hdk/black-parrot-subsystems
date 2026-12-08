// Nonsynthesizable AXI4-Stream sink for testbenches.
//
// Every accepted beat is logged in order (tdata_log, tkeep_log, tlast_log)
// for the testbench to check. With random_delay_p, tready is deasserted on
// random cycles, so the source sees backpressure. The sink also checks the
// stream protocol: once tvalid is high it must stay high, with tdata, tkeep
// and tlast unchanged, until tready accepts the beat.
module bsg_nonsynth_axis_sink
 #(parameter data_width_p = 32
   , parameter random_delay_p = 1
   , localparam keep_width_lp = data_width_p/8
   )
  (input                              clk_i
   , input                            reset_i

   , input                            tvalid_i
   , input [data_width_p-1:0]         tdata_i
   , input [keep_width_lp-1:0]        tkeep_i
   , input                            tlast_i
   , output logic                     tready_o
   );

  logic [data_width_p-1:0]  tdata_log [$];
  logic [keep_width_lp-1:0] tkeep_log [$];
  logic                     tlast_log [$];

  // The beat that was offered but not accepted last cycle
  logic                     stalled_r;
  logic [data_width_p-1:0]  stalled_data_r;
  logic [keep_width_lp-1:0] stalled_keep_r;
  logic                     stalled_last_r;

  function automatic bit go();
    return (random_delay_p == 0) || ($urandom_range(3) != 0);
  endfunction

  always @(posedge clk_i) begin
    if (reset_i) begin
      tready_o  <= 1'b0;
      stalled_r <= 1'b0;
    end else begin
      if (stalled_r) begin
        if (tvalid_i !== 1'b1)
          $fatal(1, "%m: tvalid dropped before its beat was accepted");
        if (tdata_i !== stalled_data_r || tkeep_i !== stalled_keep_r || tlast_i !== stalled_last_r)
          $fatal(1, "%m: beat changed before it was accepted (%h/%h/%b -> %h/%h/%b)",
                 stalled_data_r, stalled_keep_r, stalled_last_r, tdata_i, tkeep_i, tlast_i);
      end
      if (tvalid_i & tready_o) begin
        tdata_log.push_back(tdata_i);
        tkeep_log.push_back(tkeep_i);
        tlast_log.push_back(tlast_i);
      end
      stalled_r      <= tvalid_i & ~tready_o;
      stalled_data_r <= tdata_i;
      stalled_keep_r <= tkeep_i;
      stalled_last_r <= tlast_i;
      tready_o       <= go();
    end
  end

endmodule
