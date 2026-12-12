// zynq_shell: every Zynq peripheral and AXI library block in one system, the
// way a Zynq design wires them (each through its Vivado wrapper, *_top.v).
//
// Host side: an AXI4-Lite master BFM (the PS) reaches each block's client
// port through a tree of bsg_axil_demux, one 16 MB window each:
//   0x0000_0000 plic_top          (the window offset reaches the block; PLIC
//   0x0100_0000 debug_top          and debug decode absolute addresses, as an
//   0x0200_0000 dma_top            interconnect with address translation
//   0x0300_0000 ethernet_top       would give them)
//   0x0400_0000 bsg_axil_fifo_client -> bsg_axil_fifo_master ->
//               bsg_axil_store_packer -> a device modelled here
//               (everything up to 0x7fff_ffff; full address)
//   0x8000_0000 the shared memory, through the mux tree below
//
// Memory side: every block's master port, and the host's memory path, merge
// through a tree of bsg_axil_mux into one memory BFM. Each master uses its
// own region, so the address tells which master a request came from:
//   addr[31:24] 0x00 debug_top (halt sequence, system bus at 0x0080_0000)
//               0x05 plic_top notifications
//               0x06 bsg_irq_to_axil (4 sources driven here)
//               0x07 watchdog_top
//               0x20-0x3f uart_bridge_top (its UART Lite port goes to a model)
//               0x40-0x4f dma_top
//               0x80-0xff the host
// fifo_top (bsg_axis_fifo) sits beside, between an AXI4-Stream source and
// sink. ethernet_top's RGMII pins go to a PHY model that checks every frame
// and echoes it back.
//
// The sequence: the watchdog runs alone, then the PLIC and debug sections
// run one at a time (the watchdog keeps writing in the background), then
// everything else runs at once through the shared host master and memory.
// Each block's checks are in its .svh, made on its own ports (an AXI4-Lite
// monitor on each checks valid/payload stability).
//
// Tests:
//  - watchdog_top: its bsg_tag core reset stops and restarts its writes,
//    which come WATCHDOG_PERIOD apart; another tag node is ignored
//  - plic_top (source 1): notification on raise, none while claimed until
//    complete, threshold and enable masking, register read back
//  - debug_top: DMI activation and hartinfo; a halt request writes exactly
//    npc, irq 1, irq 0; 32-bit system bus reads and writes; data0/1 through
//    the DMI and the debug memory
//  - dma_top: 7 transfers (byte masks, strides, fixed_ra/wa, interrupt and
//    polled): address order, destination bytes, STA/INT and interrupt_o
//  - ethernet_top: 6 frames of 61-250 bytes, written with word, halfword
//    and byte writes: bytes and FCS on the wire, RX interrupt, length, data
//  - uart_bridge_top: 300 packets, in order; read data back out on TX
//  - bsg_irq_to_axil: a write per raised source to irq_addr + 4*src
//  - fifo_top: 1-128 beat packets, data and tlast in order
//  - fifo_client -> fifo_master -> store_packer: each stage passes requests
//    unchanged, the packer's command format, read data returned
//  - the demux and mux trees: every host request goes to the window its
//    address selects; every request at the memory matches, in order, what
//    its master sent; the host and the DMA each get a fair share of the
//    memory while both want it
//
// Does not test:
//  - AXI error responses: every responder answers OKAY, so the OKAY checks
//    can't fail, and bresp/rresp routing back through the mux is unchecked
//  - AxPROT through the trees; data or address widths other than 32
//  - junk on response payloads (only requests get it); reset after start
//  - PLIC: MSIP0 and ALERT_TEST (outside its 16 MB window), more than one
//    source or priority, partial-strobe writes
//  - debug: a hart (resume, abstract commands, program buffer), ndmreset,
//    8/16-bit or autoincrement system bus accesses, a halt requested during
//    a system bus access
//  - DMA: CTL.prefetch, lengths 0 and 1, CSR writes while busy
//  - ethernet: the TX interrupt, the slot and error registers, frames under
//    61 or over 250 bytes, bad or back-to-back RX frames, 10/100 Mb/s
//  - uart_bridge: a full TX FIFO; the watchdog's period under backpressure
//  - fifo_top: tkeep (bsg_axis_fifo drives it '1), packets over 128 beats
//
// The blocks' own sections are in the .svh files included below.

`include "bsg_tag.svh"

module testbench;
  import bsg_axi_pkg::*;
  import zynq_pkg::*;
  import rv_plic_reg_pkg::*;

  localparam addr_width_lp = 32;
  localparam data_width_lp = 32;
  localparam strb_width_lp = data_width_lp/8;
  localparam lg_strb_lp    = $clog2(strb_width_lp);

  typedef logic [addr_width_lp-1:0] addr_t;
  typedef logic [data_width_lp-1:0] data_t;
  typedef logic [strb_width_lp-1:0] strb_t;

  // Host windows
  localparam addr_t plic_win_lp  = 32'h0000_0000;
  localparam addr_t debug_win_lp = 32'h0100_0000;
  localparam addr_t dma_win_lp   = 32'h0200_0000;
  localparam addr_t eth_win_lp   = 32'h0300_0000;
  localparam addr_t chain_win_lp = 32'h0400_0000;
  localparam addr_t hmem_win_lp  = 32'h8000_0000;
  localparam addr_t win_mask_lp  = 32'h00ff_ffff;

  // Memory regions of the masters
  localparam addr_t plic_notify_lp = 32'h0500_0000;
  localparam addr_t irq_addr_lp    = 32'h0600_0100;
  localparam addr_t wd_addr_lp     = 32'h0700_5670;
  localparam addr_t uart_base_lp   = 32'h4060_0000; // the UART Lite, not memory

  typedef enum int {e_host, e_dma, e_plic, e_debug, e_uart, e_wd, e_irq, e_none} owner_e;
  localparam int num_masters_lp = e_none;

  function automatic owner_e owner(addr_t a);
    automatic logic [7:0] top = a[31:24];
    if (top >= 8'h80)                    return e_host;
    if (top >= 8'h40 && top <= 8'h4f)    return e_dma;
    if (top >= 8'h20 && top <= 8'h3f)    return e_uart;
    if (top == 8'h00)                    return e_debug;
    if (top == 8'h05)                    return e_plic;
    if (top == 8'h06)                    return e_irq;
    if (top == 8'h07)                    return e_wd;
    return e_none;
  endfunction

  function automatic addr_t word(addr_t a);
    return (a >> lg_strb_lp) << lg_strb_lp;
  endfunction

  // Clocks and resets
  logic clk = 1'b0, clk250 = 1'b0, tag_clk = 1'b0;
  always #5 clk = ~clk;
  always #2 clk250 = ~clk250;
  always #7 tag_clk = ~tag_clk;
  logic reset = 1'b1;
  logic clk250_reset = 1'b1, tx_clk_gen_reset = 1'b1, tx_reset = 1'b1, rx_reset = 1'b1;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  int cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  //--------------------------------------------------------------------------
  // Wiring helpers
  //--------------------------------------------------------------------------
  `define AXIL_WIRES(p) \
    addr_t p``_awaddr, p``_araddr; \
    logic [2:0] p``_awprot, p``_arprot; \
    logic p``_awvalid, p``_awready, p``_wvalid, p``_wready, p``_bvalid, p``_bready; \
    logic p``_arvalid, p``_arready, p``_rvalid, p``_rready; \
    data_t p``_wdata, p``_rdata; \
    strb_t p``_wstrb; \
    logic [1:0] p``_bresp, p``_rresp;

  // Ports named <port>_axil_<signal> (the demux, the mux and the wrappers)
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

  // Ports named <prefix><signal><dir> (the AXI library blocks)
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

  `define BFM_CONNECT(dir_o, dir_i, w) `AXIL_CONNECT(, dir_o, dir_i, w)

  // Glue between two ports: the requests' addresses ANDed with mask (a
  // window's offset), and each request payload replaced by junk while its
  // valid is low, so a block that uses an address or data without its valid
  // sees garbage (a payload only means something while valid is high)
  data_t junk;
  always @(posedge clk) junk <= $urandom();
  `define AXIL_GLUE(from, to, mask) \
    assign to``_awaddr = from``_awvalid ? (from``_awaddr & (mask)) : junk; \
    assign to``_araddr = from``_arvalid ? (from``_araddr & (mask)) : junk; \
    assign to``_wdata  = from``_wvalid ? from``_wdata : junk; \
    assign to``_wstrb  = from``_wvalid ? from``_wstrb : strb_t'(junk); \
    assign {to``_awprot, to``_awvalid, from``_awready} = {from``_awprot, from``_awvalid, to``_awready}; \
    assign {to``_wvalid, from``_wready} = {from``_wvalid, to``_wready}; \
    assign {from``_bresp, from``_bvalid, to``_bready} = {to``_bresp, to``_bvalid, from``_bready}; \
    assign {to``_arprot, to``_arvalid, from``_arready} = {from``_arprot, from``_arvalid, to``_arready}; \
    assign {from``_rdata, from``_rresp, from``_rvalid, to``_rready} = {to``_rdata, to``_rresp, to``_rvalid, from``_rready};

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

  //--------------------------------------------------------------------------
  // Host side: master -> demux tree -> windows
  //--------------------------------------------------------------------------
  `AXIL_WIRES(host)
  `AXIL_WIRES(dA_lo)    // below 0x8000_0000
  `AXIL_WIRES(hmem)     // 0x8000_0000 and up: the host's memory path
  `AXIL_WIRES(dB_lo)    // below 0x0200_0000
  `AXIL_WIRES(dB_hi)
  `AXIL_WIRES(plic_d)   // the windows, full addresses
  `AXIL_WIRES(debug_d)
  `AXIL_WIRES(dma_d)
  `AXIL_WIRES(dD_hi)
  `AXIL_WIRES(eth_d)
  `AXIL_WIRES(chain)
  `AXIL_WIRES(plic_s)   // the windows as the blocks see them
  `AXIL_WIRES(debug_s)
  `AXIL_WIRES(dma_s)
  `AXIL_WIRES(eth_s)

  bsg_nonsynth_axil_master
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   host
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_o, _i, host));

  `define DEMUX(inst, split, s, lo, hi) \
    bsg_axil_demux \
     #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp), .split_addr_p(split)) \
     inst \
      (.clk_i(clk), .reset_i(reset), `AXIL_PORT(s00, s), `AXIL_PORT(m00, lo), `AXIL_PORT(m01, hi));

  `DEMUX(dA, hmem_win_lp,  host,  dA_lo,  hmem)
  `DEMUX(dB, dma_win_lp,   dA_lo, dB_lo,  dB_hi)
  `DEMUX(dC, debug_win_lp, dB_lo, plic_d, debug_d)
  `DEMUX(dD, eth_win_lp,   dB_hi, dma_d,  dD_hi)
  `DEMUX(dE, chain_win_lp, dD_hi, eth_d,  chain)

  `AXIL_GLUE(plic_d, plic_s, win_mask_lp)
  `AXIL_GLUE(debug_d, debug_s, win_mask_lp)
  `AXIL_GLUE(dma_d, dma_s, win_mask_lp)
  `AXIL_GLUE(eth_d, eth_s, win_mask_lp)

  `AXIL_MONITOR(mon_plic_d, plic_d)
  `AXIL_MONITOR(mon_debug_d, debug_d)
  `AXIL_MONITOR(mon_dma_d, dma_d)
  `AXIL_MONITOR(mon_eth_d, eth_d)
  `AXIL_MONITOR(mon_chain, chain)
  `AXIL_MONITOR(mon_hmem, hmem)

  //--------------------------------------------------------------------------
  // Memory side: masters -> mux tree -> memory
  //--------------------------------------------------------------------------
  `AXIL_WIRES(dma_m)
  `AXIL_WIRES(plic_m)
  `AXIL_WIRES(debug_m)
  `AXIL_WIRES(ui)       // uart_bridge_top's memory port
  `AXIL_WIRES(wd_m)
  `AXIL_WIRES(irqd)     // bsg_irq_to_axil's port
  `AXIL_WIRES(irq_m)    // ... after the stall gate
  `AXIL_WIRES(mA)
  `AXIL_WIRES(mB)
  `AXIL_WIRES(mC)
  `AXIL_WIRES(mD)
  `AXIL_WIRES(mE)
  `AXIL_WIRES(mem)

  `define MUX(inst, a, b, o) \
    bsg_axil_mux \
     #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp)) \
     inst \
      (.clk_i(clk), .reset_i(reset), `AXIL_PORT(s00, a), `AXIL_PORT(s01, b), `AXIL_PORT(m00, o));

  `MUX(muxA, hmem,   dma_m,   mA)
  `MUX(muxB, plic_m, debug_m, mB)
  `MUX(muxC, ui,     wd_m,    mC)
  `MUX(muxD, mA,     mB,      mD)
  `MUX(muxE, mC,     irq_m,   mE)
  `MUX(muxF, mD,     mE,      mem)

  bsg_nonsynth_axil_mem
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp))
   mem
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_i, _o, mem));

  `AXIL_MONITOR(mon_dma_m, dma_m)
  `AXIL_MONITOR(mon_plic_m, plic_m)
  `AXIL_MONITOR(mon_debug_m, debug_m)
  `AXIL_MONITOR(mon_ui, ui)
  `AXIL_MONITOR(mon_wd_m, wd_m)
  `AXIL_MONITOR(mon_irq_m, irqd)

  //--------------------------------------------------------------------------
  // The blocks
  //--------------------------------------------------------------------------
  localparam plic_num_src_lp = NumSrc;
  logic [plic_num_src_lp-1:0] plic_src = '0;

  plic_top
   #(.BASE_ADDR(plic_notify_lp), .NUM_SRC(plic_num_src_lp))
   plic
    (.aclk(clk), .aresetn(~reset), .intr_src_i(plic_src)
     ,`AXIL_PORT(m, plic_m), `AXIL_PORT(s, plic_s));

  debug_top
   debug
    (.aclk(clk), .aresetn(~reset), `AXIL_PORT(m, debug_m), `AXIL_PORT(s, debug_s));

  logic dma_interrupt;
  dma_top
   dma
    (.aclk(clk), .aresetn(~reset), .interrupt_o(dma_interrupt)
     ,`AXIL_PORT(m, dma_m), `AXIL_PORT(s, dma_s));

  logic eth_tx_clk, eth_rx_clk, eth_irq;
  logic rgmii_tx_clk, rgmii_tx_ctl, rgmii_rx_clk, rgmii_rx_ctl;
  logic [3:0] rgmii_txd, rgmii_rxd;
  ethernet_top
   eth
    (.aclk(clk), .aresetn(~reset)
     ,.clk250(clk250), .clk250_reset(clk250_reset)
     ,.tx_clk_gen_reset(tx_clk_gen_reset)
     ,.tx_clk(eth_tx_clk), .tx_reset(tx_reset)
     ,.rx_clk(eth_rx_clk), .rx_reset(rx_reset)
     ,.iodelay_ref_clk(1'b0)
     ,.rgmii_rx_clk(rgmii_rx_clk), .rgmii_rxd(rgmii_rxd), .rgmii_rx_ctl(rgmii_rx_ctl)
     ,.rgmii_tx_clk(rgmii_tx_clk), .rgmii_txd(rgmii_txd), .rgmii_tx_ctl(rgmii_tx_ctl)
     ,.irq(eth_irq)
     ,`AXIL_PORT(s, eth_s));

  bsg_nonsynth_rgmii_phy
   phy
    (.rgmii_tx_clk_i(rgmii_tx_clk), .rgmii_txd_i(rgmii_txd), .rgmii_tx_ctl_i(rgmii_tx_ctl)
     ,.rgmii_rx_clk_o(rgmii_rx_clk), .rgmii_rxd_o(rgmii_rxd), .rgmii_rx_ctl_o(rgmii_rx_ctl));

  `AXIL_WIRES(uart)
  uart_bridge_top
   #(.C_UART_AXI_ADDR_WIDTH(addr_width_lp), .UART_BASE_ADDR(uart_base_lp)
     ,.C_UI_AXI_ADDR_WIDTH(addr_width_lp))
   uart_bridge
    (.aclk(clk), .aresetn(~reset), `AXIL_PORT(uart, uart), `AXIL_PORT(ui, ui));

  bsg_nonsynth_uartlite
   #(.addr_width_p(addr_width_lp), .data_width_p(data_width_lp), .base_addr_p(uart_base_lp))
   uartlite
    (.clk_i(clk), .reset_i(reset), `BFM_CONNECT(_i, _o, uart));

  localparam wd_period_lp = 100; // not a power of two
  logic tag_data = 1'b0;
  watchdog_top
   #(.WATCHDOG_PERIOD(wd_period_lp), .WATCHDOG_ADDRESS(wd_addr_lp)
     ,.C_M00_AXI_ADDR_WIDTH(addr_width_lp))
   watchdog
    (.aclk(clk), .aresetn(~reset), .tag_clk(tag_clk), .tag_data(tag_data)
     ,`AXIL_PORT(m, wd_m));

  localparam irq_num_src_lp = 4;
  logic [irq_num_src_lp-1:0] irq_src = '0;
  bsg_irq_to_axil
   #(.axil_data_width_p(data_width_lp), .axil_addr_width_p(addr_width_lp)
     ,.irq_sources_p(irq_num_src_lp), .irq_addr_p(irq_addr_lp))
   irq_to_axil
    (.clk_i(clk), .reset_i(reset), .irq_r_i(irq_src), `AXIL_CONNECT(m_axil_, _o, _i, irqd));

  // While irq_stall is set, bsg_irq_to_axil's requests don't reach the mux
  // and it sees no readies
  logic irq_stall = 1'b0;
  assign irq_m_awaddr  = irqd_awaddr;
  assign irq_m_awprot  = irqd_awprot;
  assign irq_m_awvalid = irqd_awvalid & ~irq_stall;
  assign irqd_awready  = irq_m_awready & ~irq_stall;
  assign irq_m_wdata   = irqd_wdata;
  assign irq_m_wstrb   = irqd_wstrb;
  assign irq_m_wvalid  = irqd_wvalid & ~irq_stall;
  assign irqd_wready   = irq_m_wready & ~irq_stall;
  assign {irqd_bresp, irqd_bvalid, irq_m_bready} = {irq_m_bresp, irq_m_bvalid, irqd_bready};
  assign irq_m_araddr  = irqd_araddr;
  assign irq_m_arprot  = irqd_arprot;
  assign irq_m_arvalid = irqd_arvalid & ~irq_stall;
  assign irqd_arready  = irq_m_arready & ~irq_stall;
  assign {irqd_rdata, irqd_rresp, irqd_rvalid, irq_m_rready} = {irq_m_rdata, irq_m_rresp, irq_m_rvalid, irqd_rready};

  logic s_tvalid, s_tready, s_tlast, m_tvalid, m_tready, m_tlast;
  data_t s_tdata, m_tdata;
  strb_t s_tkeep, m_tkeep;
  fifo_top
   #(.C_S00_AXI_DATA_WIDTH(data_width_lp))
   axis_fifo
    (.aclk(clk), .aresetn(~reset)
     ,.s_axis_tvalid(s_tvalid), .s_axis_tdata(s_tdata), .s_axis_tkeep(s_tkeep)
     ,.s_axis_tlast(s_tlast), .s_axis_tready(s_tready)
     ,.m_axis_tvalid(m_tvalid), .m_axis_tdata(m_tdata), .m_axis_tkeep(m_tkeep)
     ,.m_axis_tlast(m_tlast), .m_axis_tready(m_tready));

  bsg_nonsynth_axis_source
   #(.data_width_p(data_width_lp))
   axis_source
    (.clk_i(clk), .reset_i(reset)
     ,.tvalid_o(s_tvalid), .tdata_o(s_tdata), .tkeep_o(s_tkeep), .tlast_o(s_tlast)
     ,.tready_i(s_tready));

  bsg_nonsynth_axis_sink
   #(.data_width_p(data_width_lp))
   axis_sink
    (.clk_i(clk), .reset_i(reset)
     ,.tvalid_i(m_tvalid), .tdata_i(m_tdata), .tkeep_i(m_tkeep), .tlast_i(m_tlast)
     ,.tready_o(m_tready));

  // The fifo chain: chain -> fifo_client -> fifo interface -> fifo_master
  // -> chain_m -> store_packer -> command/response device
  logic [addr_width_lp-1:0] fifo_addr;
  data_t fifo_wdata, fifo_rdata;
  strb_t fifo_wmask;
  logic fifo_v, fifo_w, fifo_ready_and, fifo_resp_v, fifo_resp_ready_and;
  `AXIL_WIRES(chain_m)
  `AXIL_WIRES(pk_s)     // chain_m as the store packer sees it
  localparam pk_data_width_lp = 8;
  localparam pk_addr_width_lp = data_width_lp - pk_data_width_lp - 1;
  data_t pk_cmd, pk_resp;
  logic pk_cmd_v, pk_cmd_ready, pk_resp_v, pk_resp_ready;

  bsg_axil_fifo_client
   #(.axil_data_width_p(data_width_lp), .axil_addr_width_p(addr_width_lp))
   fifo_client
    (.clk_i(clk), .reset_i(reset)
     ,.data_o(fifo_wdata), .addr_o(fifo_addr), .v_o(fifo_v), .w_o(fifo_w)
     ,.wmask_o(fifo_wmask), .ready_and_i(fifo_ready_and)
     ,.data_i(fifo_rdata), .v_i(fifo_resp_v), .ready_and_o(fifo_resp_ready_and)
     ,`AXIL_CONNECT(s_axil_, _i, _o, chain));

  bsg_axil_fifo_master
   #(.axil_data_width_p(data_width_lp), .axil_addr_width_p(addr_width_lp))
   fifo_master
    (.clk_i(clk), .reset_i(reset)
     ,.data_i(fifo_wdata), .addr_i(fifo_addr), .v_i(fifo_v), .w_i(fifo_w)
     ,.wmask_i(fifo_wmask), .ready_and_o(fifo_ready_and)
     ,.data_o(fifo_rdata), .v_o(fifo_resp_v), .ready_and_i(fifo_resp_ready_and)
     ,`AXIL_CONNECT(m_axil_, _o, _i, chain_m));

  `AXIL_MONITOR(mon_chain_m, chain_m)
  `AXIL_GLUE(chain_m, pk_s, '1)

  bsg_axil_store_packer
   #(.axil_addr_width_p(addr_width_lp), .axil_data_width_p(data_width_lp)
     ,.payload_data_width_p(pk_data_width_lp))
   store_packer
    (.clk_i(clk), .reset_i(reset)
     ,`AXIL_CONNECT(s_axil_, _i, _o, pk_s)
     ,.data_o(pk_cmd), .v_o(pk_cmd_v), .ready_i(pk_cmd_ready)
     ,.data_i(pk_resp), .v_i(pk_resp_v), .ready_o(pk_resp_ready));

  //--------------------------------------------------------------------------
  // The blocks' tests
  //--------------------------------------------------------------------------
  // Host register access with a timeout, shared by the blocks' sections.
  // Several sections use the host at once, so each takes its response by the
  // index post_*_idx returns.
  task automatic host_write(input addr_t addr, input data_t data, input strb_t strb = '1
                            , input int timeout = 20000);
    int idx;
    host.post_write_idx(addr, data, strb, idx);
    for (int i = 0; host.bresp_log.size() <= idx; i++) begin
      if (i == timeout) $fatal(1, "host write of %h to %h got no response", data, addr);
      @(posedge clk);
    end
    if (host.bresp_log[idx] !== 2'b00) $fatal(1, "host write to %h responded %b", addr, host.bresp_log[idx]);
  endtask

  task automatic host_read(input addr_t addr, output data_t data, input int timeout = 20000);
    int idx;
    host.post_read_idx(addr, idx);
    for (int i = 0; host.rdata_log.size() <= idx; i++) begin
      if (i == timeout) $fatal(1, "host read of %h got no response", addr);
      @(posedge clk);
    end
    if (host.rresp_log[idx] !== 2'b00) $fatal(1, "host read of %h responded %b", addr, host.rresp_log[idx]);
    data = host.rdata_log[idx];
  endtask

  task automatic host_check(input addr_t addr, input data_t mask, input data_t expected, input string what);
    data_t data;
    host_read(addr, data);
    if ((data & mask) !== expected)
      $fatal(1, "%s: read of %h returned %h, expected %h (mask %h)", what, addr, data, expected, mask);
  endtask

  `include "watchdog.svh"
  `include "plic.svh"
  `include "debug.svh"
  `include "host_mem.svh"
  `include "dma.svh"
  `include "ethernet.svh"
  `include "uart.svh"
  `include "irq.svh"
  `include "axis.svh"
  `include "chain.svh"
  `include "interconnect.svh"

  initial begin
    // The ethernet clocks first (from zynq/test/ethernet): clk250, then TX
    // and RX, each reset held for several cycles of its own clock
    @(posedge clk250);
    tx_clk_gen_reset = 1'b0;
    repeat (10) @(posedge clk250);
    clk250_reset = 1'b0;
    repeat (10) @(posedge eth_tx_clk);
    tx_reset = 1'b0;
    repeat (10) @(posedge eth_rx_clk);
    rx_reset = 1'b0;
    // The watchdog's tag client, holding the core in reset
    wd_tag_init();
    repeat (10) @(posedge clk);
    reset = 1'b0;

    // Alone: these check timing or the exact traffic on their ports
    wd_test();   // leaves the watchdog running from here on
    plic_test();
    debug_test();

    // Everything else at once
    fork
      dma_test();
      eth_test();
      uart_test();
      irq_test();
      axis_test();
      chain_test();
      hmem_test();
    join

    wd_stop();
    interconnect_check();

    $display("[PASS] zynq_shell: %0d cycles; host %0d writes, %0d reads; memory %0d writes, %0d reads",
             cycle, host.writes_posted, host.reads_posted, mem.w_addr_log.size(), mem.r_addr_log.size());
    $finish;
  end

  // In cycles, not time: a normal run takes about 42k cycles
  localparam timeout_cycles_lp = 500000;
  initial begin
    repeat (timeout_cycles_lp) @(posedge clk);
    $fatal(1, "timed out after %0d cycles", timeout_cycles_lp);
  end

endmodule
