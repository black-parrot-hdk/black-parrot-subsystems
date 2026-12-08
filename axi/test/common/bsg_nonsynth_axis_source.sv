// Nonsynthesizable AXI4-Stream source for testbenches.
//
// Tasks, called hierarchically from the testbench (e.g. source.post(...)):
//   post(data, keep, last)   queues a beat and returns at once
//   wait_idle()              waits until every queued beat has been accepted
//
// Queued beats go out in order. A beat stays on the bus, unchanged, until
// tready accepts it. With random_delay_p, tvalid waits a random number of
// cycles before each beat, so the sink sees idle cycles.
module bsg_nonsynth_axis_source
 #(parameter data_width_p = 32
   , parameter random_delay_p = 1
   , localparam keep_width_lp = data_width_p/8
   )
  (input                              clk_i
   , input                            reset_i

   , output logic                     tvalid_o
   , output logic [data_width_p-1:0]  tdata_o
   , output logic [keep_width_lp-1:0] tkeep_o
   , output logic                     tlast_o
   , input                            tready_i
   );

  logic [data_width_p-1:0]  data_q [$];
  logic [keep_width_lp-1:0] keep_q [$];
  logic                     last_q [$];

  int beats_posted = 0, beats_sent = 0;

  function automatic bit go();
    return (random_delay_p == 0) || ($urandom_range(3) != 0);
  endfunction

  always @(posedge clk_i) begin
    if (reset_i) begin
      tvalid_o <= 1'b0;
    end else begin
      if (tvalid_o & tready_i) begin
        tvalid_o   <= 1'b0;
        beats_sent <= beats_sent + 1;
      end
      if ((~tvalid_o | tready_i) && data_q.size() != 0 && go()) begin
        tdata_o  <= data_q.pop_front();
        tkeep_o  <= keep_q.pop_front();
        tlast_o  <= last_q.pop_front();
        tvalid_o <= 1'b1;
      end
    end
  end

  task automatic post(input logic [data_width_p-1:0] data
                      , input logic [keep_width_lp-1:0] keep = '1
                      , input logic last = 1'b1);
    data_q.push_back(data);
    keep_q.push_back(keep);
    last_q.push_back(last);
    beats_posted++;
  endtask

  task automatic wait_idle();
    while (beats_sent < beats_posted) @(posedge clk_i);
  endtask

endmodule
