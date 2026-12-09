// Device to host, through bp_endpoint_to_fifos.
//
// The BedRock BFM sends random writes and reads of 1 to 8 bytes, each to
// its own address in the upper half of the address space, with random
// values in every header field but the type, address and size, several
// outstanding; they merge on L4 with bp_me_wb_client's requests. Checks:
//  - every L4 message comes out on fwd_fifo_o as an aligned message with
//    the same fields and data;
//  - writes are acknowledged at once on L4 with their own header; reads are
//    answered with the read's header and the data the host replied (write
//    acks can overtake waiting reads, so the BFM's responses are matched by
//    address).

localparam num_bf_msgs_lp = 600;

bp_bedrock_mem_fwd_header_s bf_sent [$];
logic [63:0]                bf_sent_data [$];
int bf_reads = 0;

task automatic bp_to_host();
  for (int i = 0; i < num_bf_msgs_lp; i++) begin
    automatic int lg = $urandom_range(3);
    automatic bit w = $urandom_range(1);
    automatic logic [paddr_width_p-1:0] a = (paddr_width_p'(1) << (paddr_width_p-1)) + 8*i;
    automatic bp_bedrock_mem_fwd_header_s h = rand_header(w ? e_bedrock_mem_wr : e_bedrock_mem_rd, a, lg);
    automatic logic [bedrock_fill_width_p-1:0] d;
    for (int b = 0; b < bedrock_fill_width_p; b += 32) d[b+:32] = $urandom();
    bf_sent.push_back(h);
    bf_sent_data.push_back(d[0+:64]);
    bf_reads += !w;
    bedrock_bfm.post(h, d);
  end
  bedrock_bfm.wait_idle();
endtask

task automatic check_device_to_host();
  automatic int j = 0, k = 0;
  automatic logic [63:0] reply_data [logic [63:0]];

  // The merge: L4 carries L3's and the BFM's messages, each in order
  foreach (mon_l4.fwd_header_log[i]) begin
    automatic bp_bedrock_mem_fwd_header_s h = mon_l4.fwd_header_log[i];
    if (from_bfm(64'(h.addr))) begin
      if (h !== bf_sent[j] || mon_l4.fwd_data_log[i][0+:64] !== bf_sent_data[j])
        $fatal(1, "merge: L4 message %0d %s, the BFM's message %0d was %s", i, hdr_str(h), j, hdr_str(bf_sent[j]));
      j++;
    end else begin
      if (h !== mon_l3.fwd_header_log[k] || mon_l4.fwd_data_log[i] !== mon_l3.fwd_data_log[k])
        $fatal(1, "merge: L4 message %0d %s, L3's message %0d was %s", i, hdr_str(h), k, hdr_str(mon_l3.fwd_header_log[k]));
      k++;
    end
  end
  if (j != bf_sent.size() || k != mon_l3.fwd_header_log.size())
    $fatal(1, "merge: L4 carried %0d of the BFM's %0d messages and %0d of L3's %0d"
           , j, bf_sent.size(), k, mon_l3.fwd_header_log.size());

  // bp_endpoint_to_fifos: L4 -> fwd_fifo_o
  if (dev_fwd_got.size() != mon_l4.fwd_header_log.size())
    $fatal(1, "endpoint: %0d messages on fwd_fifo_o, %0d on mem_fwd_i", dev_fwd_got.size(), mon_l4.fwd_header_log.size());
  foreach (mon_l4.fwd_header_log[i]) begin
    automatic aligned_msg_s exp = to_aligned(mon_l4.fwd_header_log[i], mon_l4.fwd_data_log[i][0+:64]);
    if (dev_fwd_got[i] !== exp)
      $fatal(1, "endpoint: mem_fwd_i %0d %s became %s on fwd_fifo_o", i, msg_str(exp), msg_str(dev_fwd_got[i]));
  end
  if (mon_l4.rev_header_log.size() != mon_l4.fwd_header_log.size())
    $fatal(1, "endpoint: %0d mem_rev_o responses to %0d requests", mon_l4.rev_header_log.size(), mon_l4.fwd_header_log.size());

  // The BFM's responses, matched by address
  foreach (host_replied[i]) if (from_bfm(host_replied[i].addr)) reply_data[host_replied[i].addr] = host_replied[i].data;
  if (bedrock_bfm.rev_header_log.size() != bf_sent.size())
    $fatal(1, "endpoint: %0d responses to the BFM, it sent %0d", bedrock_bfm.rev_header_log.size(), bf_sent.size());
  foreach (bedrock_bfm.rev_header_log[i]) begin
    automatic bp_bedrock_mem_rev_header_s rh = bedrock_bfm.rev_header_log[i];
    automatic logic [bedrock_fill_width_p-1:0] rd = bedrock_bfm.rev_data_log[i];
    automatic int s = -1;
    foreach (bf_sent[m]) if (bf_sent[m].addr == rh.addr) s = m;
    if (s < 0) $fatal(1, "endpoint: response %0d to the BFM for unknown address %h", i, rh.addr);
    if (rh !== bp_bedrock_mem_rev_header_s'(bf_sent[s]))
      $fatal(1, "endpoint: response %s for request %s", hdr_str(rh), hdr_str(bf_sent[s]));
    if (bf_sent[s].msg_type.fwd == e_bedrock_mem_rd && rd[0+:64] !== reply_data[64'(rh.addr)])
      $fatal(1, "endpoint: read of %h returned %h, the host replied %h", rh.addr, rd[0+:64], reply_data[64'(rh.addr)]);
  end
  $display("[PASS] bp_endpoint_to_fifos, device to host: %0d messages (%0d from the BFM, %0d reads), %0d from bp_me_wb_client"
           , mon_l4.fwd_header_log.size(), bf_sent.size(), bf_reads, mon_l3.fwd_header_log.size());
endtask
