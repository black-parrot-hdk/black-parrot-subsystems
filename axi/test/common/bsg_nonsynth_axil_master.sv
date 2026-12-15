// Nonsynthesizable AXI4-Lite master for testbenches.
//
// Tasks, called hierarchically from the testbench (e.g. master.write(...)):
//   write(addr, data, strb, resp)   one write; returns when its response arrives
//   read(addr, data, resp)          one read; returns its data and response
//   post_write(addr, data, strb)    queues a write and returns at once
//   post_read(addr)                 queues a read and returns at once
//   post_write_idx(..., idx)        as post_write/post_read, also returning the
//   post_read_idx(addr, idx)          index of the response in the logs below
//   wait_idle()                     waits until every queued transaction is done
//
// Queued transactions issue in order, at most max_outstanding_p of each kind
// at a time. Responses are logged in order in bresp_log, rdata_log and
// rresp_log. With random_delay_p, valid and ready wait a random number of
// cycles, so the DUT sees backpressure and idle cycles on every channel.
module bsg_nonsynth_axil_master
 #(parameter addr_width_p = 32
   , parameter data_width_p = 32
   , parameter random_delay_p = 1
   , parameter max_outstanding_p = 4
   , localparam strb_width_lp = data_width_p/8
   )
  (input                              clk_i
   , input                            reset_i

   , output logic [addr_width_p-1:0]  awaddr_o
   , output logic [2:0]               awprot_o
   , output logic                     awvalid_o
   , input                            awready_i

   , output logic [data_width_p-1:0]  wdata_o
   , output logic [strb_width_lp-1:0] wstrb_o
   , output logic                     wvalid_o
   , input                            wready_i

   , input [1:0]                      bresp_i
   , input                            bvalid_i
   , output logic                     bready_o

   , output logic [addr_width_p-1:0]  araddr_o
   , output logic [2:0]               arprot_o
   , output logic                     arvalid_o
   , input                            arready_i

   , input [data_width_p-1:0]         rdata_i
   , input [1:0]                      rresp_i
   , input                            rvalid_i
   , output logic                     rready_o
   );

  // Pending channel beats
  logic [addr_width_p-1:0]  aw_q [$];
  logic [data_width_p-1:0]  w_data_q [$];
  logic [strb_width_lp-1:0] w_strb_q [$];
  logic [addr_width_p-1:0]  ar_q [$];

  // Response logs, in order
  logic [1:0]              bresp_log [$];
  logic [data_width_p-1:0] rdata_log [$];
  logic [1:0]              rresp_log [$];

  int writes_posted = 0, reads_posted = 0;

  function automatic bit go();
    return (random_delay_p == 0) || ($urandom_range(3) != 0);
  endfunction

  assign awprot_o = 3'b000;
  assign arprot_o = 3'b000;

  always @(posedge clk_i) begin
    if (reset_i) begin
      awvalid_o <= 1'b0;
      wvalid_o  <= 1'b0;
      arvalid_o <= 1'b0;
      bready_o  <= 1'b0;
      rready_o  <= 1'b0;
    end else begin
      if (awvalid_o & awready_i) awvalid_o <= 1'b0;
      if ((~awvalid_o | awready_i) && aw_q.size() != 0 && go()) begin
        awaddr_o  <= aw_q.pop_front();
        awvalid_o <= 1'b1;
      end

      if (wvalid_o & wready_i) wvalid_o <= 1'b0;
      if ((~wvalid_o | wready_i) && w_data_q.size() != 0 && go()) begin
        wdata_o  <= w_data_q.pop_front();
        wstrb_o  <= w_strb_q.pop_front();
        wvalid_o <= 1'b1;
      end

      if (arvalid_o & arready_i) arvalid_o <= 1'b0;
      if ((~arvalid_o | arready_i) && ar_q.size() != 0 && go()) begin
        araddr_o  <= ar_q.pop_front();
        arvalid_o <= 1'b1;
      end

      if (bvalid_i & bready_o) bresp_log.push_back(bresp_i);
      if (rvalid_i & rready_o) begin
        rdata_log.push_back(rdata_i);
        rresp_log.push_back(rresp_i);
      end
      bready_o <= go();
      rready_o <= go();
    end
  end

  task automatic post_write(input logic [addr_width_p-1:0] addr
                            , input logic [data_width_p-1:0] data
                            , input logic [strb_width_lp-1:0] strb = '1);
    while (writes_posted - bresp_log.size() >= max_outstanding_p) @(posedge clk_i);
    aw_q.push_back(addr);
    w_data_q.push_back(data);
    w_strb_q.push_back(strb);
    writes_posted++;
  endtask

  task automatic post_read(input logic [addr_width_p-1:0] addr);
    while (reads_posted - rdata_log.size() >= max_outstanding_p) @(posedge clk_i);
    ar_q.push_back(addr);
    reads_posted++;
  endtask

  // As post_write and post_read, also returning the transaction's index in
  // bresp_log / rdata_log. The index is taken once the transaction is queued,
  // so several testbench threads can share the master.
  task automatic post_write_idx(input logic [addr_width_p-1:0] addr
                                , input logic [data_width_p-1:0] data
                                , input logic [strb_width_lp-1:0] strb
                                , output int idx);
    while (writes_posted - bresp_log.size() >= max_outstanding_p) @(posedge clk_i);
    idx = writes_posted;
    post_write(addr, data, strb);
  endtask

  task automatic post_read_idx(input logic [addr_width_p-1:0] addr, output int idx);
    while (reads_posted - rdata_log.size() >= max_outstanding_p) @(posedge clk_i);
    idx = reads_posted;
    post_read(addr);
  endtask

  task automatic write(input logic [addr_width_p-1:0] addr
                       , input logic [data_width_p-1:0] data
                       , input logic [strb_width_lp-1:0] strb = '1
                       , output logic [1:0] resp);
    int idx;
    post_write_idx(addr, data, strb, idx);
    while (bresp_log.size() <= idx) @(posedge clk_i);
    resp = bresp_log[idx];
  endtask

  task automatic read(input logic [addr_width_p-1:0] addr
                      , output logic [data_width_p-1:0] data
                      , output logic [1:0] resp);
    int idx;
    post_read_idx(addr, idx);
    while (rdata_log.size() <= idx) @(posedge clk_i);
    data = rdata_log[idx];
    resp = rresp_log[idx];
  endtask

  task automatic wait_idle();
    while (bresp_log.size() < writes_posted || rdata_log.size() < reads_posted) @(posedge clk_i);
  endtask

endmodule
