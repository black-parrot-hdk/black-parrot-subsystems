// Host to device, through AXI4-Lite.
//
// The host sends random writes and reads of 1 to 8 bytes, at any alignment
// within their size, to a pool of words (including 0 and 0xffff_fff8), with
// random values in every header field but the type, address and size. The
// AXI4-Lite BFM, in the 0x4xxx_xxxx window, sends full-width writes, reads
// (some from an unaligned address), and narrow writes in every byte,
// halfword and word lane, addressed alternately at the byte the strobes
// select and at the word (AXI leaves the low address bits to the strobes).
//
// Checks, link by link:
//  - bp_endpoint_to_fifos: every host message comes out on L2 with the same
//    fields and data; only the reads' responses come back on rev_fifo_o,
//    with the read's fields and the memory's bytes.
//  - bp_axil_master: each L2 write is one AXI4-Lite write to its address,
//    strobing exactly its bytes with its data; each read is one read of its
//    word; L2's responses carry their requests' headers, in order.
//  - bsg_axil_mux: what comes out on ac is, for each master, exactly what it
//    sent, in order.
//  - bp_axil_client: each ac write is one L1 write at the address and of the
//    size its strobes select, with those bytes as data; each read is an
//    8-byte L1 read of its word; both with the client's lce_id and did.
//  - end to end: every read returns the bytes the memory holds, and every
//    AXI4-Lite response is OKAY.

localparam num_host_msgs_lp  = 600;
localparam num_host_words_lp = 32;
localparam num_bfm_words_lp  = 64;
localparam num_bfm_writes_lp = 200;
localparam addr_t bfm_win_lp       = 32'h4000_0000;
localparam addr_t bfm_win_mask_lp  = 32'h0fff_ffff;
localparam addr_t bfm_narrow_lp    = 32'h4800_0000;

function automatic bit is_bfm_addr(addr_t a);
  return (a & ~bfm_win_mask_lp) == bfm_win_lp;
endfunction

function automatic addr_t word_of(addr_t a);
  return a & ~addr_t'(strb_width_lp-1);
endfunction

// Bytes the BedRock memory holds
logic [7:0] model [logic [paddr_width_p-1:0]];

function automatic logic [7:0] expected_byte(logic [paddr_width_p-1:0] a);
  return model.exists(a) ? model[a] : mem.init_byte(a);
endfunction

function automatic data_t expected_word(addr_t a);
  data_t r;
  for (int i = 0; i < strb_width_lp; i++) r[8*i+:8] = expected_byte(paddr_width_p'(word_of(a)) + i);
  return r;
endfunction

aligned_msg_s host_exp_rev [$];
int host_posted = 0, host_reads = 0;

task automatic host_to_device();
  automatic addr_t words [num_host_words_lp];
  words[0] = '0;
  words[1] = {addr_width_lp{1'b1}} << 3;
  for (int i = 2; i < num_host_words_lp; i++)
    do words[i] = word_of($urandom()); while (is_bfm_addr(words[i]));

  for (int i = 0; i < num_host_msgs_lp; i++) begin
    automatic int lg = $urandom_range(3);
    automatic int n = 1 << lg;
    automatic logic [paddr_width_p-1:0] a = paddr_width_p'(words[$urandom_range(num_host_words_lp-1)])
                                             + ($urandom_range(7) & ~(n - 1));
    automatic bit w = $urandom_range(1);
    automatic bp_bedrock_mem_fwd_header_s h = rand_header(w ? e_bedrock_mem_wr : e_bedrock_mem_rd, a, lg);
    // BedRock data starts at the LSB, replicated across the bus
    automatic logic [63:0] d = replicate64({$urandom(), $urandom()}, n);
    automatic aligned_msg_s m = to_aligned(h, d);
    if (w)
      for (int b = 0; b < n; b++) model[a+b] = d[8*b+:8];
    else begin
      automatic aligned_msg_s r = m;
      for (int b = 0; b < n; b++) r.data[8*b+:8] = expected_byte(a + b);
      host_exp_rev.push_back(r);
      host_reads++;
    end
    host_send_q.push_back(m);
    host_posted++;
    while (host_send_q.size() > 4) @(posedge clk);
  end
  while (host_send_q.size() != 0 || mon_l2.rev_header_log.size() != host_posted
         || host_rev_got.size() != host_exp_rev.size()) @(posedge clk);
endtask

int bfm_narrow_writes = 0;

// The AXI4-Lite BFM's reads, with the word each must return
int    bfm_read_idx [$];
addr_t bfm_read_addr [$];
data_t bfm_read_exp [$];

task automatic bfm_reads(input addr_t addrs [$], input bit unaligned);
  foreach (addrs[i]) begin
    automatic addr_t off = (unaligned && i % 3 == 0) ? addr_t'($urandom_range(strb_width_lp-1)) : '0;
    automatic int idx;
    axil_bfm.post_read_idx(addrs[i] + off, idx);
    bfm_read_idx.push_back(idx);
    bfm_read_addr.push_back(addrs[i] + off);
    bfm_read_exp.push_back(expected_word(addrs[i]));
  end
  axil_bfm.wait_idle();
endtask

task automatic axil_bfm_test();
  automatic addr_t addrs [$];
  automatic addr_t narrow [$];
  addrs.push_back(bfm_win_lp);
  addrs.push_back(word_of(bfm_win_lp | bfm_win_mask_lp));
  for (int i = 2; i < num_bfm_words_lp; i++)
    addrs.push_back(bfm_win_lp | word_of($urandom() & bfm_win_mask_lp & ~(bfm_narrow_lp & bfm_win_mask_lp)));

  // Full-width writes, then every word read back, some through an unaligned
  // address in the same word
  for (int i = 0; i < num_bfm_writes_lp; i++) begin
    automatic addr_t a = addrs[$urandom_range(num_bfm_words_lp-1)];
    automatic data_t d = {$urandom(), $urandom()};
    axil_bfm.post_write(a, d, '1);
    for (int b = 0; b < strb_width_lp; b++) model[paddr_width_p'(a)+b] = d[8*b+:8];
  end
  axil_bfm.wait_idle();
  bfm_reads(addrs, 1'b1);

  // Narrow writes: every byte, halfword and word lane of a fresh word,
  // addressed alternately at the selected byte and at the word
  for (int lg = 0; lg < 3; lg++)
    for (int off = 0; off < strb_width_lp; off += (1 << lg)) begin
      automatic addr_t w = bfm_narrow_lp + 32'h100*bfm_narrow_writes;
      automatic data_t d = {$urandom(), $urandom()};
      automatic strb_t s = ((1 << (1 << lg)) - 1) << off;
      axil_bfm.post_write(bfm_narrow_writes % 2 ? w : w + off, d, s);
      for (int b = off; b < off + (1 << lg); b++) model[paddr_width_p'(w)+b] = d[8*b+:8];
      narrow.push_back(w);
      bfm_narrow_writes++;
    end
  axil_bfm.wait_idle();
  bfm_reads(narrow, 1'b0);
endtask

task automatic check_host_to_device();
  // bp_endpoint_to_fifos, host to device
  if (mon_l2.fwd_header_log.size() != host_sent.size())
    $fatal(1, "endpoint: %0d mem_fwd_o messages, host sent %0d", mon_l2.fwd_header_log.size(), host_sent.size());
  foreach (host_sent[i]) begin
    automatic bp_bedrock_mem_fwd_header_s h = mon_l2.fwd_header_log[i];
    automatic logic [bedrock_fill_width_p-1:0] d = mon_l2.fwd_data_log[i];
    automatic aligned_msg_s exp = host_sent[i];
    if (to_aligned(h, exp.data) !== exp)
      $fatal(1, "endpoint: host message %0d %s became mem_fwd_o %s", i, msg_str(exp), msg_str(to_aligned(h, exp.data)));
    if (d[0+:64] !== exp.data)
      $fatal(1, "endpoint: host message %0d data %h became mem_fwd_o data %h", i, exp.data, d);
  end
  if (host_rev_got.size() != host_exp_rev.size())
    $fatal(1, "endpoint: %0d responses on rev_fifo_o, expected %0d (one per read)"
           , host_rev_got.size(), host_exp_rev.size());
  foreach (host_exp_rev[i]) begin
    automatic aligned_msg_s got = host_rev_got[i];
    automatic aligned_msg_s exp = host_exp_rev[i];
    for (int b = 1 << exp.size; b < 8; b++) got.data[8*b+:8] = exp.data[8*b+:8];
    if (got !== exp)
      $fatal(1, "endpoint: rev_fifo_o response %0d is %s, expected %s", i, msg_str(host_rev_got[i]), msg_str(exp));
  end
  // bp_axil_master answers in order, each response with its request's header
  if (mon_l2.rev_header_log.size() != mon_l2.fwd_header_log.size())
    $fatal(1, "axil_master: %0d responses to %0d requests", mon_l2.rev_header_log.size(), mon_l2.fwd_header_log.size());
  foreach (mon_l2.rev_header_log[i])
    if (mon_l2.rev_header_log[i] !== mon_l2.fwd_header_log[i])
      $fatal(1, "axil_master: response %0d header %s, expected %s", i
             , hdr_str(mon_l2.rev_header_log[i]), hdr_str(mon_l2.fwd_header_log[i]));
  $display("[PASS] host -> bp_endpoint_to_fifos -> bp_axil_master: %0d messages (%0d reads)", host_posted, host_reads);
endtask

// bp_axil_client's BedRock request for an AXI4-Lite request
function automatic bp_bedrock_mem_fwd_header_s client_header
  (bp_bedrock_fwd_type_e t, addr_t a, bp_bedrock_msg_size_e s);
  bp_bedrock_mem_fwd_header_s h = '0;
  h.msg_type.fwd   = t;
  h.addr           = paddr_width_p'(a);
  h.size           = s;
  h.payload.lce_id  = axil_lce_id_lp;
  h.payload.src_did = axil_did_lp;
  return h;
endfunction

task automatic check_axil_links();
  automatic int wi = 0, ri = 0, am_w = 0, am_r = 0, ab_w = 0, ab_r = 0;

  // bp_axil_master: L2 -> am
  foreach (mon_l2.fwd_header_log[i]) begin
    automatic bp_bedrock_mem_fwd_header_s h = mon_l2.fwd_header_log[i];
    automatic logic [bedrock_fill_width_p-1:0] d = mon_l2.fwd_data_log[i];
    automatic int n = 1 << h.size;
    automatic addr_t a = addr_t'(h.addr);
    automatic int off = a % strb_width_lp;
    if (h.msg_type.fwd == e_bedrock_mem_wr) begin
      automatic strb_t s = strb_t'(((1 << n) - 1) << off);
      if (wi >= mon_am.w_addr_log.size()) $fatal(1, "axil_master: write %s never reached AXI", hdr_str(h));
      if (mon_am.w_addr_log[wi] !== a || mon_am.w_strb_log[wi] !== s)
        $fatal(1, "axil_master: write %0d (%s) went to %h strobes %b, expected %h strobes %b", wi, hdr_str(h)
               , mon_am.w_addr_log[wi], mon_am.w_strb_log[wi], a, s);
      for (int b = 0; b < n; b++)
        if (mon_am.w_data_log[wi][8*(off+b)+:8] !== d[8*b+:8])
          $fatal(1, "axil_master: write %0d (%s) data %h, byte %0d should be %h", wi, hdr_str(h)
                 , mon_am.w_data_log[wi], b, d[8*b+:8]);
      wi++;
    end else begin
      if (ri >= mon_am.r_addr_log.size()) $fatal(1, "axil_master: read %s never reached AXI", hdr_str(h));
      if (word_of(mon_am.r_addr_log[ri]) !== word_of(a))
        $fatal(1, "axil_master: read %0d (%s) from %h", ri, hdr_str(h), mon_am.r_addr_log[ri]);
      ri++;
    end
  end
  if (wi != mon_am.w_addr_log.size() || ri != mon_am.r_addr_log.size())
    $fatal(1, "axil_master: %0d AXI writes and %0d reads for %0d and %0d requests"
           , mon_am.w_addr_log.size(), mon_am.r_addr_log.size(), wi, ri);

  // bsg_axil_mux: ac carries each master's requests, in order
  foreach (mon_ac.w_addr_log[i]) begin
    automatic addr_t a = mon_ac.w_addr_log[i];
    automatic bit b = is_bfm_addr(a);
    automatic int k = b ? ab_w++ : am_w++;
    automatic addr_t ea = b ? mon_ab.w_addr_log[k] : mon_am.w_addr_log[k];
    automatic data_t ed = b ? mon_ab.w_data_log[k] : mon_am.w_data_log[k];
    automatic strb_t es = b ? mon_ab.w_strb_log[k] : mon_am.w_strb_log[k];
    if (a !== ea || mon_ac.w_data_log[i] !== ed || mon_ac.w_strb_log[i] !== es)
      $fatal(1, "axil_mux: write %0d is %h/%h/%b, %s's write %0d was %h/%h/%b", i, a, mon_ac.w_data_log[i]
             , mon_ac.w_strb_log[i], b ? "the BFM" : "axil_master", k, ea, ed, es);
  end
  foreach (mon_ac.r_addr_log[i]) begin
    automatic addr_t a = mon_ac.r_addr_log[i];
    automatic bit b = is_bfm_addr(a);
    automatic int k = b ? ab_r++ : am_r++;
    automatic addr_t ea = b ? mon_ab.r_addr_log[k] : mon_am.r_addr_log[k];
    if (a !== ea)
      $fatal(1, "axil_mux: read %0d from %h, %s's read %0d was from %h", i, a, b ? "the BFM" : "axil_master", k, ea);
  end
  if (am_w != mon_am.w_addr_log.size() || am_r != mon_am.r_addr_log.size()
      || ab_w != mon_ab.w_addr_log.size() || ab_r != mon_ab.r_addr_log.size())
    $fatal(1, "axil_mux: passed %0d/%0d of axil_master's writes/reads (sent %0d/%0d) and %0d/%0d of the BFM's (sent %0d/%0d)"
           , am_w, am_r, mon_am.w_addr_log.size(), mon_am.r_addr_log.size()
           , ab_w, ab_r, mon_ab.w_addr_log.size(), mon_ab.r_addr_log.size());

  // bp_axil_client: ac -> L1
  wi = 0; ri = 0;
  foreach (mon_l1.fwd_header_log[i]) begin
    automatic bp_bedrock_mem_fwd_header_s h = mon_l1.fwd_header_log[i];
    automatic bp_bedrock_mem_fwd_header_s exp;
    if (h.msg_type.fwd == e_bedrock_mem_wr) begin
      automatic strb_t s;
      automatic int first = 0, n;
      automatic data_t wd;
      if (wi >= mon_ac.w_addr_log.size()) $fatal(1, "axil_client: unexpected write %s", hdr_str(h));
      s = mon_ac.w_strb_log[wi];
      wd = mon_ac.w_data_log[wi];
      while (!s[first]) first++;
      n = $countones(s);
      exp = client_header(e_bedrock_mem_wr, word_of(mon_ac.w_addr_log[wi]) + first, bp_bedrock_msg_size_e'($clog2(n)));
      if (h !== exp)
        $fatal(1, "axil_client: AXI write %0d to %h strobes %b became %s, expected %s", wi
               , mon_ac.w_addr_log[wi], s, hdr_str(h), hdr_str(exp));
      for (int b = 0; b < n; b++)
        if (mon_l1.fwd_data_log[i][8*b+:8] !== wd[8*(first+b)+:8])
          $fatal(1, "axil_client: AXI write %0d data %h strobes %b became data %h", wi, wd, s, mon_l1.fwd_data_log[i]);
      wi++;
    end else begin
      if (ri >= mon_ac.r_addr_log.size()) $fatal(1, "axil_client: unexpected read %s", hdr_str(h));
      exp = client_header(e_bedrock_mem_rd, word_of(mon_ac.r_addr_log[ri]), e_bedrock_msg_size_8);
      if (h !== exp)
        $fatal(1, "axil_client: AXI read %0d from %h became %s, expected %s", ri, mon_ac.r_addr_log[ri]
               , hdr_str(h), hdr_str(exp));
      ri++;
    end
  end
  if (wi != mon_ac.w_addr_log.size() || ri != mon_ac.r_addr_log.size())
    $fatal(1, "axil_client: %0d BedRock writes and %0d reads for %0d and %0d AXI requests"
           , wi, ri, mon_ac.w_addr_log.size(), mon_ac.r_addr_log.size());

  // Responses: all OKAY, and the BFM's reads return the memory's word
  foreach (mon_ac.bresp_log[i]) if (mon_ac.bresp_log[i] !== 2'b00) $fatal(1, "axil_client: write %0d responded %b", i, mon_ac.bresp_log[i]);
  foreach (mon_ac.rresp_log[i]) if (mon_ac.rresp_log[i] !== 2'b00) $fatal(1, "axil_client: read %0d responded %b", i, mon_ac.rresp_log[i]);
  foreach (bfm_read_idx[i])
    if (axil_bfm.rdata_log[bfm_read_idx[i]] !== bfm_read_exp[i])
      $fatal(1, "axil_client: BFM read of %h returned %h, expected %h", bfm_read_addr[i]
             , axil_bfm.rdata_log[bfm_read_idx[i]], bfm_read_exp[i]);
  // The memory, byte by byte, in every word written: each write changed
  // exactly its own bytes
  begin
    automatic bit seen [logic [paddr_width_p-1:0]];
    foreach (model[a]) begin
      automatic logic [paddr_width_p-1:0] w = a & ~paddr_width_p'(strb_width_lp-1);
      if (!seen.exists(w)) begin
        seen[w] = 1'b1;
        for (int b = 0; b < strb_width_lp; b++)
          if (mem.load_byte(w+b) !== expected_byte(w+b))
            $fatal(1, "memory byte %h is %h, expected %h", w+b, mem.load_byte(w+b), expected_byte(w+b));
      end
    end
  end
  $display("[PASS] bp_axil_master -> bsg_axil_mux -> bp_axil_client: %0d writes (%0d narrow from the BFM) and %0d reads"
           , mon_ac.w_addr_log.size(), bfm_narrow_writes, mon_ac.r_addr_log.size());
endtask
