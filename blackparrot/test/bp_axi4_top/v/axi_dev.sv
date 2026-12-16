// The host device on bp_axi4_top's m_axi: an AXI4 client that takes the
// single-transfer requests bp_axi_master makes and checks them.
//
// Every request must be one INCR transfer (len 0) no wider than the bus, at
// an address aligned to its size; a write's strobes must be exactly the
// bytes its address and size cover, and wlast must be set. Anything else
// stops the simulation.
//
// Writes go to a byte-addressed memory; a read returns the whole bus word
// its address falls in, every lane filled (getchar_data_p for getchar's page,
// else the bytes written, else each byte's own address ^ 0xa5), so the
// reader has to pick its own bytes out. Every write is logged with its value
// moved to the LSB (w_log), every read with its address and size (r_log).
// With random_delay_p, ready and valid wait a random number of cycles.
module axi_dev
 #(parameter addr_width_p = 32
   , parameter data_width_p = 64
   , parameter id_width_p = 4
   , parameter random_delay_p = 1
   , parameter logic [addr_width_p-1:0] getchar_addr_p = '0
   , parameter logic [data_width_p-1:0] getchar_data_p = '0
   , localparam strb_width_lp = data_width_p/8
   , localparam lg_strb_width_lp = $clog2(strb_width_lp)
   )
  (input                              clk_i
   , input                            reset_i

   , input [id_width_p-1:0]           awid_i
   , input [addr_width_p-1:0]         awaddr_i
   , input [7:0]                      awlen_i
   , input [2:0]                      awsize_i
   , input [1:0]                      awburst_i
   , input                            awvalid_i
   , output logic                     awready_o

   , input [data_width_p-1:0]         wdata_i
   , input [strb_width_lp-1:0]        wstrb_i
   , input                            wlast_i
   , input                            wvalid_i
   , output logic                     wready_o

   , output logic [id_width_p-1:0]    bid_o
   , output logic [1:0]               bresp_o
   , output logic                     bvalid_o
   , input                            bready_i

   , input [id_width_p-1:0]           arid_i
   , input [addr_width_p-1:0]         araddr_i
   , input [7:0]                      arlen_i
   , input [2:0]                      arsize_i
   , input [1:0]                      arburst_i
   , input                            arvalid_i
   , output logic                     arready_o

   , output logic [id_width_p-1:0]    rid_o
   , output logic [data_width_p-1:0]  rdata_o
   , output logic [1:0]               rresp_o
   , output logic                     rlast_o
   , output logic                     rvalid_o
   , input                            rready_i
   );

  typedef struct packed {
    logic [id_width_p-1:0]   id;
    logic [addr_width_p-1:0] addr;
    logic [2:0]              sz;
  } req_s;

  typedef struct packed {
    logic [addr_width_p-1:0] addr;
    logic [2:0]              sz;
    logic [63:0]             value;  // the written bytes, at the LSB
  } w_log_s;

  typedef struct packed {
    logic [addr_width_p-1:0] addr;
    logic [2:0]              sz;
  } r_log_s;

  req_s aw_q [$], ar_q [$];
  logic [data_width_p-1:0] wd_q [$];
  logic [strb_width_lp-1:0] ws_q [$];
  logic [id_width_p-1:0] b_q [$];

  logic [7:0] mem [logic [addr_width_p-1:0]];
  w_log_s w_log [$];
  r_log_s r_log [$];

  function automatic bit go();
    return (random_delay_p == 0) || ($urandom_range(3) != 0);
  endfunction

  function automatic logic [7:0] load_byte(logic [addr_width_p-1:0] a);
    if ((a & ~addr_width_p'('hfff)) == getchar_addr_p)
      return getchar_data_p[8*(a % strb_width_lp)+:8];
    if (mem.exists(a)) return mem[a];
    return a[7:0] ^ 8'ha5;
  endfunction

  // A transfer's address, size and burst, as bp_axi_master must make them
  function automatic void check(string what, logic [addr_width_p-1:0] a, logic [7:0] len
                                , logic [2:0] size, logic [1:0] burst);
    if (len !== 8'd0 || burst !== 2'b01 || size > 3'(lg_strb_width_lp) || (a % (1 << size)) != 0)
      $fatal(1, "axi_dev: %s at %h len %0d size %0d burst %b, expected one aligned INCR transfer no wider than the bus"
             , what, a, len, size, burst);
  endfunction

  always @(posedge clk_i) begin
    if (reset_i) begin
      awready_o <= 1'b0;
      wready_o  <= 1'b0;
      arready_o <= 1'b0;
      bvalid_o  <= 1'b0;
      rvalid_o  <= 1'b0;
    end else begin
      if (awvalid_i & awready_o) begin
        check("write", awaddr_i, awlen_i, awsize_i, awburst_i);
        aw_q.push_back('{id: awid_i, addr: awaddr_i, sz: awsize_i});
      end
      if (wvalid_i & wready_o) begin
        if (wlast_i !== 1'b1) $fatal(1, "axi_dev: write data without wlast");
        wd_q.push_back(wdata_i);
        ws_q.push_back(wstrb_i);
      end
      if (arvalid_i & arready_o) begin
        check("read", araddr_i, arlen_i, arsize_i, arburst_i);
        ar_q.push_back('{id: arid_i, addr: araddr_i, sz: arsize_i});
      end
      awready_o <= go();
      wready_o  <= go();
      arready_o <= go();

      // A write takes effect once it has both its address and its data
      if (aw_q.size() != 0 && wd_q.size() != 0) begin
        automatic req_s aw = aw_q.pop_front();
        automatic logic [data_width_p-1:0] d = wd_q.pop_front();
        automatic logic [strb_width_lp-1:0] s = ws_q.pop_front();
        automatic int lane = aw.addr % strb_width_lp;
        automatic int bytes = 1 << aw.sz;
        automatic logic [strb_width_lp-1:0] exp = strb_width_lp'(((1 << bytes) - 1) << lane);
        automatic logic [63:0] v = '0;
        if (s !== exp)
          $fatal(1, "axi_dev: write to %h size %0d strobes %b, expected %b", aw.addr, aw.sz, s, exp);
        for (int i = 0; i < bytes; i++) begin
          mem[aw.addr + i] = d[8*(lane+i)+:8];
          v[8*i+:8] = d[8*(lane+i)+:8];
        end
        w_log.push_back('{addr: aw.addr, sz: aw.sz, value: v});
        b_q.push_back(aw.id);
      end

      if (bvalid_o & bready_i) bvalid_o <= 1'b0;
      if ((~bvalid_o | bready_i) && b_q.size() != 0 && go()) begin
        bid_o    <= b_q.pop_front();
        bresp_o  <= 2'b00;
        bvalid_o <= 1'b1;
      end

      if (rvalid_o & rready_i) rvalid_o <= 1'b0;
      if ((~rvalid_o | rready_i) && ar_q.size() != 0 && go()) begin
        automatic req_s ar = ar_q.pop_front();
        automatic logic [addr_width_p-1:0] base = ar.addr - (ar.addr % strb_width_lp);
        for (int i = 0; i < strb_width_lp; i++) rdata_o[8*i+:8] <= load_byte(base + i);
        r_log.push_back('{addr: ar.addr, sz: ar.sz});
        rid_o    <= ar.id;
        rresp_o  <= 2'b00;
        rlast_o  <= 1'b1;
        rvalid_o <= 1'b1;
      end
    end
  end

endmodule
