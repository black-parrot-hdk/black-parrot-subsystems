// The host on bp_endpoint_to_fifos's FIFOs, with random backpressure:
//  - it sends host_send_q's aligned messages on fwd_fifo_i, only while
//    credits_used_o shows a free credit, and collects the responses on
//    rev_fifo_o (a slow reader, so they back up and the credits run out);
//  - as a device, it collects the requests on fwd_fifo_o and answers each
//    read on rev_fifo_i with the read's own message and its data: random
//    for the BedRock BFM's reads, and for bp_me_wb_client's random bytes
//    replicated across the 64 bits, as BedRock data narrower than the bus
//    is. The bytes go to wb_rd_bytes_q in order, for bp_me_wb_master's
//    responses.
// credits_used_o must always equal mem_fwd_o messages minus mem_rev_i
// responses, and never exceed num_credits_p.

aligned_msg_s host_send_q [$];       // host to device, still to send
aligned_msg_s host_sent [$];         // everything the host sent, in order
aligned_msg_s host_rev_got [$];      // responses on rev_fifo_o
aligned_msg_s dev_fwd_got [$];       // requests on fwd_fifo_o
aligned_msg_s host_reply_q [$];      // replies to send on rev_fifo_i
aligned_msg_s host_replied [$];      // replies sent, in order
logic [7:0]   wb_rd_bytes_q [$];     // bytes the host returned to bp_me_wb_client's reads
int send_word = 0, msgs_pushed = 0, fwd_hs = 0, rev_hs = 0, max_credits_seen = 0;
int rev_word = 0, fwd_word = 0, reply_word = 0;
logic [aligned_words_lp-1:0][fifo_width_lp-1:0] rev_buf, fwd_buf;

function automatic bit from_bfm(logic [63:0] addr);
  return addr[paddr_width_p-1];
endfunction

always @(posedge clk) begin
  if (reset) begin
    fwd_fifo_v_li         <= 1'b0;
    rev_fifo_ready_and_li <= 1'b0;
    fwd_fifo_ready_and_li <= 1'b0;
    rev_fifo_v_li         <= 1'b0;
  end else begin
    // Credits: credits_used_o counts mem_fwd_o messages before this edge
    automatic int fwd_hs_before = fwd_hs;
    if (credits_used != fwd_hs - rev_hs)
      $fatal(1, "credits_used_o is %0d with %0d messages outstanding", credits_used, fwd_hs - rev_hs);
    if (credits_used > num_credits_lp)
      $fatal(1, "credits_used_o is %0d, above %0d", credits_used, num_credits_lp);
    if (credits_used > max_credits_seen) max_credits_seen = credits_used;
    if (l2_fwd_v & l2_fwd_ready_and) fwd_hs++;
    if (l2_rev_v & l2_rev_ready_and) rev_hs++;

    // Sends aligned messages a word at a time, LSBs first
    if (fwd_fifo_v_li & fwd_fifo_ready_and_lo) begin
      fwd_fifo_v_li <= 1'b0;
      send_word++;
      if (send_word == aligned_words_lp) begin
        host_sent.push_back(host_send_q.pop_front());
        send_word = 0;
        msgs_pushed++;
      end
    end
    if ((~fwd_fifo_v_li | fwd_fifo_ready_and_lo) && host_send_q.size() != 0
        && (send_word != 0 || credits_used + (msgs_pushed - fwd_hs_before) < num_credits_lp) && go()) begin
      fwd_fifo_li   <= host_send_q[0][fifo_width_lp*send_word+:fifo_width_lp];
      fwd_fifo_v_li <= 1'b1;
    end

    // Receives responses
    if (rev_fifo_v_lo & rev_fifo_ready_and_li) begin
      rev_buf[rev_word] = rev_fifo_lo;
      rev_word++;
      if (rev_word == aligned_words_lp) begin
        host_rev_got.push_back(rev_buf);
        rev_word = 0;
      end
    end
    rev_fifo_ready_and_li <= ($urandom_range(3) == 0);

    // As a device: receives requests and answers reads
    if (fwd_fifo_v_lo & fwd_fifo_ready_and_li) begin
      fwd_buf[fwd_word] = fwd_fifo_lo;
      fwd_word++;
      if (fwd_word == aligned_words_lp) begin
        automatic aligned_msg_s m = fwd_buf;
        dev_fwd_got.push_back(m);
        fwd_word = 0;
        if (m.msg_type == 8'(e_bedrock_mem_rd)) begin
          if (from_bfm(m.addr))
            m.data = {$urandom(), $urandom()};
          else begin
            automatic int n = 1 << m.size;
            m.data = replicate64({$urandom(), $urandom()}, n);
            for (int b = 0; b < n; b++) wb_rd_bytes_q.push_back(m.data[8*b+:8]);
          end
          host_reply_q.push_back(m);
        end
      end
    end
    fwd_fifo_ready_and_li <= go();

    if (rev_fifo_v_li & rev_fifo_ready_and_lo) begin
      rev_fifo_v_li <= 1'b0;
      reply_word++;
      if (reply_word == aligned_words_lp) begin
        host_replied.push_back(host_reply_q.pop_front());
        reply_word = 0;
      end
    end
    if ((~rev_fifo_v_li | rev_fifo_ready_and_lo) && host_reply_q.size() != 0 && go()) begin
      rev_fifo_li   <= host_reply_q[0][fifo_width_lp*reply_word+:fifo_width_lp];
      rev_fifo_v_li <= 1'b1;
    end
  end
end

task automatic check_credits();
  if (credits_used != 0) $fatal(1, "credits_used_o is %0d when idle", credits_used);
  if (max_credits_seen != num_credits_lp)
    $fatal(1, "credits_used_o peaked at %0d, never reaching %0d", max_credits_seen, num_credits_lp);
  $display("[PASS] bp_endpoint_to_fifos credits: %0d messages, peak %0d of %0d", fwd_hs, max_credits_seen, num_credits_lp);
endtask
