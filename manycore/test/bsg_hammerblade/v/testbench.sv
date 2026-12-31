// bsg_hammerblade: a 4x2 manycore pod (bsg_manycore's pod_1x1_4X2Y: half
// ruche X, ipoly hashing) with its vcaches and the BlackParrot tile under it
// (e_bp_unicore_hammerblade_cfg), running prog.S on BlackParrot. Around it:
//  - bsg_nonsynth_manycore_tag_master takes the pod out of reset (the rest
//    stays in reset until it has);
//  - bsg_nonsynth_wormhole_test_mem on every wormhole link is DRAM;
//  - the host, at the io router's processor port (4,0), is
//    bsg_manycore_switch_1x2 joining two endpoints, split at byte address
//    split_addr_lp (EPA << 2):
//      side 0: bsg_manycore_axil_bridge between the AXI-Lite BFMs and the
//        network. Through it the testbench configures BlackParrot (bridge
//        DRAM pod and host coordinate, cfg npc, cache modes, unfreeze) and
//        reads npc back; BlackParrot's PUTCHAR and FINISH arrive on m_axil;
//      side 1: bsg_nonsynth_manycore_node. It sets up the vcaches
//        (wormhole destination, tags) as bsg_manycore's loader does, writes
//        and reads a bridge register, stores the program at the vcaches
//        bsg_manycore_dram_hash_function picks, takes the store-word
//        BlackParrot sends through its FIFO and answers it with a store.
// The node and the AXI-Lite BFMs stall at random.
//
// Tests:
//  - incoming word stores and loads to BlackParrot's CFG and bridge
//    registers, through both switch sides
//  - the bridge's scratchpad: BlackParrot's word and dword stores and loads
//  - BlackParrot's DRAM hash agrees with the manycore's: it fetches the
//    program the node stored
//  - DRAM through the D$: 20 lines in two sets of 8 ways, so lines are
//    evicted and refilled, every dword read back
//  - outgoing MMIO: byte stores to PUTCHAR and a store to FINISH reach
//    m_axil, and nothing else does; word and byte stores and word loads to
//    tile (4,2)'s DMEM; a word store and load to a north vcache
//  - the FIFO: a store-word to the host (whole packet checked) and its
//    credit, a load of tile (4,2)'s DMEM and its response, and the host's
//    store back, read from the incoming request FIFO
//  - the switch splitting on the whole byte address (BlackParrot's FIFO
//    store to EPA 0x400_0010 must reach side 1)
//  - every one of the eight DRAM links carries requests (flits counted on
//    each), so traffic isn't all going down one link
//  - setup (tag master, vcache init, register accesses, program load)
//    finishing within setup_timeout_cycles_lp, and the program within
//    timeout_cycles_lp after unfreeze
//
// Does not test:
//  - the mesh network, more than one pod, other pod sizes, ipoly hashing
//    off, e_bp_unicore_miniblade_cfg
//  - compute tiles running code, requests to BlackParrot from inside the
//    pod; BlackParrot's south and side links and io ports 1-3 (tied off)
//  - which DRAM link a given line goes through (only that every link is
//    used); a nonzero bridge DRAM offset; requests into the DRAM links
//  - the CLINT, interrupts, the loopback device, uncached cache modes; the
//    bridge's MY CORD; incoming requests to the HOST, CLINT
//    or FIFO devices; incoming sub-word stores or AMOs
//  - outgoing MMIO AMOs, sub-word or 64-bit loads, loads from the host
//    (m_axil reads), the south vcache row; m_axil strobes
//  - the FIFO's BP RSP FIFO and credits, masked stores and sub-word loads
//    through it, several requests in flight, a full FIFO; the incoming
//    store's op and mask
//  - responses the network returns out of order; both switch sides busy at
//    once; s_axil strobes other than 4'hf; AXI error responses
//    (bsg_axil_fifo_client always answers OKAY)
//  - pod assertions during setup (off until the vcaches are initialized)

`include "bsg_manycore_defines.svh"
`include "bsg_tag.svh"
`include "bp_common_defines.svh"

module testbench
 import bsg_noc_pkg::*;
 import bsg_manycore_pkg::*;
 import bsg_tag_pkg::*;
 import bp_common_pkg::*;
 import bsg_manycore_network_cfg_pkg::*;
 ;

  `include "prog.svh"

  // bsg_manycore's pod_1x1_4X2Y machine
  localparam num_tiles_x_lp     = 4;
  localparam num_tiles_y_lp     = 2;
  localparam x_cord_width_lp    = 7;
  localparam y_cord_width_lp    = 7;
  localparam pod_x_cord_width_lp = 3;
  localparam pod_y_cord_width_lp = 4;
  localparam x_subcord_width_lp = `BSG_SAFE_CLOG2(num_tiles_x_lp);
  localparam y_subcord_width_lp = `BSG_SAFE_CLOG2(num_tiles_y_lp);
  localparam addr_width_lp      = 28;
  localparam data_width_lp      = 32;
  localparam vcache_block_size_in_words_lp = 8;
  localparam vcache_sets_lp     = 64;
  localparam vcache_ways_lp     = 4;
  localparam vcache_dma_data_width_lp = 32;
  localparam wh_ruche_factor_lp = 2;
  localparam wh_cid_width_lp    = 2;
  localparam wh_flit_width_lp   = 32;
  localparam wh_cord_width_lp   = 7;
  localparam wh_len_width_lp    = 4;
  localparam ipoly_hashing_lp   = 1;

  localparam setup_timeout_cycles_lp = 200000;
  localparam timeout_cycles_lp  = 1000000;
  localparam string msg_lp      = "BlackParrot\n";

  // Coordinates: the host is the io router at (4,0); BlackParrot's links are
  // at y 6, x 4 (MMIO), 5 (FIFO), 6 and 7 (DRAM)
  localparam [x_cord_width_lp-1:0] host_x_lp = 4;
  localparam [y_cord_width_lp-1:0] host_y_lp = 0;
  localparam [x_cord_width_lp-1:0] bp_mmio_x_lp = 4;
  localparam [x_cord_width_lp-1:0] bp_fifo_x_lp = 5;
  localparam [y_cord_width_lp-1:0] bp_y_lp = 6;
  // The manycore pod is pod (1,1); its vcaches are pods (1,0) and (1,2)
  localparam [pod_x_cord_width_lp-1:0] dram_pod_x_lp = 1;
  localparam [pod_y_cord_width_lp-1:0] dram_pod_y_lp = 1;
  // The vcache rows above and below the pod
  localparam [y_cord_width_lp-1:0] vcache_north_y_lp = (0 << y_subcord_width_lp) | 1;
  localparam [y_cord_width_lp-1:0] vcache_south_y_lp = (2 << y_subcord_width_lp) | 0;
  localparam vcache_init_stores_lp = num_tiles_x_lp*2*(1 + vcache_ways_lp*vcache_sets_lp);
  // Host requests at or above this byte address go to side 1: BlackParrot's
  //   FIFO store, at word EPA 0x400_0010 (2^26 and up, which needs the
  //   switch's whole byte address)
  localparam [addr_width_lp+1:0] split_addr_lp = 30'h1000_0000;

  // BlackParrot's addresses, as the host reaches them: EPA {dev, offset}
  localparam [31:0] cfg_dev_lp    = 32'h2000;
  localparam [31:0] bridge_dev_lp = 32'h4000;
  localparam [31:0] putchar_lp    = 32'h0010_1000;
  localparam [31:0] finish_lp     = 32'h0010_2000;

  `declare_bsg_manycore_link_sif_s(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);
  `declare_bsg_manycore_packet_s(addr_width_lp, data_width_lp, x_cord_width_lp, y_cord_width_lp);
  `declare_bsg_ready_and_link_sif_s(wh_flit_width_lp, wh_link_sif_s);

  logic clk = 1'b0, rt_clk = 1'b0, tag_reset = 1'b1, reset = 1'b1;
  always #5 clk = ~clk;
  always #50 rt_clk = ~rt_clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  logic tag_done;
  bsg_tag_s [0:0][0:0] pod_tags;
  bsg_nonsynth_manycore_tag_master
   #(.num_pods_x_p(1), .num_pods_y_p(1), .wh_cord_width_p(wh_cord_width_lp))
   tag_master
    (.clk_i(clk)
     ,.reset_i(tag_reset)
     ,.tag_done_o(tag_done)
     ,.pod_tags_o(pod_tags)
     );

  bsg_manycore_link_sif_s io_link_li, io_link_lo;
  wh_link_sif_s [E:W][0:0][S:N][wh_ruche_factor_lp-1:0] wh_link_li, wh_link_lo;

  bsg_hammerblade
   #(.bp_params_p(e_bp_unicore_hammerblade_cfg)
     ,.scratchpad_els_p(1024)
     ,.num_tiles_x_p(num_tiles_x_lp)
     ,.num_tiles_y_p(num_tiles_y_lp)
     ,.pod_x_cord_width_p(pod_x_cord_width_lp)
     ,.pod_y_cord_width_p(pod_y_cord_width_lp)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.addr_width_p(addr_width_lp)
     ,.data_width_p(data_width_lp)
     ,.ruche_factor_X_p(3)
     ,.num_subarray_x_p(1)
     ,.num_subarray_y_p(1)
     ,.dmem_size_p(1024)
     ,.mc_icache_entries_p(1024)
     ,.mc_icache_tag_width_p(12)
     ,.mc_icache_block_size_in_words_p(4)
     ,.vcache_addr_width_p(29)
     ,.vcache_data_width_p(data_width_lp)
     ,.vcache_ways_p(vcache_ways_lp)
     ,.vcache_sets_p(vcache_sets_lp)
     ,.vcache_block_size_in_words_p(vcache_block_size_in_words_lp)
     ,.vcache_size_p(vcache_sets_lp*vcache_ways_lp*vcache_block_size_in_words_lp)
     ,.vcache_dma_data_width_p(vcache_dma_data_width_lp)
     ,.vcache_word_tracking_p(1)
     ,.ipoly_hashing_p(ipoly_hashing_lp)
     ,.barrier_ruche_factor_X_p(3)
     ,.wh_ruche_factor_p(wh_ruche_factor_lp)
     ,.wh_cid_width_p(wh_cid_width_lp)
     ,.wh_flit_width_p(wh_flit_width_lp)
     ,.wh_cord_width_p(wh_cord_width_lp)
     ,.wh_len_width_p(wh_len_width_lp)
     ,.num_pods_y_p(1)
     ,.num_pods_x_p(1)
     ,.reset_depth_p(3)
     ,.rev_use_credits_p(1)
     ,.bsg_manycore_network_cfg_p(e_network_half_ruche_x)
     )
   dut
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.rt_clk_i(rt_clk)
     ,.io_link_sif_i(io_link_li)
     ,.io_link_sif_o(io_link_lo)
     ,.wh_link_sif_i(wh_link_li)
     ,.wh_link_sif_o(wh_link_lo)
     ,.pod_tags_i(pod_tags[0][0])
     );

  // DRAM: a test memory on each wormhole link. The pod array inverts the
  //   second ruche link of each pair, as bsg_manycore's testbench undoes.
  //   dram_flits counts the flits the pod sends down each link
  wh_link_sif_s [E:W][S:N][wh_ruche_factor_lp-1:0] dram_req, dram_rsp;
  int dram_flits [E:W][S:N][wh_ruche_factor_lp-1:0] = '{default: 0};
  always @(posedge clk) if (!reset)
    for (int i = W; i <= E; i++)
      for (int k = N; k <= S; k++)
        for (int r = 0; r < wh_ruche_factor_lp; r++)
          if (dram_req[i][k][r].v & dram_rsp[i][k][r].ready_and_rev) dram_flits[i][k][r]++;
  for (genvar i = W; i <= E; i++) begin : hs
    for (genvar k = N; k <= S; k++) begin : vs
      for (genvar r = 0; r < wh_ruche_factor_lp; r++) begin : rf
        wh_link_sif_s mem_li, mem_lo;
        assign mem_li = (r == 0) ? wh_link_lo[i][0][k][r] : ~wh_link_lo[i][0][k][r];
        assign wh_link_li[i][0][k][r] = (r == 0) ? mem_lo : ~mem_lo;
        assign dram_req[i][k][r] = mem_li;
        assign dram_rsp[i][k][r] = mem_lo;
        bsg_nonsynth_wormhole_test_mem
         #(.vcache_data_width_p(data_width_lp)
           ,.vcache_dma_data_width_p(vcache_dma_data_width_lp)
           ,.vcache_block_size_in_words_p(vcache_block_size_in_words_lp)
           ,.num_vcaches_p(num_tiles_x_lp/wh_ruche_factor_lp/2)
           ,.wh_cid_width_p(wh_cid_width_lp)
           ,.wh_flit_width_p(wh_flit_width_lp)
           ,.wh_cord_width_p(wh_cord_width_lp)
           ,.wh_len_width_p(wh_len_width_lp)
           ,.wh_ruche_factor_p(wh_ruche_factor_lp)
           ,.no_concentration_p(1)
           ,.mem_size_p(1 << 20)
           )
         mem
          (.clk_i(clk)
           ,.reset_i(reset)
           ,.wh_link_sif_i(mem_li)
           ,.wh_link_sif_o(mem_lo)
           );
      end
    end
  end

  // Host: switch, AXI-Lite bridge (side 0), network node (side 1)
  bsg_manycore_link_sif_s [1:0] side_li, side_lo;
  bsg_manycore_fwd_link_sif_s [1:0] sw_fwd_lo;
  bsg_manycore_rev_link_sif_s [1:0] sw_rev_lo;
  bsg_manycore_switch_1x2
   #(.addr_width_p(addr_width_lp)
     ,.data_width_p(data_width_lp)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.split_addr_p(split_addr_lp)
     )
   host_switch
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.fwd_link_sif_i({side_lo[1].fwd, side_lo[0].fwd})
     ,.rev_link_sif_o(sw_rev_lo)
     ,.fwd_link_sif_o(sw_fwd_lo)
     ,.rev_link_sif_i({side_lo[1].rev, side_lo[0].rev})
     ,.multi_fwd_link_sif_o(io_link_li.fwd)
     ,.multi_fwd_link_sif_i(io_link_lo.fwd)
     ,.multi_rev_link_sif_o(io_link_li.rev)
     ,.multi_rev_link_sif_i(io_link_lo.rev)
     );
  assign side_li[0] = '{fwd: sw_fwd_lo[0], rev: sw_rev_lo[0]};
  assign side_li[1] = '{fwd: sw_fwd_lo[1], rev: sw_rev_lo[1]};

  logic [x_cord_width_lp-1:0] dest_x;
  logic [y_cord_width_lp-1:0] dest_y;

  logic [31:0] s_awaddr, s_wdata, s_araddr, s_rdata, m_awaddr, m_wdata, m_araddr, m_rdata;
  logic [3:0] s_wstrb, m_wstrb;
  logic [2:0] s_awprot, s_arprot, m_awprot, m_arprot;
  logic [1:0] s_bresp, s_rresp, m_bresp, m_rresp;
  logic s_awvalid, s_awready, s_wvalid, s_wready, s_bvalid, s_bready
        , s_arvalid, s_arready, s_rvalid, s_rready;
  logic m_awvalid, m_awready, m_wvalid, m_wready, m_bvalid, m_bready
        , m_arvalid, m_arready, m_rvalid, m_rready;

  bsg_manycore_axil_bridge
   #(.addr_width_p(addr_width_lp)
     ,.data_width_p(data_width_lp)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.icache_block_size_in_words_p(4)
     ,.m_axil_addr_width_p(32)
     ,.m_axil_data_width_p(32)
     ,.s_axil_addr_width_p(32)
     ,.s_axil_data_width_p(32)
     )
   axil_bridge
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.link_sif_i(side_li[0])
     ,.link_sif_o(side_lo[0])
     ,.my_x_i(host_x_lp)
     ,.my_y_i(host_y_lp)
     ,.dest_x_i(dest_x)
     ,.dest_y_i(dest_y)

     ,.m_axil_awaddr_o(m_awaddr), .m_axil_awprot_o(m_awprot), .m_axil_awvalid_o(m_awvalid), .m_axil_awready_i(m_awready)
     ,.m_axil_wdata_o(m_wdata), .m_axil_wstrb_o(m_wstrb), .m_axil_wvalid_o(m_wvalid), .m_axil_wready_i(m_wready)
     ,.m_axil_bresp_i(m_bresp), .m_axil_bvalid_i(m_bvalid), .m_axil_bready_o(m_bready)
     ,.m_axil_araddr_o(m_araddr), .m_axil_arprot_o(m_arprot), .m_axil_arvalid_o(m_arvalid), .m_axil_arready_i(m_arready)
     ,.m_axil_rdata_i(m_rdata), .m_axil_rresp_i(m_rresp), .m_axil_rvalid_i(m_rvalid), .m_axil_rready_o(m_rready)

     ,.s_axil_awaddr_i(s_awaddr), .s_axil_awprot_i(s_awprot), .s_axil_awvalid_i(s_awvalid), .s_axil_awready_o(s_awready)
     ,.s_axil_wdata_i(s_wdata), .s_axil_wstrb_i(s_wstrb), .s_axil_wvalid_i(s_wvalid), .s_axil_wready_o(s_wready)
     ,.s_axil_bresp_o(s_bresp), .s_axil_bvalid_o(s_bvalid), .s_axil_bready_i(s_bready)
     ,.s_axil_araddr_i(s_araddr), .s_axil_arprot_i(s_arprot), .s_axil_arvalid_i(s_arvalid), .s_axil_arready_o(s_arready)
     ,.s_axil_rdata_o(s_rdata), .s_axil_rresp_o(s_rresp), .s_axil_rvalid_o(s_rvalid), .s_axil_rready_i(s_rready)
     );

  bsg_nonsynth_axil_master
   axil_master
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.awaddr_o(s_awaddr), .awprot_o(s_awprot), .awvalid_o(s_awvalid), .awready_i(s_awready)
     ,.wdata_o(s_wdata), .wstrb_o(s_wstrb), .wvalid_o(s_wvalid), .wready_i(s_wready)
     ,.bresp_i(s_bresp), .bvalid_i(s_bvalid), .bready_o(s_bready)
     ,.araddr_o(s_araddr), .arprot_o(s_arprot), .arvalid_o(s_arvalid), .arready_i(s_arready)
     ,.rdata_i(s_rdata), .rresp_i(s_rresp), .rvalid_i(s_rvalid), .rready_o(s_rready)
     );

  bsg_nonsynth_axil_mem
   host_mem
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.awaddr_i(m_awaddr), .awprot_i(m_awprot), .awvalid_i(m_awvalid), .awready_o(m_awready)
     ,.wdata_i(m_wdata), .wstrb_i(m_wstrb), .wvalid_i(m_wvalid), .wready_o(m_wready)
     ,.bresp_o(m_bresp), .bvalid_o(m_bvalid), .bready_i(m_bready)
     ,.araddr_i(m_araddr), .arprot_i(m_arprot), .arvalid_i(m_arvalid), .arready_o(m_arready)
     ,.rdata_o(m_rdata), .rresp_o(m_rresp), .rvalid_o(m_rvalid), .rready_i(m_rready)
     );

  bsg_nonsynth_manycore_node
   #(.addr_width_p(addr_width_lp)
     ,.data_width_p(data_width_lp)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.out_rev_credit_p(0)
     ,.in_rev_credits_p(3)
     )
   node
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.link_sif_i(side_li[1])
     ,.link_sif_o(side_lo[1])
     );

  // Where BlackParrot's DRAM address eva lives
  logic [data_width_lp-1:0] hash_eva;
  logic [addr_width_lp-1:0] hash_epa;
  logic [x_cord_width_lp-1:0] hash_x;
  logic [y_cord_width_lp-1:0] hash_y;
  bsg_manycore_dram_hash_function
   #(.data_width_p(data_width_lp)
     ,.addr_width_p(addr_width_lp)
     ,.x_cord_width_p(x_cord_width_lp)
     ,.y_cord_width_p(y_cord_width_lp)
     ,.pod_x_cord_width_p(pod_x_cord_width_lp)
     ,.pod_y_cord_width_p(pod_y_cord_width_lp)
     ,.x_subcord_width_p(x_subcord_width_lp)
     ,.y_subcord_width_p(y_subcord_width_lp)
     ,.vcache_block_size_in_words_p(vcache_block_size_in_words_lp)
     ,.ipoly_hashing_p(ipoly_hashing_lp)
     )
   hash
    (.eva_i(hash_eva)
     ,.pod_x_i(dram_pod_x_lp)
     ,.pod_y_i(dram_pod_y_lp)
     ,.epa_o(hash_epa)
     ,.x_cord_o(hash_x)
     ,.y_cord_o(hash_y)
     );

  task automatic axil_write(logic [31:0] addr, logic [31:0] data);
    automatic logic [1:0] resp;
    axil_master.write(addr, data, 4'hf, resp);
    if (resp != 2'b00) $fatal(1, "AXI-Lite write of %h to %h: response %b", data, addr, resp);
  endtask

  task automatic axil_read(logic [31:0] addr, output logic [31:0] data);
    automatic logic [1:0] resp;
    axil_master.read(addr, data, resp);
    if (resp != 2'b00) $fatal(1, "AXI-Lite read of %h: response %b", addr, resp);
  endtask

  function automatic bsg_manycore_packet_s store_word(logic [x_cord_width_lp-1:0] x, logic [y_cord_width_lp-1:0] y
                                                      , logic [addr_width_lp-1:0] epa, logic [31:0] data, logic [4:0] id);
    bsg_manycore_packet_s p = '0;
    p.addr = epa;
    p.op_v2 = e_remote_sw;
    p.reg_id = id;
    p.payload.data = data;
    p.src_x_cord = host_x_lp;
    p.src_y_cord = host_y_lp;
    p.x_cord = x;
    p.y_cord = y;
    return p;
  endfunction

  // BlackParrot's FIFO store to the host, and the host's answer
  localparam [addr_width_lp-1:0] fifo_out_epa_lp = 28'h400_0010;
  localparam [31:0] fifo_out_data_lp = 32'hb0a7_10ad;
  localparam [addr_width_lp-1:0] fifo_in_epa_lp = 28'h123;
  localparam [31:0] fifo_in_data_lp = 32'hc0de_1234;

  string putchars = "";
  bit finished = 1'b0;

  // Setup's timeout: until unfreeze, a hang anywhere (the tag master, the
  //   node or the AXI-Lite BFMs waiting on the network) ends here
  string setup_step = "reset";
  bit unfrozen = 1'b0;
  int setup_cycles = 0;
  always @(posedge clk) if (!unfrozen && ++setup_cycles == setup_timeout_cycles_lp)
    $fatal(1, "timed out after %0d cycles of setup, in: %s", setup_cycles, setup_step);
  logic [31:0] finish_code;
  int host_writes = 0, node_reqs = 0;

  initial begin
    automatic int cycles = 0;
    automatic logic [31:0] d;

    dest_x = bp_mmio_x_lp;
    dest_y = bp_y_lp;
    hash_eva = '0;

    // The pod's reset comes from its bsg_tag client, which holds garbage
    //   until the tag master programs it: the rest stays in reset until
    //   then, and the pod's assertions wait until its vcaches are set up
    $assertoff(0, dut.ruche);
    repeat (20) @(posedge clk);
    tag_reset = 1'b0;
    setup_step = "tag master";
    wait (tag_done);
    repeat (100) @(posedge clk);
    reset = 1'b0;
    repeat (20) @(posedge clk);

    // The vcaches, as bsg_manycore's loader sets them up (software/py/
    //   nbf.py): DRAM requests from the west half go west, the east half's
    //   east; then a valid, unlocked tag in every way of every set (tag
    //   stores, EPA MSB set: the way number as the tag, so no two match)
    setup_step = "vcache setup";
    for (int x = 0; x < num_tiles_x_lp; x++)
      for (int v = 0; v < 2; v++) begin
        automatic logic [y_cord_width_lp-1:0] y = v ? vcache_south_y_lp : vcache_north_y_lp;
        automatic logic [x_cord_width_lp-1:0] cx = x_cord_width_lp'((dram_pod_x_lp << x_subcord_width_lp) | x);
        node.send(store_word(cx, y, 28'b11 << (addr_width_lp-2), 32'(x >= num_tiles_x_lp/2), 5'(x)));
        for (int t = 0; t < vcache_ways_lp*vcache_sets_lp; t++)
          node.send(store_word(cx, y, addr_width_lp'((t << $clog2(vcache_block_size_in_words_lp)) | (1 << (addr_width_lp-1)))
                               , (32'b1 << 31) | 32'(t / vcache_sets_lp), 5'(t)));
      end
    while (node.rsp_log.size() != vcache_init_stores_lp) @(posedge clk);
    node.rsp_log.delete();
    $asserton(0, dut.ruche);

    // BlackParrot's bridge: the DRAM pod and where the host is
    setup_step = "bridge registers";
    axil_write(bridge_dev_lp | 32'h008, {dram_pod_x_lp, dram_pod_y_lp});
    axil_write(bridge_dev_lp | 32'h018, {host_x_lp, host_y_lp});

    // The same register from the node: a store-word, which gets a credit,
    //   and a load, which gets the word
    begin
      automatic bsg_manycore_packet_s ld = store_word(bp_mmio_x_lp, bp_y_lp, (bridge_dev_lp | 32'h008) >> 2, '0, 5'd1);
      ld.op_v2 = e_remote_load;
      node.send(store_word(bp_mmio_x_lp, bp_y_lp, (bridge_dev_lp | 32'h008) >> 2, {dram_pod_x_lp, dram_pod_y_lp}, 5'd0));
      node.send(ld);
      while (node.rsp_log.size() != 2) @(posedge clk);
      if (node.rsp_log[0].pkt_type != e_return_credit || node.rsp_log[0].reg_id != 5'd0)
        $fatal(1, "BlackParrot answered the node's store with %p", node.rsp_log[0]);
      if (node.rsp_log[1].pkt_type != e_return_int_wb || node.rsp_log[1].reg_id != 5'd1
          || node.rsp_log[1].data != 32'({dram_pod_x_lp, dram_pod_y_lp}))
        $fatal(1, "BlackParrot answered the node's load with %p", node.rsp_log[1]);
      node.rsp_log.delete();
    end

    // The program, into DRAM through the vcaches
    setup_step = "program load";
    for (int i = 0; i < prog_words_lp; i++) begin
      hash_eva = 32'h8000_0000 | (4*i);
      #1;
      node.send(store_word(hash_x, hash_y, hash_epa, prog_lp[i], 5'(i)));
    end
    while (node.rsp_log.size() != prog_words_lp) @(posedge clk);
    foreach (node.rsp_log[i])
      if (node.rsp_log[i].pkt_type != e_return_credit)
        $fatal(1, "program store %0d answered with %p", i, node.rsp_log[i]);
    $display("[%0t] program loaded into DRAM", $time);

    // Boot from the DRAM base with the caches on, then unfreeze
    setup_step = "cfg registers";
    axil_write(cfg_dev_lp | 32'h010, 32'h8000_0000);
    axil_read(cfg_dev_lp | 32'h010, d);
    if (d != 32'h8000_0000) $fatal(1, "cfg npc read back %h", d);
    axil_write(cfg_dev_lp | 32'h208, 32'(e_lce_mode_normal));
    axil_write(cfg_dev_lp | 32'h408, 32'(e_lce_mode_normal));
    // The manycore is outside of the local HIO
    axil_write(cfg_dev_lp | 32'h038, '1);
    axil_write(cfg_dev_lp | 32'h008, 32'h0);
    unfrozen = 1'b1;
    $display("[%0t] unfrozen after %0d cycles of setup", $time, setup_cycles);

    while (!finished) begin
      @(posedge clk);
      if (++cycles == timeout_cycles_lp)
        $fatal(1, "timed out after %0d cycles: putchar \"%s\"", cycles, putchars);
    end

    if (finish_code != 0) $fatal(1, "program failed check %0d", finish_code);
    if (putchars != msg_lp) $fatal(1, "putchar \"%s\", expected \"%s\"", putchars, msg_lp);
    if (node_reqs != 1) $fatal(1, "the host's node got %0d requests, expected 1", node_reqs);
    if (node.rsp_log.size() != prog_words_lp + 1 || node.rsp_log[prog_words_lp].pkt_type != e_return_credit)
      $fatal(1, "the host's FIFO store got no credit back");
    for (int i = W; i <= E; i++)
      for (int k = N; k <= S; k++)
        for (int r = 0; r < wh_ruche_factor_lp; r++)
          if (dram_flits[i][k][r] == 0)
            $fatal(1, "DRAM link %s %s %0d carried nothing: flits %p", Dirs'(i), Dirs'(k), r, dram_flits);
    $display("DRAM link flits [E:W][S:N][ruche]: %p", dram_flits);
    $display("[PASS] bsg_hammerblade: BlackParrot ran the program in %0d cycles", cycles);
    $finish;
  end

  // BlackParrot's host traffic: side 0 writes on m_axil
  always @(posedge clk) if (!reset)
    while (host_writes < host_mem.w_addr_log.size()) begin
      automatic logic [31:0] a = host_mem.w_addr_log[host_writes];
      automatic logic [31:0] v = host_mem.w_data_log[host_writes];
      host_writes++;
      case (a)
        putchar_lp: putchars = {putchars, string'(v[7:0])};
        finish_lp : begin finish_code = v; finished = 1'b1; end
        default   : $fatal(1, "BlackParrot wrote %h to unexpected host address %h", v, a);
      endcase
    end

  // BlackParrot's FIFO store to the host (side 1); the host answers with a
  //   store to BlackParrot's FIFO
  always @(posedge clk) if (!reset)
    while (node_reqs < node.req_log.size()) begin
      automatic bsg_manycore_packet_s p = node.req_log[node_reqs];
      automatic bsg_manycore_packet_s e = store_word(host_x_lp, host_y_lp, fifo_out_epa_lp, fifo_out_data_lp, 5'd7);
      e.src_x_cord = bp_fifo_x_lp;
      e.src_y_cord = bp_y_lp;
      node_reqs++;
      if (p !== e) $fatal(1, "host node got %p, expected BlackParrot's FIFO store %p", p, e);
      node.send(store_word(bp_fifo_x_lp, bp_y_lp, fifo_in_epa_lp, fifo_in_data_lp, 5'd3));
    end

endmodule
