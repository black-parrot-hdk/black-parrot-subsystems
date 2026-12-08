// Nonsynthesizable AXI4-Lite client for testbenches: a sparse memory.
//
// Writes apply their byte strobes to the word at their address; reads return
// that word, or init_data(addr) if it was never written. Each write takes
// effect when its response is sent, so a read issued after a write's response
// returns the written data. With random_delay_p, ready and valid wait a random
// number of cycles. Every accepted request is logged (w_addr_log, w_data_log,
// r_addr_log) so a testbench can check where traffic went.
module bsg_nonsynth_axil_mem
 #(parameter addr_width_p = 32
   , parameter data_width_p = 32
   , parameter random_delay_p = 1
   , parameter max_pending_p = 4
   , localparam strb_width_lp = data_width_p/8
   )
  (input                               clk_i
   , input                             reset_i

   , input [addr_width_p-1:0]          awaddr_i
   , input [2:0]                       awprot_i
   , input                             awvalid_i
   , output logic                      awready_o

   , input [data_width_p-1:0]          wdata_i
   , input [strb_width_lp-1:0]         wstrb_i
   , input                             wvalid_i
   , output logic                      wready_o

   , output logic [1:0]                bresp_o
   , output logic                      bvalid_o
   , input                             bready_i

   , input [addr_width_p-1:0]          araddr_i
   , input [2:0]                       arprot_i
   , input                             arvalid_i
   , output logic                      arready_o

   , output logic [data_width_p-1:0]   rdata_o
   , output logic [1:0]                rresp_o
   , output logic                      rvalid_o
   , input                             rready_i
   );

  localparam lg_strb_lp = $clog2(strb_width_lp);

  logic [data_width_p-1:0] mem [logic [addr_width_p-1:0]];

  logic [addr_width_p-1:0]  aw_q [$];
  logic [data_width_p-1:0]  w_data_q [$];
  logic [strb_width_lp-1:0] w_strb_q [$];
  logic [addr_width_p-1:0]  ar_q [$];

  logic [addr_width_p-1:0]  w_addr_log [$];
  logic [data_width_p-1:0]  w_data_log [$];
  logic [addr_width_p-1:0]  r_addr_log [$];

  function automatic bit go();
    return (random_delay_p == 0) || ($urandom_range(3) != 0);
  endfunction

  // Data for a word that was never written: distinct per address
  function automatic logic [data_width_p-1:0] init_data(logic [addr_width_p-1:0] addr);
    return data_width_p'({addr, 8'h5a} ^ {data_width_p/8{8'ha5}});
  endfunction

  function automatic logic [addr_width_p-1:0] word(logic [addr_width_p-1:0] addr);
    return (addr >> lg_strb_lp) << lg_strb_lp;
  endfunction

  function automatic logic [data_width_p-1:0] load(logic [addr_width_p-1:0] addr);
    return mem.exists(word(addr)) ? mem[word(addr)] : init_data(word(addr));
  endfunction

  assign bresp_o = 2'b00;
  assign rresp_o = 2'b00;

  always @(posedge clk_i) begin
    if (reset_i) begin
      awready_o <= 1'b0;
      wready_o  <= 1'b0;
      arready_o <= 1'b0;
      bvalid_o  <= 1'b0;
      rvalid_o  <= 1'b0;
    end else begin
      if (awvalid_i & awready_o) aw_q.push_back(awaddr_i);
      if (wvalid_i & wready_o) begin
        w_data_q.push_back(wdata_i);
        w_strb_q.push_back(wstrb_i);
      end
      if (arvalid_i & arready_o) ar_q.push_back(araddr_i);

      if (bvalid_o & bready_i) bvalid_o <= 1'b0;
      if ((~bvalid_o | bready_i) && aw_q.size() != 0 && w_data_q.size() != 0 && go()) begin
        automatic logic [addr_width_p-1:0]  a = aw_q.pop_front();
        automatic logic [data_width_p-1:0]  d = w_data_q.pop_front();
        automatic logic [strb_width_lp-1:0] s = w_strb_q.pop_front();
        automatic logic [data_width_p-1:0]  m = load(a);
        for (int i = 0; i < strb_width_lp; i++)
          if (s[i]) m[8*i+:8] = d[8*i+:8];
        mem[word(a)] = m;
        w_addr_log.push_back(a);
        w_data_log.push_back(d);
        bvalid_o <= 1'b1;
      end

      if (rvalid_o & rready_i) rvalid_o <= 1'b0;
      if ((~rvalid_o | rready_i) && ar_q.size() != 0 && go()) begin
        automatic logic [addr_width_p-1:0] a = ar_q.pop_front();
        r_addr_log.push_back(a);
        rdata_o  <= load(a);
        rvalid_o <= 1'b1;
      end

      // Accept new requests only while there is room for them
      awready_o <= (aw_q.size() < max_pending_p) && go();
      wready_o  <= (w_data_q.size() < max_pending_p) && go();
      arready_o <= (ar_q.size() < max_pending_p) && go();
    end
  end

endmodule
