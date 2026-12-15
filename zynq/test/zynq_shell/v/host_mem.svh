// The host's own memory traffic (0x8000_0000 and up): random writes (random
// byte strobes) and reads, several outstanding with random backpressure,
// through the demux tree and the mux tree, while every other block uses them
// too. Writes, then every pool address read back, then reads and writes in
// flight together (to disjoint halves of the pool, so the result doesn't
// depend on read/write ordering); every read must return the data last
// written there, and every write must be acknowledged with OKAY.
// 0x8000_0000, the demux's split address, and the top word are in the pool.

localparam hmem_num_addrs_lp  = 128;
localparam hmem_num_writes_lp = 1500;

int hmem_phase = 0; // 0 writes, 1 read back, 2 mixed, 3 done

task automatic hmem_test();
  automatic addr_t addrs [hmem_num_addrs_lp];
  automatic data_t model [addr_t];
  automatic addr_t raddr [$];
  automatic int    ridx [$], widx [$];
  automatic data_t exp_rdata [$];

  for (int i = 0; i < hmem_num_addrs_lp; i++)
    addrs[i] = hmem_win_lp | word({$urandom()});
  addrs[0] = hmem_win_lp;
  addrs[1] = 32'hffff_fffc;

  for (int phase = 0; phase < 3; phase++) begin
    automatic int n = (phase == 1) ? hmem_num_addrs_lp : hmem_num_writes_lp;
    hmem_phase = phase;
    for (int i = 0; i < n; i++) begin
      automatic int k = $urandom_range(hmem_num_addrs_lp/2-1);
      automatic bit is_write = (phase == 0) || (phase == 2 && $urandom_range(1) != 0);
      automatic addr_t a = (phase == 0) ? addrs[$urandom_range(hmem_num_addrs_lp-1)]
                         : (phase == 1) ? addrs[i]
                         : is_write ? addrs[2*k] : addrs[2*k+1];
      automatic data_t e = model.exists(a) ? model[a] : mem.init_data(a);
      automatic int idx;
      if (is_write) begin
        automatic data_t d = $urandom();
        // Strobes are mostly full, sometimes partial (possibly none)
        automatic strb_t s = ($urandom_range(1) != 0) ? '1 : strb_width_lp'($urandom());
        host.post_write_idx(a, d, s, idx);
        for (int b = 0; b < strb_width_lp; b++)
          if (s[b]) e[8*b+:8] = d[8*b+:8];
        model[a] = e;
        widx.push_back(idx);
      end else begin
        host.post_read_idx(a, idx);
        raddr.push_back(a);
        ridx.push_back(idx);
        exp_rdata.push_back(e);
      end
    end
    // Before the next phase, wait for this one's responses
    while ((widx.size() != 0 && host.bresp_log.size() <= widx[$])
           || (ridx.size() != 0 && host.rdata_log.size() <= ridx[$])) @(posedge clk);
  end
  hmem_phase = 3;

  foreach (ridx[i]) begin
    if (host.rdata_log[ridx[i]] !== exp_rdata[i])
      $fatal(1, "host memory: read %0d of %h returned %h, expected %h", i, raddr[i], host.rdata_log[ridx[i]], exp_rdata[i]);
    if (host.rresp_log[ridx[i]] !== 2'b00)
      $fatal(1, "host memory: read %0d of %h responded %b", i, raddr[i], host.rresp_log[ridx[i]]);
  end
  foreach (widx[i])
    if (host.bresp_log[widx[i]] !== 2'b00) $fatal(1, "host memory: write %0d responded %b", i, host.bresp_log[widx[i]]);
  foreach (model[a])
    if (mem.load(a) !== model[a]) $fatal(1, "host memory: memory at %h holds %h, expected %h", a, mem.load(a), model[a]);
  $display("[PASS] host memory: %0d writes, %0d reads", widx.size(), ridx.size());
endtask
