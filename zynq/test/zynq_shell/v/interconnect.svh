// The demux and mux trees (bsg_axil_demux, bsg_axil_mux), checked once all
// traffic is done:
//   - every host request went to the window its address selects (the demux
//     tree's splits), and every one went somewhere
//   - every request that reached the memory came from the master that owns
//     its address, and each master's requests reached it intact and in the
//     order the master sent them (the mux tree); nothing else reached it
//   - every master got one OKAY response per request
//   - at muxA, where the host's memory path meets the DMA: of the requests
//     it forwarded while both inputs had one waiting, each got at least a
//     quarter

// muxA's arbitration, seen from outside: it buffers each input, so an input
// has a request waiting while it offers one or has one accepted but not yet
// forwarded. Each request it forwards while both have one waiting counts for
// the input it came from (the address tells which).
int fair_aw [2] = '{0, 0}, fair_ar [2] = '{0, 0};
int fa_aw_in [2] = '{0, 0}, fa_aw_out [2] = '{0, 0};
int fa_ar_in [2] = '{0, 0}, fa_ar_out [2] = '{0, 0};
always_ff @(posedge clk) if (!reset) begin
  automatic bit aw_both = (hmem_awvalid  || fa_aw_in[0] > fa_aw_out[0])
                       && (dma_m_awvalid || fa_aw_in[1] > fa_aw_out[1]);
  automatic bit ar_both = (hmem_arvalid  || fa_ar_in[0] > fa_ar_out[0])
                       && (dma_m_arvalid || fa_ar_in[1] > fa_ar_out[1]);
  if (hmem_awvalid & hmem_awready)   fa_aw_in[0] <= fa_aw_in[0] + 1;
  if (dma_m_awvalid & dma_m_awready) fa_aw_in[1] <= fa_aw_in[1] + 1;
  if (hmem_arvalid & hmem_arready)   fa_ar_in[0] <= fa_ar_in[0] + 1;
  if (dma_m_arvalid & dma_m_arready) fa_ar_in[1] <= fa_ar_in[1] + 1;
  if (mA_awvalid & mA_awready) begin
    automatic int k = (owner(mA_awaddr) == e_host) ? 0 : 1;
    fa_aw_out[k] <= fa_aw_out[k] + 1;
    if (aw_both) fair_aw[k] <= fair_aw[k] + 1;
  end
  if (mA_arvalid & mA_arready) begin
    automatic int k = (owner(mA_araddr) == e_host) ? 0 : 1;
    fa_ar_out[k] <= fa_ar_out[k] + 1;
    if (ar_both) fair_ar[k] <= fair_ar[k] + 1;
  end
end

// One window's requests must all be in [lo, hi]
`define CHECK_WINDOW(mon, lo, hi) \
  foreach (mon.w_addr_log[i]) if (mon.w_addr_log[i] < (lo) || mon.w_addr_log[i] > (hi)) \
    $fatal(1, "demux: write to %h reached %s", mon.w_addr_log[i], `"mon`"); \
  foreach (mon.r_addr_log[i]) if (mon.r_addr_log[i] < (lo) || mon.r_addr_log[i] > (hi)) \
    $fatal(1, "demux: read of %h reached %s", mon.r_addr_log[i], `"mon`");

// One master's requests, as its monitor saw them, against the memory's log
`define CHECK_MASTER(mon, who) \
  begin \
    automatic int wi = 0, ri = 0; \
    foreach (mem.w_addr_log[i]) if (owner(mem.w_addr_log[i]) == who) begin \
      if (wi >= mon.w_addr_log.size()) \
        $fatal(1, "mux: write %h <- %h reached the memory, but %s sent only %0d writes", \
               mem.w_addr_log[i], mem.w_data_log[i], `"mon`", mon.w_addr_log.size()); \
      if (mem.w_addr_log[i] !== mon.w_addr_log[wi] || mem.w_data_log[i] !== mon.w_data_log[wi]) \
        $fatal(1, "mux: %s write %0d reached the memory as %h <- %h, sent %h <- %h", `"mon`", wi, \
               mem.w_addr_log[i], mem.w_data_log[i], mon.w_addr_log[wi], mon.w_data_log[wi]); \
      wi++; \
    end \
    foreach (mem.r_addr_log[i]) if (owner(mem.r_addr_log[i]) == who) begin \
      if (ri >= mon.r_addr_log.size() || mem.r_addr_log[i] !== mon.r_addr_log[ri]) \
        $fatal(1, "mux: %s read %0d reached the memory as %h", `"mon`", ri, mem.r_addr_log[i]); \
      ri++; \
    end \
    if (wi != mon.w_addr_log.size() || ri != mon.r_addr_log.size()) \
      $fatal(1, "mux: %s sent %0d writes, %0d reads; %0d, %0d reached the memory", `"mon`", \
             mon.w_addr_log.size(), mon.r_addr_log.size(), wi, ri); \
    if (mon.bresp_log.size() != wi || mon.rdata_log.size() != ri) \
      $fatal(1, "mux: %s got %0d write and %0d read responses for %0d and %0d requests", `"mon`", \
             mon.bresp_log.size(), mon.rdata_log.size(), wi, ri); \
    foreach (mon.bresp_log[i]) if (mon.bresp_log[i] !== 2'b00) $fatal(1, "mux: %s write %0d responded %b", `"mon`", i, mon.bresp_log[i]); \
    foreach (mon.rresp_log[i]) if (mon.rresp_log[i] !== 2'b00) $fatal(1, "mux: %s read %0d responded %b", `"mon`", i, mon.rresp_log[i]); \
    total_w += wi; total_r += ri; \
  end

task automatic interconnect_check();
  automatic int total_w = 0, total_r = 0;
  host.wait_idle();
  repeat (100) @(posedge clk);

  // Demux tree
  `CHECK_WINDOW(mon_plic_d,  plic_win_lp,  debug_win_lp - 1)
  `CHECK_WINDOW(mon_debug_d, debug_win_lp, dma_win_lp - 1)
  `CHECK_WINDOW(mon_dma_d,   dma_win_lp,   eth_win_lp - 1)
  `CHECK_WINDOW(mon_eth_d,   eth_win_lp,   chain_win_lp - 1)
  `CHECK_WINDOW(mon_chain,   chain_win_lp, hmem_win_lp - 1)
  `CHECK_WINDOW(mon_hmem,    hmem_win_lp,  32'hffff_ffff)
  begin
    automatic int w = mon_plic_d.w_addr_log.size() + mon_debug_d.w_addr_log.size() + mon_dma_d.w_addr_log.size()
                    + mon_eth_d.w_addr_log.size() + mon_chain.w_addr_log.size() + mon_hmem.w_addr_log.size();
    automatic int r = mon_plic_d.r_addr_log.size() + mon_debug_d.r_addr_log.size() + mon_dma_d.r_addr_log.size()
                    + mon_eth_d.r_addr_log.size() + mon_chain.r_addr_log.size() + mon_hmem.r_addr_log.size();
    if (w != host.writes_posted || r != host.reads_posted)
      $fatal(1, "demux: the host sent %0d writes and %0d reads; the windows got %0d and %0d",
             host.writes_posted, host.reads_posted, w, r);
    foreach (host.bresp_log[i]) if (host.bresp_log[i] !== 2'b00) $fatal(1, "demux: host write %0d responded %b", i, host.bresp_log[i]);
    foreach (host.rresp_log[i]) if (host.rresp_log[i] !== 2'b00) $fatal(1, "demux: host read %0d responded %b", i, host.rresp_log[i]);
  end

  // Mux tree
  `CHECK_MASTER(mon_hmem,    e_host)
  `CHECK_MASTER(mon_dma_m,   e_dma)
  `CHECK_MASTER(mon_plic_m,  e_plic)
  `CHECK_MASTER(mon_debug_m, e_debug)
  `CHECK_MASTER(mon_ui,      e_uart)
  `CHECK_MASTER(mon_wd_m,    e_wd)
  `CHECK_MASTER(mon_irq_m,   e_irq)
  if (total_w != mem.w_addr_log.size() || total_r != mem.r_addr_log.size())
    $fatal(1, "mux: %0d writes and %0d reads reached the memory, the masters sent %0d and %0d",
           mem.w_addr_log.size(), mem.r_addr_log.size(), total_w, total_r);

  // Fairness at muxA
  for (int ch = 0; ch < 2; ch++) begin
    automatic int h = (ch == 0) ? fair_aw[0] : fair_ar[0];
    automatic int d = (ch == 0) ? fair_aw[1] : fair_ar[1];
    if (h + d < 100)
      $fatal(1, "mux: the host and the DMA competed for only %0d %s grants", h + d, ch ? "read" : "write");
    if (h < (h + d) / 4 || d < (h + d) / 4)
      $fatal(1, "mux: of %0d contended %s grants, the host got %0d and the DMA %0d", h + d, ch ? "read" : "write", h, d);
  end

  $display("[PASS] demux and mux trees: %0d writes, %0d reads routed; contended grants host/DMA %0d/%0d (writes), %0d/%0d (reads)",
           total_w, total_r, fair_aw[0], fair_aw[1], fair_ar[0], fair_ar[1]);
endtask
