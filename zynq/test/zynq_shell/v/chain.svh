// The fifo chain: bsg_axil_fifo_client -> fifo interface ->
// bsg_axil_fifo_master -> bsg_axil_store_packer -> a device modelled here.
//
// The host sends random writes (unaligned addresses, random byte strobes) and
// reads into the chain's window. Checked on the way:
//   - the fifo interface carries every write with its address, data and mask
//     unchanged, every read with its address aligned, and one response per
//     request
//   - the fifo master puts them on its AXI port the same way
//   - the store packer turns each into one command on data_o,
//     {write_not_read, addr[pk_addr_width_lp-1:0], data[pk_data_width_lp-1:0]}
//     (data zero for reads), in order, with at most one outstanding; a read
//     then returns the device's next word on data_i unchanged
//   - every write is acknowledged with OKAY
// The device is a byte memory indexed by the command's address field, which
// answers reads after a random delay with {0, addr, byte}. Pool entries 2 and
// 3 alias 0 and 1 above the payload address field, so the dropped address
// bits must really be dropped. 0x0400_0000 and 0x7fff_fffc, the window's
// edges, are in the pool too.

localparam chain_num_addrs_lp  = 64;
localparam chain_num_writes_lp = 400;

typedef logic [pk_addr_width_lp-1:0] pk_addr_t;
typedef logic [pk_data_width_lp-1:0] pk_data_t;

// The device: a byte memory, with bytes never written reading as init
pk_data_t pk_dev_mem [pk_addr_t];
data_t pk_cmd_log [$];
logic pk_read_pending;
int pk_outstanding;

function automatic pk_data_t pk_init_byte(pk_addr_t a);
  return pk_data_t'(a) ^ 8'h5a;
endfunction

function automatic data_t pk_read_word(pk_addr_t a, pk_data_t d);
  return {1'b0, a, d};
endfunction

// The payload address field of a request's address
function automatic pk_addr_t paddr(addr_t a);
  return a[0+:pk_addr_width_lp];
endfunction

always_ff @(posedge clk) begin
  if (reset) begin
    pk_cmd_ready    <= 1'b0;
    pk_resp_v       <= 1'b0;
    pk_read_pending <= 1'b0;
    pk_outstanding  <= 0;
  end else begin
    automatic int outstanding_n = pk_outstanding;
    // Garbage on data_i except while answering a read
    if (~pk_read_pending) pk_resp <= $urandom();
    if (pk_cmd_v & pk_cmd_ready) begin
      automatic logic     w = pk_cmd[data_width_lp-1];
      automatic pk_addr_t a = pk_cmd[pk_data_width_lp+:pk_addr_width_lp];
      automatic pk_data_t d = pk_cmd[0+:pk_data_width_lp];
      if (pk_outstanding != 0)
        $fatal(1, "store packer: command %h accepted with %0d outstanding", pk_cmd, pk_outstanding);
      pk_cmd_log.push_back(pk_cmd);
      outstanding_n++;
      if (w) pk_dev_mem[a] = d;
      else begin
        pk_resp         <= pk_read_word(a, pk_dev_mem.exists(a) ? pk_dev_mem[a] : pk_init_byte(a));
        pk_read_pending <= 1'b1;
      end
    end
    if (chain_m_bvalid & chain_m_bready) outstanding_n--;
    if (chain_m_rvalid & chain_m_rready) outstanding_n--;
    pk_outstanding <= outstanding_n;
    if (pk_resp_v & pk_resp_ready) begin
      pk_resp_v       <= 1'b0;
      pk_read_pending <= 1'b0;
    end else if (pk_read_pending & ~pk_resp_v & ($urandom_range(3) != 0))
      pk_resp_v <= 1'b1;
    pk_cmd_ready <= ($urandom_range(3) != 0);
  end
end

// What crossed the fifo interface
addr_t fifo_waddr_log [$], fifo_raddr_log [$];
data_t fifo_wdata_log [$];
strb_t fifo_wmask_log [$];
int fifo_resps = 0;
always @(posedge clk) if (~reset) begin
  if (fifo_v & fifo_ready_and) begin
    if (fifo_w) begin
      fifo_waddr_log.push_back(fifo_addr);
      fifo_wdata_log.push_back(fifo_wdata);
      fifo_wmask_log.push_back(fifo_wmask);
    end else
      fifo_raddr_log.push_back(fifo_addr);
  end
  if (fifo_resp_v & fifo_resp_ready_and) fifo_resps++;
  if (chain_m_awvalid && chain_m_awprot !== e_axi_prot_dsn) $fatal(1, "fifo master: awprot %b", chain_m_awprot);
  if (chain_m_arvalid && chain_m_arprot !== e_axi_prot_dsn) $fatal(1, "fifo master: arprot %b", chain_m_arprot);
end

task automatic chain_test();
  automatic addr_t addrs [chain_num_addrs_lp];
  automatic pk_data_t model [pk_addr_t];
  // What the host sent, in order, and the host log index of each response
  automatic addr_t sent_waddr [$], sent_raddr [$];
  automatic data_t sent_wdata [$];
  automatic strb_t sent_wstrb [$];
  automatic int    widx [$], ridx [$];
  automatic data_t exp_rdata [$];
  automatic data_t wcmds [$], rcmds [$];

  // Word-aligned pool entries in 0x0400_0000-0x0fff_fff8; odd entries have
  // address bit 2 set, so writes (even) and reads (odd) can be kept apart
  for (int i = 0; i < chain_num_addrs_lp; i++)
    addrs[i] = 32'h0400_0000 + ({$urandom()} & 32'h0bff_fff0) + 32'(4 * (i & 1));
  addrs[2] = addrs[0] ^ (32'h1 << pk_addr_width_lp);
  addrs[3] = addrs[1] ^ 32'h3000_0000;
  addrs[4] = 32'h0400_0000;
  addrs[5] = 32'h7fff_fffc;

  // Writes, then read every address back; then reads and writes in flight
  // together, to the two halves of the pool so the result doesn't depend on
  // read/write ordering
  for (int phase = 0; phase < 3; phase++) begin
    automatic int n = (phase == 1) ? chain_num_addrs_lp : chain_num_writes_lp;
    for (int i = 0; i < n; i++) begin
      automatic int k = $urandom_range(chain_num_addrs_lp/2-1);
      automatic bit is_write = (phase == 0) || (phase == 2 && $urandom_range(1) != 0);
      automatic addr_t a = (phase == 0) ? addrs[$urandom_range(chain_num_addrs_lp-1)]
                         : (phase == 1) ? addrs[i]
                         : is_write ? addrs[2*k] : addrs[2*k+1];
      a |= addr_t'($urandom_range(strb_width_lp-1));
      if (is_write) begin
        automatic data_t d = $urandom();
        automatic strb_t s = ($urandom_range(1) != 0) ? '1 : strb_width_lp'($urandom());
        automatic int idx;
        host.post_write_idx(a, d, s, idx);
        model[paddr(a)] = d[0+:pk_data_width_lp];
        sent_waddr.push_back(a); sent_wdata.push_back(d); sent_wstrb.push_back(s);
        widx.push_back(idx);
      end else begin
        automatic int idx;
        automatic pk_addr_t p = paddr(word(a));
        host.post_read_idx(a, idx);
        sent_raddr.push_back(a);
        ridx.push_back(idx);
        exp_rdata.push_back(pk_read_word(p, model.exists(p) ? model[p] : pk_init_byte(p)));
      end
    end
    // Before the next phase, wait for this one's responses
    while ((widx.size() != 0 && host.bresp_log.size() <= widx[$])
           || (ridx.size() != 0 && host.rdata_log.size() <= ridx[$])) @(posedge clk);
  end

  foreach (ridx[i]) begin
    if (host.rdata_log[ridx[i]] !== exp_rdata[i])
      $fatal(1, "chain: read %0d of %h returned %h, expected %h", i, sent_raddr[i], host.rdata_log[ridx[i]], exp_rdata[i]);
    if (host.rresp_log[ridx[i]] !== 2'b00)
      $fatal(1, "chain: read %0d of %h responded %b", i, sent_raddr[i], host.rresp_log[ridx[i]]);
  end
  foreach (widx[i])
    if (host.bresp_log[widx[i]] !== 2'b00) $fatal(1, "chain: write %0d to %h responded %b", i, sent_waddr[i], host.bresp_log[widx[i]]);

  // The demux delivered them unchanged, in order
  if (mon_chain.w_addr_log.size() != sent_waddr.size() || mon_chain.r_addr_log.size() != sent_raddr.size())
    $fatal(1, "chain: %0d writes, %0d reads sent; %0d, %0d reached the window",
           sent_waddr.size(), sent_raddr.size(), mon_chain.w_addr_log.size(), mon_chain.r_addr_log.size());
  foreach (sent_waddr[i])
    if (mon_chain.w_addr_log[i] !== sent_waddr[i] || mon_chain.w_data_log[i] !== sent_wdata[i] || mon_chain.w_strb_log[i] !== sent_wstrb[i])
      $fatal(1, "chain: write %0d reached the window as %h <- %h mask %b, expected %h <- %h mask %b", i,
             mon_chain.w_addr_log[i], mon_chain.w_data_log[i], mon_chain.w_strb_log[i], sent_waddr[i], sent_wdata[i], sent_wstrb[i]);
  foreach (sent_raddr[i])
    if (mon_chain.r_addr_log[i] !== sent_raddr[i])
      $fatal(1, "chain: read %0d reached the window as %h, expected %h", i, mon_chain.r_addr_log[i], sent_raddr[i]);

  // The fifo interface carried each request unchanged (read addresses
  // aligned), in order, and returned one response per request
  if (fifo_waddr_log.size() != sent_waddr.size() || fifo_raddr_log.size() != sent_raddr.size())
    $fatal(1, "fifo client: %0d writes, %0d reads sent; %0d, %0d crossed the fifo interface",
           sent_waddr.size(), sent_raddr.size(), fifo_waddr_log.size(), fifo_raddr_log.size());
  foreach (sent_waddr[i])
    if (fifo_waddr_log[i] !== sent_waddr[i] || fifo_wdata_log[i] !== sent_wdata[i] || fifo_wmask_log[i] !== sent_wstrb[i])
      $fatal(1, "fifo client: write %0d crossed the fifo interface as %h <- %h mask %b, expected %h <- %h mask %b", i,
             fifo_waddr_log[i], fifo_wdata_log[i], fifo_wmask_log[i], sent_waddr[i], sent_wdata[i], sent_wstrb[i]);
  foreach (sent_raddr[i])
    if (fifo_raddr_log[i] !== word(sent_raddr[i]))
      $fatal(1, "fifo client: read %0d of %h crossed the fifo interface as %h, expected %h",
             i, sent_raddr[i], fifo_raddr_log[i], word(sent_raddr[i]));
  if (fifo_resps != sent_waddr.size() + sent_raddr.size())
    $fatal(1, "fifo master: %0d requests crossed the fifo interface, %0d responses", sent_waddr.size() + sent_raddr.size(), fifo_resps);

  // ... the fifo master put them on its AXI port unchanged
  if (mon_chain_m.w_addr_log.size() != sent_waddr.size() || mon_chain_m.r_addr_log.size() != sent_raddr.size())
    $fatal(1, "fifo master: %0d writes, %0d reads sent; %0d, %0d on its AXI port",
           sent_waddr.size(), sent_raddr.size(), mon_chain_m.w_addr_log.size(), mon_chain_m.r_addr_log.size());
  foreach (sent_waddr[i])
    if (mon_chain_m.w_addr_log[i] !== sent_waddr[i] || mon_chain_m.w_data_log[i] !== sent_wdata[i] || mon_chain_m.w_strb_log[i] !== sent_wstrb[i])
      $fatal(1, "fifo master: write %0d went out as %h <- %h mask %b, expected %h <- %h mask %b", i,
             mon_chain_m.w_addr_log[i], mon_chain_m.w_data_log[i], mon_chain_m.w_strb_log[i], sent_waddr[i], sent_wdata[i], sent_wstrb[i]);
  foreach (sent_raddr[i])
    if (mon_chain_m.r_addr_log[i] !== word(sent_raddr[i]))
      $fatal(1, "fifo master: read %0d went out as %h, expected %h", i, mon_chain_m.r_addr_log[i], word(sent_raddr[i]));

  // ... and the packer made one command of each, with the right fields
  foreach (pk_cmd_log[i])
    if (pk_cmd_log[i][data_width_lp-1]) wcmds.push_back(pk_cmd_log[i]); else rcmds.push_back(pk_cmd_log[i]);
  if (wcmds.size() != sent_waddr.size() || rcmds.size() != sent_raddr.size())
    $fatal(1, "store packer: %0d writes, %0d reads sent; %0d write, %0d read commands",
           sent_waddr.size(), sent_raddr.size(), wcmds.size(), rcmds.size());
  foreach (wcmds[i])
    if (wcmds[i] !== {1'b1, paddr(sent_waddr[i]), sent_wdata[i][0+:pk_data_width_lp]})
      $fatal(1, "store packer: write %0d of %h <- %h packed as %h", i, sent_waddr[i], sent_wdata[i], wcmds[i]);
  foreach (rcmds[i])
    if (rcmds[i] !== {1'b0, paddr(word(sent_raddr[i])), pk_data_t'(0)})
      $fatal(1, "store packer: read %0d of %h packed as %h", i, sent_raddr[i], rcmds[i]);

  $display("[PASS] fifo_client -> fifo_master -> store_packer: %0d writes, %0d reads",
           sent_waddr.size(), sent_raddr.size());
endtask
