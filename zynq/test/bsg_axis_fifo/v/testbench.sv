// bsg_axis_fifo: a store-and-forward packet buffer. Random packets of 1 to
// max_els_lp beats go in from a source with random idle cycles and come out
// to a sink with random backpressure; every beat must come out in order with
// its tdata, and tlast on exactly the last beat of each packet. No beat of a
// packet may come out before that packet's last beat went in.
//
// The FIFO doesn't store tkeep (it drives m_axis_tkeep_o = '1), so the
// source sends full beats and the test checks tkeep is all ones. It holds at
// most max_els_lp beats, so longer packets would deadlock it and aren't sent.

module testbench;

  localparam data_width_lp = 32;
  localparam keep_width_lp = data_width_lp/8;
  localparam max_els_lp    = 128; // bsg_axis_fifo's buffer depth
  localparam num_pkts_lp   = 300;

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  logic s_tvalid, s_tready, s_tlast, m_tvalid, m_tready, m_tlast;
  logic [data_width_lp-1:0] s_tdata, m_tdata;
  logic [keep_width_lp-1:0] s_tkeep, m_tkeep;

  bsg_axis_fifo
   #(.C_S00_AXI_DATA_WIDTH(data_width_lp))
   dut
    (.clk_i(clk), .reset_i(reset)
     ,.s_axis_tvalid_i(s_tvalid), .s_axis_tdata_i(s_tdata), .s_axis_tkeep_i(s_tkeep)
     ,.s_axis_tlast_i(s_tlast), .s_axis_tready_o(s_tready)
     ,.m_axis_tvalid_o(m_tvalid), .m_axis_tdata_o(m_tdata), .m_axis_tkeep_o(m_tkeep)
     ,.m_axis_tlast_o(m_tlast), .m_axis_tready_i(m_tready)
     );

  bsg_nonsynth_axis_source
   #(.data_width_p(data_width_lp))
   source
    (.clk_i(clk), .reset_i(reset)
     ,.tvalid_o(s_tvalid), .tdata_o(s_tdata), .tkeep_o(s_tkeep), .tlast_o(s_tlast)
     ,.tready_i(s_tready)
     );

  bsg_nonsynth_axis_sink
   #(.data_width_p(data_width_lp))
   sink
    (.clk_i(clk), .reset_i(reset)
     ,.tvalid_i(m_tvalid), .tdata_i(m_tdata), .tkeep_i(m_tkeep), .tlast_i(m_tlast)
     ,.tready_o(m_tready)
     );

  // Store and forward: count whole packets in and out
  int pkts_in = 0, pkts_out = 0;
  always_ff @(posedge clk) if (!reset) begin
    if (s_tvalid & s_tready & s_tlast) pkts_in <= pkts_in + 1;
    if (m_tvalid & m_tready) begin
      if (pkts_out >= pkts_in)
        $fatal(1, "a beat of packet %0d came out before its last beat went in", pkts_out);
      if (m_tlast) pkts_out <= pkts_out + 1;
    end
  end

  logic [data_width_lp-1:0] exp_data [$];
  logic                     exp_last [$];

  initial begin
    repeat (5) @(posedge clk);
    reset = 1'b0;

    for (int p = 0; p < num_pkts_lp; p++) begin
      automatic int len = (p == 0) ? 1 : (p == 1) ? max_els_lp
                        : ($urandom_range(3) == 0) ? $urandom_range(max_els_lp, 1) : $urandom_range(8, 1);
      for (int b = 0; b < len; b++) begin
        automatic logic [data_width_lp-1:0] d = $urandom();
        automatic logic l = (b == len-1);
        source.post(d, '1, l);
        exp_data.push_back(d);
        exp_last.push_back(l);
      end
    end
    source.wait_idle();
    while (sink.tdata_log.size() < exp_data.size()) @(posedge clk);
    repeat (20) @(posedge clk);

    if (sink.tdata_log.size() != exp_data.size())
      $fatal(1, "%0d beats in, %0d out", exp_data.size(), sink.tdata_log.size());
    foreach (exp_data[i]) begin
      if (sink.tdata_log[i] !== exp_data[i])
        $fatal(1, "beat %0d: tdata %h, expected %h", i, sink.tdata_log[i], exp_data[i]);
      if (sink.tlast_log[i] !== exp_last[i])
        $fatal(1, "beat %0d: tlast %b, expected %b", i, sink.tlast_log[i], exp_last[i]);
      if (sink.tkeep_log[i] !== '1)
        $fatal(1, "beat %0d: tkeep %h, expected all ones", i, sink.tkeep_log[i]);
    end
    if (pkts_out != num_pkts_lp)
      $fatal(1, "%0d packets out, expected %0d", pkts_out, num_pkts_lp);

    $display("[PASS] bsg_axis_fifo: %0d packets, %0d beats", num_pkts_lp, exp_data.size());
    $finish;
  end

  initial begin
    #10ms;
    $fatal(1, "timed out");
  end

endmodule
