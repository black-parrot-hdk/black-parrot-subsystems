// bedrock_adapters: BlackParrot's BedRock adapters (bp_endpoint_to_fifos,
// bp_axil_master, bp_axil_client, bp_me_wb_master, bp_me_wb_client) wired
// into two chains that cross in bp_endpoint_to_fifos, the way a host sees a
// BlackParrot I/O link: one direction through AXI4-Lite, the other through
// Wishbone. One configuration (e_bp_default_cfg, 64-bit AXI4-Lite and
// Wishbone, 32-bit FIFOs, 3 credits); random delays on every port the
// testbench drives.
//
// Host to device (host.svh, axil.svh):
//   host FIFO model -> bp_endpoint_to_fifos (fwd_fifo_i -> mem_fwd_o) -> L2
//     -> bp_axil_master -> am -> bsg_axil_mux s00
//   AXI4-Lite master BFM                     -> ab -> bsg_axil_mux s01
//   bsg_axil_mux -> ac -> bp_axil_client -> L1 -> BedRock memory BFM
// Device to host (wb.svh, bp.svh):
//   BedRock source -> bp_me_wb_master -> Wishbone -> bp_me_wb_client -> L3 -\
//   BedRock master BFM ---------- bf -> merge -> L4 -> bp_endpoint_to_fifos
//     (mem_fwd_i -> fwd_fifo_o) -> host FIFO model, which answers reads on
//     rev_fifo_i
// The merge is testbench glue: it holds its choice while a message waits and
// routes each response by address bit paddr_width_p-1 (set for the BFM's).
//
// Tests (each .svh lists its checks):
//  - bp_endpoint_to_fifos both ways: every header field and the data's low
//    8 bytes; only read responses reach rev_fifo_o; device writes acked with
//    their own header; credits_used_o tracks outstanding mem_fwd_o messages
//  - bp_axil_master: 1-8 byte naturally aligned reads and writes, each one
//    AXI4-Lite transaction (address, strobes, data); responses in order with
//    their request's header, read bytes at the LSB
//  - bp_axil_client: full-width writes, and 1/2/4-byte writes in every lane
//    addressed at the byte or at the word, each one BedRock write of the
//    strobed address, size and bytes; reads; memory changes only the bytes
//    strobed
//  - bp_me_wb_master: 1-64 byte requests, each Wishbone beat's adr, we, sel,
//    dat, cti and bte, held until ack; one response per request, in order
//  - bp_me_wb_client: one single-beat BedRock request per Wishbone beat
//  - end to end: every response carries its request's header and the bytes
//    the memory or the host holds
//
// Does not test:
//  - message types other than reads and writes (no AMOs or prefetches)
//  - messages over 8 bytes into bp_axil_master, or host addresses >= 2^32
//  - AXI4-Lite error responses (bp_axil_client always answers OKAY, and
//    bp_axil_master ignores them, so the OKAY checks can't fail); prot
//  - bp_axil_client strobes that aren't one naturally aligned field (its
//    TODO); a read and a write to one address in flight together
//  - BedRock data above the low 64 bits on L2, write-ack data, nonzero
//    padding in the aligned FIFO messages
//  - 128-byte (16-beat) Wishbone bursts, requests aligned to the bus but not
//    to their size; cyc held across a burst
//  - a Wishbone slave acking in the cycle after stb (bp_me_wb_client acks
//    two or more cycles later)
//  - BedRock valid/payload stability on the DUTs' outputs (the BedRock
//    monitors only log); other parameters; reset with traffic in flight

`include "bp_common_defines.svh"
`include "bp_me_defines.svh"

module testbench
 import bp_common_pkg::*;
 import bp_me_pkg::*;
 import bsg_wb_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_default_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_bedrock_if_widths(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p)
   );

  `declare_bp_bedrock_if(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p);

  // AXI4-Lite
  localparam addr_width_lp = 32;
  localparam data_width_lp = 64;
  localparam strb_width_lp = data_width_lp/8;
  typedef logic [addr_width_lp-1:0] addr_t;
  typedef logic [data_width_lp-1:0] data_t;
  typedef logic [strb_width_lp-1:0] strb_t;

  // bp_endpoint_to_fifos
  localparam fifo_width_lp  = 32;
  localparam num_credits_lp = 3;

  // Wishbone
  localparam wb_data_width_lp = 64;
  localparam wb_bytes_lp      = wb_data_width_lp/8;
  localparam wb_adr_width_lp  = paddr_width_p - `BSG_SAFE_CLOG2(wb_bytes_lp);
  localparam fill_bytes_lp    = bedrock_fill_width_p/8;
  localparam max_bytes_lp     = 64;

  // bp_axil_client's and bp_me_wb_client's own ids, put in their requests
  localparam logic [lce_id_width_p-1:0] axil_lce_id_lp = lce_id_width_p'('b10);
  localparam logic [did_width_p-1:0]    axil_did_lp    = '1;
  localparam logic [lce_id_width_p-1:0] wb_lce_id_lp   = '1;
  localparam logic [did_width_p-1:0]    wb_did_lp      = did_width_p'(3'b101);

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  int cycle = 0;
  always @(posedge clk) if (!reset) cycle <= cycle + 1;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  // In cycles, not time: a normal run takes about 75k cycles
  localparam timeout_cycles_lp = 1000000;
  initial begin
    repeat (timeout_cycles_lp) @(posedge clk);
    $fatal(1, "timed out after %0d cycles", timeout_cycles_lp);
  end

  function automatic bit go();
    return $urandom_range(3) != 0;
  endfunction

  //--------------------------------------------------------------------------
  // Wires
  //--------------------------------------------------------------------------
  `define AXIL_WIRES(w) \
    addr_t w``_awaddr, w``_araddr; \
    logic [2:0] w``_awprot, w``_arprot; \
    logic w``_awvalid, w``_awready, w``_wvalid, w``_wready, w``_bvalid, w``_bready; \
    logic w``_arvalid, w``_arready, w``_rvalid, w``_rready; \
    data_t w``_wdata, w``_rdata; \
    strb_t w``_wstrb; \
    logic [1:0] w``_bresp, w``_rresp;

  // Ports named <port>_axil_<signal> (bsg_axil_mux)
  `define AXIL_PORT(port, w) \
    .port``_axil_awaddr(w``_awaddr), .port``_axil_awprot(w``_awprot) \
    ,.port``_axil_awvalid(w``_awvalid), .port``_axil_awready(w``_awready) \
    ,.port``_axil_wdata(w``_wdata), .port``_axil_wstrb(w``_wstrb) \
    ,.port``_axil_wvalid(w``_wvalid), .port``_axil_wready(w``_wready) \
    ,.port``_axil_bresp(w``_bresp), .port``_axil_bvalid(w``_bvalid) \
    ,.port``_axil_bready(w``_bready) \
    ,.port``_axil_araddr(w``_araddr), .port``_axil_arprot(w``_arprot) \
    ,.port``_axil_arvalid(w``_arvalid), .port``_axil_arready(w``_arready) \
    ,.port``_axil_rdata(w``_rdata), .port``_axil_rresp(w``_rresp) \
    ,.port``_axil_rvalid(w``_rvalid), .port``_axil_rready(w``_rready)

  // Ports named <prefix><signal><dir> (the adapters and the BFMs)
  `define AXIL_CONNECT(prefix, dir_o, dir_i, w) \
    .prefix``awaddr``dir_o(w``_awaddr), .prefix``awprot``dir_o(w``_awprot) \
    ,.prefix``awvalid``dir_o(w``_awvalid), .prefix``awready``dir_i(w``_awready) \
    ,.prefix``wdata``dir_o(w``_wdata), .prefix``wstrb``dir_o(w``_wstrb) \
    ,.prefix``wvalid``dir_o(w``_wvalid), .prefix``wready``dir_i(w``_wready) \
    ,.prefix``bresp``dir_i(w``_bresp), .prefix``bvalid``dir_i(w``_bvalid) \
    ,.prefix``bready``dir_o(w``_bready) \
    ,.prefix``araddr``dir_o(w``_araddr), .prefix``arprot``dir_o(w``_arprot) \
    ,.prefix``arvalid``dir_o(w``_arvalid), .prefix``arready``dir_i(w``_arready) \
    ,.prefix``rdata``dir_i(w``_rdata), .prefix``rresp``dir_i(w``_rresp) \
    ,.prefix``rvalid``dir_i(w``_rvalid), .prefix``rready``dir_o(w``_rready)

  `define AXIL_MONITOR(inst, w) \
    bsg_nonsynth_axil_monitor \
     #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp), .name_p(`"inst`")) \
     inst \
      (.clk_i(clk), .reset_i(reset) \
       ,.awaddr_i(w``_awaddr), .awvalid_i(w``_awvalid), .awready_i(w``_awready) \
       ,.wdata_i(w``_wdata), .wstrb_i(w``_wstrb), .wvalid_i(w``_wvalid), .wready_i(w``_wready) \
       ,.bresp_i(w``_bresp), .bvalid_i(w``_bvalid), .bready_i(w``_bready) \
       ,.araddr_i(w``_araddr), .arvalid_i(w``_arvalid), .arready_i(w``_arready) \
       ,.rdata_i(w``_rdata), .rresp_i(w``_rresp), .rvalid_i(w``_rvalid), .rready_i(w``_rready));

  `define BEDROCK_WIRES(w) \
    bp_bedrock_mem_fwd_header_s w``_fwd_header; \
    logic [bedrock_fill_width_p-1:0] w``_fwd_data; \
    logic w``_fwd_v, w``_fwd_ready_and; \
    bp_bedrock_mem_rev_header_s w``_rev_header; \
    logic [bedrock_fill_width_p-1:0] w``_rev_data; \
    logic w``_rev_v, w``_rev_ready_and;

  `define BEDROCK_MONITOR(inst, w) \
    bp_nonsynth_bedrock_monitor \
     #(.bp_params_p(bp_params_p)) \
     inst \
      (.clk_i(clk), .reset_i(reset) \
       ,.mem_fwd_header_i(w``_fwd_header), .mem_fwd_data_i(w``_fwd_data) \
       ,.mem_fwd_v_i(w``_fwd_v), .mem_fwd_ready_and_i(w``_fwd_ready_and) \
       ,.mem_rev_header_i(w``_rev_header), .mem_rev_data_i(w``_rev_data) \
       ,.mem_rev_v_i(w``_rev_v), .mem_rev_ready_and_i(w``_rev_ready_and));

  `AXIL_WIRES(am)
  `AXIL_WIRES(ab)
  `AXIL_WIRES(ac)

  `BEDROCK_WIRES(l1)
  `BEDROCK_WIRES(l2)
  `BEDROCK_WIRES(l3)
  `BEDROCK_WIRES(l4)
  `BEDROCK_WIRES(bm)
  `BEDROCK_WIRES(bf)

  logic [fifo_width_lp-1:0] fwd_fifo_li, rev_fifo_lo, fwd_fifo_lo, rev_fifo_li;
  logic fwd_fifo_v_li, fwd_fifo_ready_and_lo, rev_fifo_v_lo, rev_fifo_ready_and_li;
  logic fwd_fifo_v_lo, fwd_fifo_ready_and_li, rev_fifo_v_li, rev_fifo_ready_and_lo;
  logic [`BSG_WIDTH(num_credits_lp)-1:0] credits_used;

  logic [wb_adr_width_lp-1:0] wb_adr;
  logic [wb_data_width_lp-1:0] wb_dat_mosi, wb_dat_miso;
  logic wb_cyc, wb_stb, wb_we, wb_ack;
  logic [wb_bytes_lp-1:0] wb_sel;
  logic [2:0] wb_cti;
  logic [1:0] wb_bte;

  //--------------------------------------------------------------------------
  // bp_endpoint_to_fifos: host side to the host model, mem_fwd_o/mem_rev_i to
  // L2 (host to device), mem_fwd_i/mem_rev_o to L4 (device to host)
  //--------------------------------------------------------------------------
  bp_endpoint_to_fifos
   #(.bp_params_p(bp_params_p)
     ,.fifo_width_p(fifo_width_lp)
     ,.num_credits_p(num_credits_lp)
     )
   endpoint
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.fwd_fifo_i(fwd_fifo_li), .fwd_fifo_v_i(fwd_fifo_v_li), .fwd_fifo_ready_and_o(fwd_fifo_ready_and_lo)
     ,.rev_fifo_o(rev_fifo_lo), .rev_fifo_v_o(rev_fifo_v_lo), .rev_fifo_ready_and_i(rev_fifo_ready_and_li)
     ,.fwd_fifo_o(fwd_fifo_lo), .fwd_fifo_v_o(fwd_fifo_v_lo), .fwd_fifo_ready_and_i(fwd_fifo_ready_and_li)
     ,.rev_fifo_i(rev_fifo_li), .rev_fifo_v_i(rev_fifo_v_li), .rev_fifo_ready_and_o(rev_fifo_ready_and_lo)

     ,.mem_fwd_header_o(l2_fwd_header), .mem_fwd_data_o(l2_fwd_data)
     ,.mem_fwd_v_o(l2_fwd_v), .mem_fwd_ready_and_i(l2_fwd_ready_and)
     ,.mem_rev_header_i(l2_rev_header), .mem_rev_data_i(l2_rev_data)
     ,.mem_rev_v_i(l2_rev_v), .mem_rev_ready_and_o(l2_rev_ready_and)

     ,.mem_fwd_header_i(l4_fwd_header), .mem_fwd_data_i(l4_fwd_data)
     ,.mem_fwd_v_i(l4_fwd_v), .mem_fwd_ready_and_o(l4_fwd_ready_and)
     ,.mem_rev_header_o(l4_rev_header), .mem_rev_data_o(l4_rev_data)
     ,.mem_rev_v_o(l4_rev_v), .mem_rev_ready_and_i(l4_rev_ready_and)

     ,.credits_used_o(credits_used)
     );

  //--------------------------------------------------------------------------
  // Host to device: L2 -> bp_axil_master -> am -> mux <- ab <- BFM;
  // mux -> ac -> bp_axil_client -> L1 -> BedRock memory
  //--------------------------------------------------------------------------
  bp_axil_master
   #(.bp_params_p(bp_params_p)
     ,.axil_data_width_p(data_width_lp)
     ,.axil_addr_width_p(addr_width_lp)
     )
   axil_master
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.mem_fwd_header_i(l2_fwd_header), .mem_fwd_data_i(l2_fwd_data)
     ,.mem_fwd_v_i(l2_fwd_v), .mem_fwd_ready_and_o(l2_fwd_ready_and)
     ,.mem_rev_header_o(l2_rev_header), .mem_rev_data_o(l2_rev_data)
     ,.mem_rev_v_o(l2_rev_v), .mem_rev_ready_and_i(l2_rev_ready_and)
     ,`AXIL_CONNECT(m_axil_, _o, _i, am)
     );

  bsg_nonsynth_axil_master
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   axil_bfm
    (.clk_i(clk), .reset_i(reset), `AXIL_CONNECT(, _o, _i, ab));

  bsg_axil_mux
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   axil_mux
    (.clk_i(clk), .reset_i(reset), `AXIL_PORT(s00, am), `AXIL_PORT(s01, ab), `AXIL_PORT(m00, ac));

  bp_axil_client
   #(.bp_params_p(bp_params_p)
     ,.axil_data_width_p(data_width_lp)
     ,.axil_addr_width_p(addr_width_lp)
     )
   axil_client
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.lce_id_i(axil_lce_id_lp)
     ,.did_i(axil_did_lp)
     ,.mem_fwd_header_o(l1_fwd_header), .mem_fwd_data_o(l1_fwd_data)
     ,.mem_fwd_v_o(l1_fwd_v), .mem_fwd_ready_and_i(l1_fwd_ready_and)
     ,.mem_rev_header_i(l1_rev_header), .mem_rev_data_i(l1_rev_data)
     ,.mem_rev_v_i(l1_rev_v), .mem_rev_ready_and_o(l1_rev_ready_and)
     ,`AXIL_CONNECT(s_axil_, _i, _o, ac)
     );

  bp_nonsynth_bedrock_mem
   #(.bp_params_p(bp_params_p))
   mem
    (.clk_i(clk), .reset_i(reset)
     ,.mem_fwd_header_i(l1_fwd_header), .mem_fwd_data_i(l1_fwd_data)
     ,.mem_fwd_v_i(l1_fwd_v), .mem_fwd_ready_and_o(l1_fwd_ready_and)
     ,.mem_rev_header_o(l1_rev_header), .mem_rev_data_o(l1_rev_data)
     ,.mem_rev_v_o(l1_rev_v), .mem_rev_ready_and_i(l1_rev_ready_and)
     );

  `AXIL_MONITOR(mon_am, am)
  `AXIL_MONITOR(mon_ab, ab)
  `AXIL_MONITOR(mon_ac, ac)
  `BEDROCK_MONITOR(mon_l1, l1)
  `BEDROCK_MONITOR(mon_l2, l2)

  //--------------------------------------------------------------------------
  // Device to host: BedRock source bm -> bp_me_wb_master -> Wishbone ->
  // bp_me_wb_client -> L3, merged with the BedRock BFM's bf into L4
  //--------------------------------------------------------------------------
  bp_me_wb_master
   #(.bp_params_p(bp_params_p)
     ,.wb_data_width_p(wb_data_width_lp)
     ,.wb_addr_width_p(paddr_width_p)
     )
   wb_master
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.mem_fwd_header_i(bm_fwd_header), .mem_fwd_data_i(bm_fwd_data)
     ,.mem_fwd_v_i(bm_fwd_v), .mem_fwd_ready_and_o(bm_fwd_ready_and)
     ,.mem_rev_header_o(bm_rev_header), .mem_rev_data_o(bm_rev_data)
     ,.mem_rev_v_o(bm_rev_v), .mem_rev_ready_and_i(bm_rev_ready_and)
     ,.adr_o(wb_adr), .dat_o(wb_dat_mosi), .cyc_o(wb_cyc), .stb_o(wb_stb)
     ,.sel_o(wb_sel), .we_o(wb_we), .cti_o(wb_cti), .bte_o(wb_bte)
     ,.dat_i(wb_dat_miso), .ack_i(wb_ack)
     );

  bp_me_wb_client
   #(.bp_params_p(bp_params_p)
     ,.wb_data_width_p(wb_data_width_lp)
     ,.wb_addr_width_p(paddr_width_p)
     )
   wb_client
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.lce_id_i(wb_lce_id_lp)
     ,.did_i(wb_did_lp)
     ,.mem_fwd_header_o(l3_fwd_header), .mem_fwd_data_o(l3_fwd_data)
     ,.mem_fwd_v_o(l3_fwd_v), .mem_fwd_ready_and_i(l3_fwd_ready_and)
     ,.mem_rev_header_i(l3_rev_header), .mem_rev_data_i(l3_rev_data)
     ,.mem_rev_v_i(l3_rev_v), .mem_rev_ready_and_o(l3_rev_ready_and)
     ,.adr_i(wb_adr), .dat_i(wb_dat_mosi), .cyc_i(wb_cyc), .stb_i(wb_stb)
     ,.sel_i(wb_sel), .we_i(wb_we)
     ,.dat_o(wb_dat_miso), .ack_o(wb_ack)
     );

  bp_nonsynth_bedrock_master
   #(.bp_params_p(bp_params_p))
   bedrock_bfm
    (.clk_i(clk), .reset_i(reset)
     ,.mem_fwd_header_o(bf_fwd_header), .mem_fwd_data_o(bf_fwd_data)
     ,.mem_fwd_v_o(bf_fwd_v), .mem_fwd_ready_and_i(bf_fwd_ready_and)
     ,.mem_rev_header_i(bf_rev_header), .mem_rev_data_i(bf_rev_data)
     ,.mem_rev_v_i(bf_rev_v), .mem_rev_ready_and_o(bf_rev_ready_and)
     );

  // Merge L3 and bf into L4: a random choice while both offer, held while
  // the chosen message waits; responses go back by address bit
  // paddr_width_p-1, which only the BFM's messages set
  logic merge_pick, merge_hold_r, merge_sel_r;
  always @(posedge clk) merge_pick <= 1'($urandom_range(1));
  wire merge_sel = merge_hold_r ? merge_sel_r : (l3_fwd_v & bf_fwd_v) ? merge_pick : bf_fwd_v;
  assign l4_fwd_header    = merge_sel ? bf_fwd_header : l3_fwd_header;
  assign l4_fwd_data      = merge_sel ? bf_fwd_data : l3_fwd_data;
  assign l4_fwd_v         = merge_sel ? bf_fwd_v : l3_fwd_v;
  assign bf_fwd_ready_and = merge_sel & l4_fwd_ready_and;
  assign l3_fwd_ready_and = ~merge_sel & l4_fwd_ready_and;
  always @(posedge clk)
    if (reset)
      merge_hold_r <= 1'b0;
    else begin
      merge_hold_r <= l4_fwd_v & ~l4_fwd_ready_and;
      merge_sel_r  <= merge_sel;
    end

  wire rev_to_bf = l4_rev_header.addr[paddr_width_p-1];
  assign {bf_rev_header, l3_rev_header} = {l4_rev_header, l4_rev_header};
  assign {bf_rev_data, l3_rev_data}     = {l4_rev_data, l4_rev_data};
  assign bf_rev_v         = l4_rev_v & rev_to_bf;
  assign l3_rev_v         = l4_rev_v & ~rev_to_bf;
  assign l4_rev_ready_and = rev_to_bf ? bf_rev_ready_and : l3_rev_ready_and;

  `BEDROCK_MONITOR(mon_l3, l3)
  `BEDROCK_MONITOR(mon_l4, l4)

  //--------------------------------------------------------------------------
  // Sections
  //--------------------------------------------------------------------------
  `include "aligned.svh"
  `include "host.svh"
  `include "axil.svh"
  `include "wb.svh"
  `include "bp.svh"

  initial begin
    repeat (5) @(posedge clk);
    reset = 1'b0;

    fork
      host_to_device();
      axil_bfm_test();
      wb_test();
      bp_to_host();
    join
    repeat (100) @(posedge clk);

    check_host_to_device();
    check_axil_links();
    check_wb_done();
    check_device_to_host();
    check_credits();

    $display("[PASS] bedrock_adapters: %0d cycles", cycle);
    $finish;
  end

endmodule
