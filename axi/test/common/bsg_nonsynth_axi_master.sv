// Nonsynthesizable AXI4 manager for testbenches: bursts of any length, size
// and type (INCR, WRAP, FIXED), each with its own ID.
//
// Tasks, called hierarchically from the testbench (e.g. master.post_write(...)):
//   post_write(addr, id, len, size, burst, data, strb)
//                         queues a burst of len+1 beats (data and strb hold
//                         one entry per beat, in the beat's byte lanes) and
//                         returns at once
//   post_read(addr, id, len, size, burst)
//                         queues a burst read and returns at once
//   wait_idle()           waits until every queued burst has its response
//
// Queued bursts issue in order, at most max_outstanding_p writes and as many
// reads at a time. A write's beats are queued with its address, but W runs
// independently of AW, so data can lead its address, as AXI allows.
// Responses are logged in order: one b_log entry per write burst, one r_log
// entry per read beat. With random_delay_p, valid and ready wait a random
// number of cycles on every channel.
module bsg_nonsynth_axi_master
 #(parameter addr_width_p = 32
   , parameter data_width_p = 64
   , parameter id_width_p = 4
   , parameter random_delay_p = 1
   , parameter max_outstanding_p = 4
   , localparam strb_width_lp = data_width_p/8
   )
  (input                              clk_i
   , input                            reset_i

   , output logic [id_width_p-1:0]    awid_o
   , output logic [addr_width_p-1:0]  awaddr_o
   , output logic [7:0]               awlen_o
   , output logic [2:0]               awsize_o
   , output logic [1:0]               awburst_o
   , output logic                     awlock_o
   , output logic [3:0]               awcache_o
   , output logic [2:0]               awprot_o
   , output logic [3:0]               awqos_o
   , output logic [3:0]               awregion_o
   , output logic                     awvalid_o
   , input                            awready_i

   , output logic [data_width_p-1:0]  wdata_o
   , output logic [strb_width_lp-1:0] wstrb_o
   , output logic                     wlast_o
   , output logic                     wvalid_o
   , input                            wready_i

   , input [id_width_p-1:0]           bid_i
   , input [1:0]                      bresp_i
   , input                            bvalid_i
   , output logic                     bready_o

   , output logic [id_width_p-1:0]    arid_o
   , output logic [addr_width_p-1:0]  araddr_o
   , output logic [7:0]               arlen_o
   , output logic [2:0]               arsize_o
   , output logic [1:0]               arburst_o
   , output logic                     arlock_o
   , output logic [3:0]               arcache_o
   , output logic [2:0]               arprot_o
   , output logic [3:0]               arqos_o
   , output logic [3:0]               arregion_o
   , output logic                     arvalid_o
   , input                            arready_i

   , input [id_width_p-1:0]           rid_i
   , input [data_width_p-1:0]         rdata_i
   , input [1:0]                      rresp_i
   , input                            rlast_i
   , input                            rvalid_i
   , output logic                     rready_o
   );

  typedef struct packed {
    logic [id_width_p-1:0]   id;
    logic [addr_width_p-1:0] addr;
    logic [7:0]              len;
    logic [2:0]              size;
    logic [1:0]              burst;
  } ax_s;

  typedef struct packed {
    logic [data_width_p-1:0]  data;
    logic [strb_width_lp-1:0] strb;
    logic                     last;
  } w_s;

  typedef struct packed {
    logic [id_width_p-1:0] id;
    logic [1:0]            resp;
  } b_s;

  typedef struct packed {
    logic [id_width_p-1:0]   id;
    logic [data_width_p-1:0] data;
    logic [1:0]              resp;
    logic                    last;
  } r_s;

  // Pending channel beats
  ax_s aw_q [$], ar_q [$];
  w_s  w_q [$];

  // Response logs, in order
  b_s b_log [$];
  r_s r_log [$];

  int writes_posted = 0, reads_posted = 0, read_beats_posted = 0, read_bursts_done = 0;

  function automatic bit go();
    return (random_delay_p == 0) || ($urandom_range(3) != 0);
  endfunction

  assign awlock_o   = 1'b0;
  assign awcache_o  = 4'b0000;
  assign awprot_o   = 3'b000;
  assign awqos_o    = 4'b0000;
  assign awregion_o = 4'b0000;
  assign arlock_o   = 1'b0;
  assign arcache_o  = 4'b0000;
  assign arprot_o   = 3'b000;
  assign arqos_o    = 4'b0000;
  assign arregion_o = 4'b0000;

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
        automatic ax_s aw = aw_q.pop_front();
        {awid_o, awaddr_o, awlen_o, awsize_o, awburst_o} <= {aw.id, aw.addr, aw.len, aw.size, aw.burst};
        awvalid_o <= 1'b1;
      end

      if (wvalid_o & wready_i) wvalid_o <= 1'b0;
      if ((~wvalid_o | wready_i) && w_q.size() != 0 && go()) begin
        automatic w_s w = w_q.pop_front();
        {wdata_o, wstrb_o, wlast_o} <= {w.data, w.strb, w.last};
        wvalid_o <= 1'b1;
      end

      if (arvalid_o & arready_i) arvalid_o <= 1'b0;
      if ((~arvalid_o | arready_i) && ar_q.size() != 0 && go()) begin
        automatic ax_s ar = ar_q.pop_front();
        {arid_o, araddr_o, arlen_o, arsize_o, arburst_o} <= {ar.id, ar.addr, ar.len, ar.size, ar.burst};
        arvalid_o <= 1'b1;
      end

      if (bvalid_i & bready_o) b_log.push_back('{id: bid_i, resp: bresp_i});
      if (rvalid_i & rready_o) begin
        r_log.push_back('{id: rid_i, data: rdata_i, resp: rresp_i, last: rlast_i});
        read_bursts_done += rlast_i;
      end
      bready_o <= go();
      rready_o <= go();
    end
  end

  task automatic post_write(input logic [addr_width_p-1:0] addr
                            , input logic [id_width_p-1:0] id
                            , input logic [7:0] len
                            , input logic [2:0] size
                            , input logic [1:0] burst
                            , input logic [data_width_p-1:0] data [$]
                            , input logic [strb_width_lp-1:0] strb [$]);
    if (data.size() != int'(len)+1 || strb.size() != int'(len)+1)
      $fatal(1, "bsg_nonsynth_axi_master: write to %h with len %0d has %0d data and %0d strobe beats"
             , addr, len, data.size(), strb.size());
    while (writes_posted - b_log.size() >= max_outstanding_p) @(posedge clk_i);
    aw_q.push_back('{id: id, addr: addr, len: len, size: size, burst: burst});
    for (int i = 0; i <= int'(len); i++)
      w_q.push_back('{data: data[i], strb: strb[i], last: (i == int'(len))});
    writes_posted++;
  endtask

  task automatic post_read(input logic [addr_width_p-1:0] addr
                           , input logic [id_width_p-1:0] id
                           , input logic [7:0] len
                           , input logic [2:0] size
                           , input logic [1:0] burst);
    while (reads_posted - read_bursts_done >= max_outstanding_p) @(posedge clk_i);
    ar_q.push_back('{id: id, addr: addr, len: len, size: size, burst: burst});
    reads_posted++;
    read_beats_posted += int'(len)+1;
  endtask

  task automatic wait_idle();
    while (b_log.size() < writes_posted || r_log.size() < read_beats_posted) @(posedge clk_i);
  endtask

endmodule
