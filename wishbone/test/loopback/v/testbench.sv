// bp_me_wb_master -> Wishbone -> bp_me_wb_client loopback. Random BedRock
// reads and writes of 1 to 64 bytes go into the master; each must come out of
// the client as one single-beat BedRock request per Wishbone beat (address,
// type, size, write data and the client's lce_id/did checked). A responder
// answers every client request with random data, and the master must return
// one BedRock response per request carrying the request's header and, for
// reads, the responder's data. Random backpressure and idle cycles on all four
// BedRock channels.

`include "bp_common_defines.svh"
`include "bp_me_defines.svh"

module testbench
 import bp_common_pkg::*;
 import bp_me_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_default_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_bedrock_if_widths(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p)
   )
  ();

  localparam num_reqs_lp      = 4000;
  localparam wb_data_width_lp = 64;
  localparam wb_bytes_lp      = wb_data_width_lp/8;
  localparam fill_bytes_lp    = bedrock_fill_width_p/8;
  localparam max_bytes_lp     = 64;
  localparam wb_adr_width_lp  = paddr_width_p - `BSG_SAFE_CLOG2(wb_bytes_lp);

  localparam logic [lce_id_width_p-1:0] client_lce_id_lp = '1;
  localparam logic [did_width_p-1:0]    client_did_lp    = did_width_p'(3'b101);

  `declare_bp_bedrock_if(paddr_width_p, lce_id_width_p, cce_id_width_p, did_width_p, lce_assoc_p);

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  bp_bedrock_mem_fwd_header_s m_fwd_header;
  logic [bedrock_fill_width_p-1:0] m_fwd_data;
  logic m_fwd_v, m_fwd_ready_and;
  bp_bedrock_mem_rev_header_s m_rev_header;
  logic [bedrock_fill_width_p-1:0] m_rev_data;
  logic m_rev_v, m_rev_ready_and;

  bp_bedrock_mem_fwd_header_s c_fwd_header;
  logic [bedrock_fill_width_p-1:0] c_fwd_data;
  logic c_fwd_v, c_fwd_ready_and;
  bp_bedrock_mem_rev_header_s c_rev_header;
  logic [bedrock_fill_width_p-1:0] c_rev_data;
  logic c_rev_v, c_rev_ready_and;

  logic [wb_adr_width_lp-1:0] adr;
  logic [wb_data_width_lp-1:0] dat_mosi, dat_miso;
  logic cyc, stb, we, ack;
  logic [wb_bytes_lp-1:0] sel;

  bp_me_wb_master
   #(.bp_params_p(bp_params_p)
     ,.wb_data_width_p(wb_data_width_lp)
     ,.wb_addr_width_p(paddr_width_p)
     )
   master
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.mem_fwd_header_i(m_fwd_header)
     ,.mem_fwd_data_i(m_fwd_data)
     ,.mem_fwd_v_i(m_fwd_v)
     ,.mem_fwd_ready_and_o(m_fwd_ready_and)

     ,.mem_rev_header_o(m_rev_header)
     ,.mem_rev_data_o(m_rev_data)
     ,.mem_rev_v_o(m_rev_v)
     ,.mem_rev_ready_and_i(m_rev_ready_and)

     ,.adr_o(adr)
     ,.dat_o(dat_mosi)
     ,.cyc_o(cyc)
     ,.stb_o(stb)
     ,.sel_o(sel)
     ,.we_o(we)
     ,.cti_o()
     ,.bte_o()

     ,.dat_i(dat_miso)
     ,.ack_i(ack)
     );

  bp_me_wb_client
   #(.bp_params_p(bp_params_p)
     ,.wb_data_width_p(wb_data_width_lp)
     ,.wb_addr_width_p(paddr_width_p)
     )
   client
    (.clk_i(clk)
     ,.reset_i(reset)

     ,.lce_id_i(client_lce_id_lp)
     ,.did_i(client_did_lp)

     ,.mem_fwd_header_o(c_fwd_header)
     ,.mem_fwd_data_o(c_fwd_data)
     ,.mem_fwd_v_o(c_fwd_v)
     ,.mem_fwd_ready_and_i(c_fwd_ready_and)

     ,.mem_rev_header_i(c_rev_header)
     ,.mem_rev_data_i(c_rev_data)
     ,.mem_rev_v_i(c_rev_v)
     ,.mem_rev_ready_and_o(c_rev_ready_and)

     ,.adr_i(adr)
     ,.dat_i(dat_mosi)
     ,.cyc_i(cyc)
     ,.stb_i(stb)
     ,.sel_i(sel)
     ,.we_i(we)

     ,.dat_o(dat_miso)
     ,.ack_o(ack)
     );

  function automatic bit go();
    return $urandom_range(3) != 0;
  endfunction

  function automatic logic [8*max_bytes_lp-1:0] random_bytes();
    logic [8*max_bytes_lp-1:0] r;
    for (int i = 0; i < max_bytes_lp/4; i++) r[32*i+:32] = $urandom();
    return r;
  endfunction

  // Beat `beat` of `width` bits of an n-byte message; BedRock replicates data
  // narrower than the channel across it
  function automatic logic [8*max_bytes_lp-1:0] beat_data
    (logic [8*max_bytes_lp-1:0] d, int n, int beat, int width);
    logic [8*max_bytes_lp-1:0] r = '0;
    int w = (8*n < width) ? 8*n : width;
    for (int i = 0; i < width; i++) r[i] = d[beat*width + (i % w)];
    return r;
  endfunction

  function automatic string hdr(bp_bedrock_mem_fwd_header_s h);
    return $sformatf("{type %0d subop %0d addr %h size %0d payload %h}",
                     h.msg_type, h.subop, h.addr, h.size, h.payload);
  endfunction

  typedef struct packed {
    bp_bedrock_mem_fwd_header_s header;
    logic [bedrock_fill_width_p-1:0] data;
  } fwd_beat_s;

  fwd_beat_s m_fwd_q [$];                 // beats to send into the master
  fwd_beat_s c_fwd_exp_q [$];             // expected client requests
  bp_bedrock_mem_fwd_header_s req_q [$];  // requests awaiting their response
  logic [7:0] rd_bytes_q [$];             // read data the responder returned
  bp_bedrock_mem_rev_header_s c_rev_q [$];
  logic [bedrock_fill_width_p-1:0] c_rev_data_q [$];
  int reads = 0, writes = 0, wb_beats = 0, rev_beats = 0, responses = 0;

  // Master BedRock request source
  always @(posedge clk)
    if (reset)
      m_fwd_v <= 1'b0;
    else begin
      if (m_fwd_v & m_fwd_ready_and) m_fwd_v <= 1'b0;
      if ((~m_fwd_v | m_fwd_ready_and) && m_fwd_q.size() != 0 && go()) begin
        {m_fwd_header, m_fwd_data} <= m_fwd_q.pop_front();
        m_fwd_v <= 1'b1;
      end
    end

  // Client side: check each request and answer it with random data
  always @(posedge clk)
    if (reset) begin
      c_fwd_ready_and <= 1'b0;
      c_rev_v <= 1'b0;
    end else begin
      if (c_fwd_v & c_fwd_ready_and) begin
        automatic fwd_beat_s exp;
        automatic logic [8*max_bytes_lp-1:0] r = random_bytes();
        automatic int n = 1 << c_fwd_header.size;
        if (c_fwd_exp_q.size() == 0)
          $fatal(1, "client sent an unexpected request %s", hdr(c_fwd_header));
        exp = c_fwd_exp_q.pop_front();
        if (c_fwd_header !== exp.header)
          $fatal(1, "client request %0d header %s, expected %s", wb_beats, hdr(c_fwd_header), hdr(exp.header));
        if (exp.header.msg_type == e_bedrock_mem_wr && c_fwd_data !== exp.data)
          $fatal(1, "client write %0d to %h data %h, expected %h",
                 wb_beats, c_fwd_header.addr, c_fwd_data, exp.data);
        wb_beats++;
        c_rev_q.push_back(c_fwd_header);
        c_rev_data_q.push_back(bedrock_fill_width_p'(beat_data(r, n, 0, bedrock_fill_width_p)));
        if (c_fwd_header.msg_type == e_bedrock_mem_rd)
          for (int i = 0; i < n; i++) rd_bytes_q.push_back(r[8*i+:8]);
      end
      c_fwd_ready_and <= go();

      if (c_rev_v & c_rev_ready_and) c_rev_v <= 1'b0;
      if ((~c_rev_v | c_rev_ready_and) && c_rev_q.size() != 0 && go()) begin
        c_rev_header <= c_rev_q.pop_front();
        c_rev_data   <= c_rev_data_q.pop_front();
        c_rev_v      <= 1'b1;
      end
    end

  // Master BedRock response sink
  int rev_beat = 0;
  always @(posedge clk)
    if (reset)
      m_rev_ready_and <= 1'b0;
    else begin
      if (m_rev_v & m_rev_ready_and) begin
        automatic bp_bedrock_mem_fwd_header_s req;
        automatic int n, beats;
        if (req_q.size() == 0)
          $fatal(1, "master sent an unexpected response %s", hdr(m_rev_header));
        req = req_q[0];
        n = 1 << req.size;
        beats = (req.msg_type == e_bedrock_mem_rd && n > fill_bytes_lp) ? n/fill_bytes_lp : 1;
        if (m_rev_header !== req)
          $fatal(1, "response %0d header %s, expected %s", responses, hdr(m_rev_header), hdr(req));
        if (req.msg_type == e_bedrock_mem_rd) begin
          automatic logic [8*max_bytes_lp-1:0] d = '0;
          automatic logic [bedrock_fill_width_p-1:0] exp;
          automatic int k = (n < fill_bytes_lp) ? n : fill_bytes_lp;
          if (rd_bytes_q.size() < k)
            $fatal(1, "response %0d to read of %h arrived before its data was read", responses, req.addr);
          for (int i = 0; i < k; i++) d[8*i+:8] = rd_bytes_q.pop_front();
          exp = bedrock_fill_width_p'(beat_data(d, k, 0, bedrock_fill_width_p));
          if (m_rev_data !== exp)
            $fatal(1, "read %0d of %0d bytes at %h beat %0d returned %h, expected %h",
                   responses, n, req.addr, rev_beat, m_rev_data, exp);
        end
        rev_beats++;
        if (++rev_beat == beats) begin
          rev_beat = 0;
          void'(req_q.pop_front());
          responses++;
        end
      end
      m_rev_ready_and <= go();
    end

  initial begin
    for (int i = 0; i < num_reqs_lp; i++) begin
      automatic bp_bedrock_mem_fwd_header_s h = '0;
      automatic logic [8*max_bytes_lp-1:0] d = random_bytes();
      automatic logic [63:0] a = {$urandom(), $urandom()};
      automatic int n, align;
      automatic bit wr = 1'($urandom_range(1));

      h.msg_type = wr ? e_bedrock_mem_wr : e_bedrock_mem_rd;
      h.subop    = e_bedrock_store;
      h.size     = bp_bedrock_msg_size_e'($urandom_range(e_bedrock_msg_size_64));
      // The response must carry the request's payload back untouched
      h.payload  = $bits(h.payload)'({$urandom(), $urandom()});
      n = 1 << h.size;
      // The master requires bus-aligned requests; use natural alignment
      align = (n > wb_bytes_lp) ? n : wb_bytes_lp;
      h.addr = paddr_width_p'(a) & ~paddr_width_p'(align-1);

      if (wr) begin
        writes++;
        for (int j = 0; j < ((n > fill_bytes_lp) ? n/fill_bytes_lp : 1); j++)
          m_fwd_q.push_back('{h, bedrock_fill_width_p'(beat_data(d, n, j, bedrock_fill_width_p))});
      end else begin
        reads++;
        m_fwd_q.push_back('{h, bedrock_fill_width_p'(beat_data(d, n, 0, bedrock_fill_width_p))});
      end
      req_q.push_back(h);

      // One client request per Wishbone beat, at most bus width each
      for (int j = 0; j < ((n > wb_bytes_lp) ? n/wb_bytes_lp : 1); j++) begin
        automatic bp_bedrock_mem_fwd_header_s c = '0;
        automatic int cn = (n < wb_bytes_lp) ? n : wb_bytes_lp;
        c.msg_type = h.msg_type;
        c.subop    = e_bedrock_store;
        c.addr     = h.addr + paddr_width_p'(wb_bytes_lp*j);
        c.size     = bp_bedrock_msg_size_e'($clog2(cn));
        c.payload.lce_id  = client_lce_id_lp;
        c.payload.src_did = client_did_lp;
        c_fwd_exp_q.push_back('{c, bedrock_fill_width_p'(beat_data(d >> (wb_data_width_lp*j), cn, 0, bedrock_fill_width_p))});
      end
    end

    repeat (5) @(posedge clk);
    reset <= 1'b0;

    while (responses < num_reqs_lp) @(posedge clk);
    // Nothing more may come out
    repeat (100) begin
      @(posedge clk);
      if (m_rev_v) $fatal(1, "master sent a response after the last one");
      if (c_fwd_v) $fatal(1, "client sent a request after the last one");
    end
    if (c_fwd_exp_q.size() != 0) $fatal(1, "%0d client requests never arrived", c_fwd_exp_q.size());
    if (rd_bytes_q.size() != 0) $fatal(1, "%0d bytes of read data were never returned", rd_bytes_q.size());

    $display("[PASS] bp_me_wb_master+bp_me_wb_client: %0d requests (%0d reads, %0d writes), %0d Wishbone beats, %0d response beats",
             num_reqs_lp, reads, writes, wb_beats, rev_beats);
    $finish;
  end

  initial begin
    #50ms;
    $fatal(1, "timed out");
  end

endmodule
