// Nonsynthesizable AXI4-Lite monitor for testbenches: watches one port and
// logs its traffic, driving nothing.
//
// Logs, in order (the request logs as bsg_nonsynth_axil_mem keeps them, so a
// check written against a memory BFM's logs works on a monitor's):
//   w_addr_log, w_data_log, w_strb_log   each write, once both its address
//                                        and data beats have been accepted
//   w_cycle_log                          the cycle its address was accepted
//   r_addr_log, r_cycle_log              each read address, as accepted
//   bresp_log, rdata_log, rresp_log      each response, as accepted
// cycle counts clk_i edges from the first cycle out of reset.
//
// It also checks the handshake rules: once valid is high it stays high, with
// its payload unchanged, until ready accepts it.
module bsg_nonsynth_axil_monitor
 #(parameter addr_width_p = 32
   , parameter data_width_p = 32
   , parameter string name_p = "axil"
   , localparam strb_width_lp = data_width_p/8
   )
  (input                         clk_i
   , input                       reset_i

   , input [addr_width_p-1:0]    awaddr_i
   , input                       awvalid_i
   , input                       awready_i
   , input [data_width_p-1:0]    wdata_i
   , input [strb_width_lp-1:0]   wstrb_i
   , input                       wvalid_i
   , input                       wready_i
   , input [1:0]                 bresp_i
   , input                       bvalid_i
   , input                       bready_i
   , input [addr_width_p-1:0]    araddr_i
   , input                       arvalid_i
   , input                       arready_i
   , input [data_width_p-1:0]    rdata_i
   , input [1:0]                 rresp_i
   , input                       rvalid_i
   , input                       rready_i
   );

  logic [addr_width_p-1:0]  w_addr_log [$];
  logic [data_width_p-1:0]  w_data_log [$];
  logic [strb_width_lp-1:0] w_strb_log [$];
  int                       w_cycle_log [$];
  logic [addr_width_p-1:0]  r_addr_log [$];
  int                       r_cycle_log [$];
  logic [1:0]               bresp_log [$];
  logic [data_width_p-1:0]  rdata_log [$];
  logic [1:0]               rresp_log [$];

  int cycle = 0;

  // Beats accepted but not yet paired
  logic [addr_width_p-1:0]  aw_q [$];
  int                       aw_cycle_q [$];
  logic [data_width_p-1:0]  w_data_q [$];
  logic [strb_width_lp-1:0] w_strb_q [$];

  // Last cycle's state, for the handshake rules
  logic awvalid_r, wvalid_r, bvalid_r, arvalid_r, rvalid_r;
  logic awready_r, wready_r, bready_r, arready_r, rready_r;
  logic [addr_width_p-1:0]  awaddr_r, araddr_r;
  logic [data_width_p-1:0]  wdata_r, rdata_r;
  logic [strb_width_lp-1:0] wstrb_r;
  logic [1:0]               bresp_r, rresp_r;

  always @(posedge clk_i) begin
    if (reset_i) begin
      cycle <= 0;
      {awvalid_r, wvalid_r, bvalid_r, arvalid_r, rvalid_r} <= '0;
    end else begin
      cycle <= cycle + 1;

      if (awvalid_r & ~awready_r & (~awvalid_i || awaddr_i !== awaddr_r))
        $fatal(1, "%s: AW changed or dropped before it was accepted", name_p);
      if (wvalid_r & ~wready_r & (~wvalid_i || wdata_i !== wdata_r || wstrb_i !== wstrb_r))
        $fatal(1, "%s: W changed or dropped before it was accepted", name_p);
      if (bvalid_r & ~bready_r & (~bvalid_i || bresp_i !== bresp_r))
        $fatal(1, "%s: B changed or dropped before it was accepted", name_p);
      if (arvalid_r & ~arready_r & (~arvalid_i || araddr_i !== araddr_r))
        $fatal(1, "%s: AR changed or dropped before it was accepted", name_p);
      if (rvalid_r & ~rready_r & (~rvalid_i || rdata_i !== rdata_r || rresp_i !== rresp_r))
        $fatal(1, "%s: R changed or dropped before it was accepted", name_p);

      if (awvalid_i & awready_i) begin
        aw_q.push_back(awaddr_i);
        aw_cycle_q.push_back(cycle);
      end
      if (wvalid_i & wready_i) begin
        w_data_q.push_back(wdata_i);
        w_strb_q.push_back(wstrb_i);
      end
      while (aw_q.size() != 0 && w_data_q.size() != 0) begin
        w_addr_log.push_back(aw_q.pop_front());
        w_cycle_log.push_back(aw_cycle_q.pop_front());
        w_data_log.push_back(w_data_q.pop_front());
        w_strb_log.push_back(w_strb_q.pop_front());
      end
      if (arvalid_i & arready_i) begin
        r_addr_log.push_back(araddr_i);
        r_cycle_log.push_back(cycle);
      end
      if (bvalid_i & bready_i) bresp_log.push_back(bresp_i);
      if (rvalid_i & rready_i) begin
        rdata_log.push_back(rdata_i);
        rresp_log.push_back(rresp_i);
      end

      {awvalid_r, wvalid_r, bvalid_r, arvalid_r, rvalid_r} <= {awvalid_i, wvalid_i, bvalid_i, arvalid_i, rvalid_i};
      {awready_r, wready_r, bready_r, arready_r, rready_r} <= {awready_i, wready_i, bready_i, arready_i, rready_i};
      awaddr_r <= awaddr_i;
      araddr_r <= araddr_i;
      wdata_r  <= wdata_i;
      wstrb_r  <= wstrb_i;
      rdata_r  <= rdata_i;
      bresp_r  <= bresp_i;
      rresp_r  <= rresp_i;
    end
  end

endmodule
