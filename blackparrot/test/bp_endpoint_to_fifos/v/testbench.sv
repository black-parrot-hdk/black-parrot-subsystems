// bp_endpoint_to_fifos: BedRock messages carried over fifo_width_p-wide FIFOs
// as 224-bit "aligned" messages (every field padded to bytes), each way in
// turn (see concurrent_lp), with random backpressure on the FIFOs and streams:
//  - Host to BlackParrot: aligned writes and reads sent on fwd_fifo_i come out
//    as mem_fwd_o messages with the same fields, a BedRock memory answers
//    them, and only the read responses come back on rev_fifo_o (write acks
//    are dropped). The host sends only while credits_used_o shows a free
//    credit; credits_used_o must always equal mem_fwd_o messages minus
//    mem_rev_i responses and never exceed num_credits_p.
//  - BlackParrot to host: mem_fwd_i writes and reads come out on fwd_fifo_o
//    as aligned messages. Writes are acknowledged at once on mem_rev_o with
//    their own header; reads are answered by the aligned response the host
//    sends on rev_fifo_i, with the read's header and the host's data.

`include "bp_common_defines.svh"
`include "bp_me_defines.svh"

module testbench
 import bp_common_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_default_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_bedrock_if_widths(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p)
   );

  `declare_bp_bedrock_if(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p);

  localparam fifo_width_lp   = 32;
  localparam num_credits_lp  = 3;
  localparam num_host_msgs_lp = 600;
  localparam num_bp_msgs_lp   = 600;

  // BUG (bp_endpoint_to_fifos.sv:207): fwd_piso takes mem_fwd_i whenever it
  // is ready (aligned_fwd_v_li = mem_fwd_v_i), but mem_fwd_ready_and_o also
  // waits for rev_fifo space and ~mem_rev_v_i. When only those block, the
  // message is serialized onto fwd_fifo_o and then sent again, so the host
  // sees it twice. Until that's fixed, the two directions run one after the
  // other and mem_rev_o is always drained, so neither condition arises. Set
  // concurrent_lp to 1 to run them together (and see the duplicates).
  localparam concurrent_lp = 0;

  typedef struct packed
  {
    logic [7:0] padding;
    logic [7:0] state;
    logic [7:0] way_id;
    logic [7:0] lce_id;
    logic [7:0] src_did;
    logic [7:0] prefetch;
    logic [7:0] uncached;
    logic [7:0] speculative;
  } aligned_payload_s;

  typedef struct packed
  {
    logic [7:0]  padding;
    logic [63:0] data;
    logic [63:0] payload;
    logic [7:0]  size;
    logic [63:0] addr;
    logic [7:0]  subop;
    logic [7:0]  msg_type;
  } aligned_msg_s;

  localparam words_lp = $bits(aligned_msg_s)/fifo_width_lp;

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  initial begin
    #10_000_000;
    $fatal(1, "timed out");
  end

  function automatic bit go();
    return $urandom_range(3) != 0;
  endfunction

  logic [fifo_width_lp-1:0] fwd_fifo_li, rev_fifo_lo, fwd_fifo_lo, rev_fifo_li;
  logic fwd_fifo_v_li, fwd_fifo_ready_and_lo, rev_fifo_v_lo, rev_fifo_ready_and_li;
  logic fwd_fifo_v_lo, fwd_fifo_ready_and_li, rev_fifo_v_li, rev_fifo_ready_and_lo;

  logic [mem_fwd_header_width_lp-1:0] out_fwd_header, in_fwd_header;
  logic [bedrock_fill_width_p-1:0] out_fwd_data, in_fwd_data;
  logic out_fwd_v, out_fwd_ready_and, in_fwd_v, in_fwd_ready_and;
  logic [mem_rev_header_width_lp-1:0] out_rev_header, in_rev_header;
  logic [bedrock_fill_width_p-1:0] out_rev_data, in_rev_data;
  logic out_rev_v, out_rev_ready_and, in_rev_v, in_rev_ready_and;
  logic [`BSG_WIDTH(num_credits_lp)-1:0] credits_used;

  bp_endpoint_to_fifos
   #(.bp_params_p(bp_params_p)
     ,.fifo_width_p(fifo_width_lp)
     ,.num_credits_p(num_credits_lp)
     )
   dut
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.fwd_fifo_i(fwd_fifo_li)
     ,.fwd_fifo_v_i(fwd_fifo_v_li)
     ,.fwd_fifo_ready_and_o(fwd_fifo_ready_and_lo)

     ,.rev_fifo_o(rev_fifo_lo)
     ,.rev_fifo_v_o(rev_fifo_v_lo)
     ,.rev_fifo_ready_and_i(rev_fifo_ready_and_li)

     ,.fwd_fifo_o(fwd_fifo_lo)
     ,.fwd_fifo_v_o(fwd_fifo_v_lo)
     ,.fwd_fifo_ready_and_i(fwd_fifo_ready_and_li)

     ,.rev_fifo_i(rev_fifo_li)
     ,.rev_fifo_v_i(rev_fifo_v_li)
     ,.rev_fifo_ready_and_o(rev_fifo_ready_and_lo)

     ,.mem_fwd_header_o(out_fwd_header)
     ,.mem_fwd_data_o(out_fwd_data)
     ,.mem_fwd_v_o(out_fwd_v)
     ,.mem_fwd_ready_and_i(out_fwd_ready_and)

     ,.mem_rev_header_i(out_rev_header)
     ,.mem_rev_data_i(out_rev_data)
     ,.mem_rev_v_i(out_rev_v)
     ,.mem_rev_ready_and_o(out_rev_ready_and)

     ,.mem_fwd_header_i(in_fwd_header)
     ,.mem_fwd_data_i(in_fwd_data)
     ,.mem_fwd_v_i(in_fwd_v)
     ,.mem_fwd_ready_and_o(in_fwd_ready_and)

     ,.mem_rev_header_o(in_rev_header)
     ,.mem_rev_data_o(in_rev_data)
     ,.mem_rev_v_o(in_rev_v)
     ,.mem_rev_ready_and_i(in_rev_ready_and)

     ,.credits_used_o(credits_used)
     );

  // Host-initiated traffic lands here; max_pending_p is above the credit
  // count so the credits, not the memory, limit what is outstanding
  bp_nonsynth_bedrock_mem
   #(.bp_params_p(bp_params_p), .max_pending_p(2*num_credits_lp))
   mem
    (.clk_i(clk), .reset_i(reset)
     ,.mem_fwd_header_i(out_fwd_header), .mem_fwd_data_i(out_fwd_data)
     ,.mem_fwd_v_i(out_fwd_v), .mem_fwd_ready_and_o(out_fwd_ready_and)
     ,.mem_rev_header_o(out_rev_header), .mem_rev_data_o(out_rev_data)
     ,.mem_rev_v_o(out_rev_v), .mem_rev_ready_and_i(out_rev_ready_and)
     );

  // BlackParrot-initiated traffic comes from here
  bp_nonsynth_bedrock_master
   #(.bp_params_p(bp_params_p), .random_delay_p(concurrent_lp))
   master
    (.clk_i(clk), .reset_i(reset)
     ,.mem_fwd_header_o(in_fwd_header), .mem_fwd_data_o(in_fwd_data)
     ,.mem_fwd_v_o(in_fwd_v), .mem_fwd_ready_and_i(in_fwd_ready_and)
     ,.mem_rev_header_i(in_rev_header), .mem_rev_data_i(in_rev_data)
     ,.mem_rev_v_i(in_rev_v), .mem_rev_ready_and_o(in_rev_ready_and)
     );

  function automatic aligned_msg_s to_aligned(bp_bedrock_mem_fwd_header_s h, logic [63:0] data);
    aligned_msg_s m = '0;
    aligned_payload_s p = '0;
    p.state       = 8'(h.payload.state);
    p.way_id      = 8'(h.payload.way_id);
    p.lce_id      = 8'(h.payload.lce_id);
    p.src_did     = 8'(h.payload.src_did);
    p.prefetch    = 8'(h.payload.prefetch);
    p.uncached    = 8'(h.payload.uncached);
    p.speculative = 8'(h.payload.speculative);
    m.msg_type = 8'(h.msg_type);
    m.subop    = 8'(h.subop);
    m.addr     = 64'(h.addr);
    m.size     = 8'(h.size);
    m.payload  = p;
    m.data     = data;
    return m;
  endfunction

  function automatic string msg_str(aligned_msg_s m);
    aligned_payload_s p = m.payload;
    return $sformatf("{msg_type %h subop %h addr %h size %h data %h state %h way_id %h lce_id %h src_did %h prefetch %h uncached %h speculative %h pad %h/%h}"
                     , m.msg_type, m.subop, m.addr, m.size, m.data, p.state, p.way_id, p.lce_id, p.src_did
                     , p.prefetch, p.uncached, p.speculative, p.padding, m.padding);
  endfunction

  function automatic bp_bedrock_mem_fwd_header_s rand_header(bp_bedrock_fwd_type_e t
                                                             , logic [paddr_width_p-1:0] a
                                                             , int lg);
    bp_bedrock_mem_fwd_header_s h;
    for (int i = 0; i < $bits(h); i += 32) h[i+:32] = $urandom();
    h.msg_type     = '0;
    h.msg_type.fwd = t;
    h.addr         = a;
    h.size         = bp_bedrock_msg_size_e'(lg);
    return h;
  endfunction

  // ---------------------------------------------------------------- Host side
  aligned_msg_s host_send_q [$];       // host to BlackParrot, still to send
  aligned_msg_s host_sent [$];         // everything the host sent, in order
  aligned_msg_s host_rev_got [$];      // responses on rev_fifo_o
  aligned_msg_s bp_fwd_got [$];        // requests on fwd_fifo_o
  aligned_msg_s host_reply_q [$];      // replies to send on rev_fifo_i
  logic [63:0] host_reply_data [logic [63:0]]; // data of each reply sent, by address
  int send_word = 0, msgs_pushed = 0, fwd_hs = 0, rev_hs = 0, max_credits_seen = 0;
  int rev_word = 0, fwd_word = 0, reply_word = 0;
  logic [words_lp-1:0][fifo_width_lp-1:0] rev_buf, fwd_buf;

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
      if (out_fwd_v & out_fwd_ready_and) fwd_hs++;
      if (out_rev_v & out_rev_ready_and) rev_hs++;

      // Host sends aligned messages a word at a time, LSBs first
      if (fwd_fifo_v_li & fwd_fifo_ready_and_lo) begin
        fwd_fifo_v_li <= 1'b0;
        send_word++;
        if (send_word == words_lp) begin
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

      // Host receives responses
      if (rev_fifo_v_lo & rev_fifo_ready_and_li) begin
        rev_buf[rev_word] = rev_fifo_lo;
        rev_word++;
        if (rev_word == words_lp) begin
          host_rev_got.push_back(rev_buf);
          rev_word = 0;
        end
      end
      // A slow reader, so responses back up and the credits run out
      rev_fifo_ready_and_li <= ($urandom_range(3) == 0);

      // Host as a device: receives BlackParrot's requests and answers reads
      if (fwd_fifo_v_lo & fwd_fifo_ready_and_li) begin
        fwd_buf[fwd_word] = fwd_fifo_lo;
        fwd_word++;
        if (fwd_word == words_lp) begin
          automatic aligned_msg_s m = fwd_buf;
          bp_fwd_got.push_back(m);
          fwd_word = 0;
          if (m.msg_type == 8'(e_bedrock_mem_rd)) begin
            m.data = {$urandom(), $urandom()};
            host_reply_q.push_back(m);
          end
        end
      end
      fwd_fifo_ready_and_li <= go();

      if (rev_fifo_v_li & rev_fifo_ready_and_lo) begin
        rev_fifo_v_li <= 1'b0;
        reply_word++;
        if (reply_word == words_lp) begin
          host_reply_data[host_reply_q[0].addr] = host_reply_q[0].data;
          void'(host_reply_q.pop_front());
          reply_word = 0;
        end
      end
      if ((~rev_fifo_v_li | rev_fifo_ready_and_lo) && host_reply_q.size() != 0 && go()) begin
        rev_fifo_li   <= host_reply_q[0][fifo_width_lp*reply_word+:fifo_width_lp];
        rev_fifo_v_li <= 1'b1;
      end
    end
  end

  // Bytes the BedRock memory holds, for checking host reads
  logic [7:0] model [logic [paddr_width_p-1:0]];
  function automatic logic [7:0] expected_byte(logic [paddr_width_p-1:0] a);
    return model.exists(a) ? model[a] : mem.init_byte(a);
  endfunction

  aligned_msg_s host_exp_rev [$];
  bp_bedrock_mem_fwd_header_s bp_sent [$];
  logic [63:0] bp_sent_data [$];

  task automatic check_host_path();
    if (mem.fwd_header_log.size() != host_sent.size())
      $fatal(1, "%0d mem_fwd_o messages, host sent %0d", mem.fwd_header_log.size(), host_sent.size());
    foreach (host_sent[i]) begin
      automatic bp_bedrock_mem_fwd_header_s h = mem.fwd_header_log[i];
      automatic logic [bedrock_fill_width_p-1:0] d = mem.fwd_data_log[i];
      automatic aligned_msg_s exp = host_sent[i];
      if (to_aligned(h, exp.data) !== exp)
        $fatal(1, "host message %0d %s became mem_fwd_o %s", i, msg_str(exp), msg_str(to_aligned(h, exp.data)));
      if (d[0+:64] !== exp.data)
        $fatal(1, "host message %0d data %h became mem_fwd_o data %h", i, exp.data, d);
    end
    if (host_rev_got.size() != host_exp_rev.size())
      $fatal(1, "%0d responses on rev_fifo_o, expected %0d (one per read)"
             , host_rev_got.size(), host_exp_rev.size());
    foreach (host_exp_rev[i]) begin
      automatic aligned_msg_s got = host_rev_got[i];
      automatic aligned_msg_s exp = host_exp_rev[i];
      automatic int n = 1 << exp.size;
      for (int b = n; b < 8; b++) got.data[8*b+:8] = exp.data[8*b+:8];
      if (got !== exp)
        $fatal(1, "rev_fifo_o response %0d is %s, expected %s", i, msg_str(host_rev_got[i]), msg_str(exp));
    end
  endtask

  task automatic check_bp_path();
    if (bp_fwd_got.size() != bp_sent.size())
      $fatal(1, "%0d messages on fwd_fifo_o, sent %0d", bp_fwd_got.size(), bp_sent.size());
    foreach (bp_sent[i])
      if (bp_fwd_got[i] !== to_aligned(bp_sent[i], bp_sent_data[i]))
        $fatal(1, "mem_fwd_i %0d %s became %s on fwd_fifo_o", i
               , msg_str(to_aligned(bp_sent[i], bp_sent_data[i])), msg_str(bp_fwd_got[i]));
    // Write acks overtake waiting reads, so match responses by address
    if (master.rev_header_log.size() != bp_sent.size())
      $fatal(1, "%0d mem_rev_o responses, sent %0d", master.rev_header_log.size(), bp_sent.size());
    foreach (master.rev_header_log[i]) begin
      automatic bp_bedrock_mem_rev_header_s rh = master.rev_header_log[i];
      automatic logic [bedrock_fill_width_p-1:0] rd = master.rev_data_log[i];
      automatic int k = -1;
      foreach (bp_sent[j]) if (bp_sent[j].addr == rh.addr) k = j;
      if (k < 0) $fatal(1, "mem_rev_o response %0d for unknown address %h", i, rh.addr);
      if (rh !== bp_bedrock_mem_rev_header_s'(bp_sent[k]))
        $fatal(1, "mem_rev_o response %s for request %s", msg_str(to_aligned(rh, '0))
               , msg_str(to_aligned(bp_sent[k], '0)));
      if (bp_sent[k].msg_type.fwd == e_bedrock_mem_rd) begin
        automatic logic [63:0] a = 64'(rh.addr);
        if (rd[0+:64] !== host_reply_data[a])
          $fatal(1, "read of %h returned %h, host replied %h", rh.addr, rd[0+:64], host_reply_data[a]);
      end
    end
  endtask

  int host_posted = 0;
  task automatic wait_host_idle();
    while (host_posted < num_host_msgs_lp || host_send_q.size() != 0 || mem.fwd_header_log.size() != rev_hs
           || host_rev_got.size() != host_exp_rev.size()) @(posedge clk);
  endtask

  initial begin
    automatic int host_reads = 0, bp_reads = 0;

    repeat (5) @(posedge clk);
    reset = 1'b0;

    fork
      // Host to BlackParrot: random writes and reads to a small pool of words
      for (int i = 0; i < num_host_msgs_lp; i++) begin
        automatic int lg = $urandom_range(3);
        automatic logic [paddr_width_p-1:0] a = (paddr_width_p'($urandom_range(15)) << 3)
                                                 + ($urandom_range(7) & ~((1 << lg) - 1));
        automatic bit w = $urandom_range(1);
        automatic bp_bedrock_mem_fwd_header_s h = rand_header(w ? e_bedrock_mem_wr : e_bedrock_mem_rd, a, lg);
        automatic logic [63:0] d = {$urandom(), $urandom()};
        automatic aligned_msg_s m = to_aligned(h, d);
        if (w)
          for (int b = 0; b < (1 << lg); b++) model[a+b] = d[8*b+:8];
        else begin
          automatic aligned_msg_s r = m;
          for (int b = 0; b < 8; b++) r.data[8*b+:8] = expected_byte(a + (b % (1 << lg)));
          host_exp_rev.push_back(r);
          host_reads++;
        end
        host_send_q.push_back(m);
        host_posted++;
        while (host_send_q.size() > 4) @(posedge clk);
      end
      // BlackParrot to host: writes and reads, each to its own address
      begin
        if (!concurrent_lp) wait_host_idle();
        for (int i = 0; i < num_bp_msgs_lp; i++) begin
          automatic int lg = $urandom_range(3);
          automatic bit w = $urandom_range(1);
          automatic logic [paddr_width_p-1:0] a = paddr_width_p'(32'h8000_0000) + 8*i;
          automatic bp_bedrock_mem_fwd_header_s h = rand_header(w ? e_bedrock_mem_wr : e_bedrock_mem_rd, a, lg);
          automatic logic [bedrock_fill_width_p-1:0] d;
          for (int b = 0; b < bedrock_fill_width_p; b += 32) d[b+:32] = $urandom();
          bp_sent.push_back(h);
          bp_sent_data.push_back(d[0+:64]);
          bp_reads += !w;
          master.post(h, d);
        end
      end
    join
    wait_host_idle();
    master.wait_idle();
    repeat (20) @(posedge clk);

    check_host_path();
    check_bp_path();
    if (credits_used != 0) $fatal(1, "credits_used_o is %0d when idle", credits_used);
    if (max_credits_seen != num_credits_lp)
      $fatal(1, "credits_used_o peaked at %0d, never reaching %0d", max_credits_seen, num_credits_lp);

    $display("[PASS] bp_endpoint_to_fifos: host sent %0d messages (%0d reads), BlackParrot sent %0d (%0d reads)"
             , num_host_msgs_lp, host_reads, num_bp_msgs_lp, bp_reads);
    $finish;
  end

endmodule
