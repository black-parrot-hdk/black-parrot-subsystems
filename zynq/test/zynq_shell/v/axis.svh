// fifo_top (bsg_axis_fifo): a store-and-forward packet buffer. Random packets
// of 1 to axis_max_els_lp beats go in from a source with random idle cycles
// and come out to a sink with random backpressure; every beat must come out
// in order with its tdata, and tlast on exactly the last beat of each packet.
// No beat of a packet may come out before that packet's last beat went in.
//
// The FIFO doesn't store tkeep (it drives m_axis_tkeep = '1), so the source
// sends full beats and the test checks tkeep is all ones. It holds at most
// axis_max_els_lp beats, so longer packets would deadlock it and aren't sent.

localparam axis_max_els_lp  = 128; // bsg_axis_fifo's buffer depth
localparam axis_num_pkts_lp = 300;

// Store and forward: count whole packets in and out
int axis_pkts_in = 0, axis_pkts_out = 0;
always_ff @(posedge clk) if (!reset) begin
  if (s_tvalid & s_tready & s_tlast) axis_pkts_in <= axis_pkts_in + 1;
  if (m_tvalid & m_tready) begin
    if (axis_pkts_out >= axis_pkts_in)
      $fatal(1, "axis fifo: a beat of packet %0d came out before its last beat went in", axis_pkts_out);
    if (m_tlast) axis_pkts_out <= axis_pkts_out + 1;
  end
end

task automatic axis_test();
  automatic data_t exp_data [$];
  automatic logic  exp_last [$];
  for (int p = 0; p < axis_num_pkts_lp; p++) begin
    automatic int len = (p == 0) ? 1 : (p == 1) ? axis_max_els_lp
                      : ($urandom_range(3) == 0) ? $urandom_range(axis_max_els_lp, 1) : $urandom_range(8, 1);
    for (int b = 0; b < len; b++) begin
      automatic data_t d = $urandom();
      automatic logic l = (b == len-1);
      axis_source.post(d, '1, l);
      exp_data.push_back(d);
      exp_last.push_back(l);
    end
  end
  axis_source.wait_idle();
  while (axis_sink.tdata_log.size() < exp_data.size()) @(posedge clk);
  repeat (20) @(posedge clk);
  if (axis_sink.tdata_log.size() != exp_data.size())
    $fatal(1, "axis fifo: %0d beats in, %0d out", exp_data.size(), axis_sink.tdata_log.size());
  foreach (exp_data[i]) begin
    if (axis_sink.tdata_log[i] !== exp_data[i])
      $fatal(1, "axis fifo: beat %0d: tdata %h, expected %h", i, axis_sink.tdata_log[i], exp_data[i]);
    if (axis_sink.tlast_log[i] !== exp_last[i])
      $fatal(1, "axis fifo: beat %0d: tlast %b, expected %b", i, axis_sink.tlast_log[i], exp_last[i]);
    if (axis_sink.tkeep_log[i] !== '1)
      $fatal(1, "axis fifo: beat %0d: tkeep %h, expected all ones", i, axis_sink.tkeep_log[i]);
  end
  if (axis_pkts_out != axis_num_pkts_lp)
    $fatal(1, "axis fifo: %0d packets out, expected %0d", axis_pkts_out, axis_num_pkts_lp);
  $display("[PASS] fifo_top: %0d packets, %0d beats", axis_num_pkts_lp, exp_data.size());
endtask
