// Device to host, through Wishbone.
//
// A BedRock source sends random reads and writes of 1 to 64 bytes
// (naturally aligned; bp_me_wb_master needs only bus alignment) into
// bp_me_wb_master, with random backpressure on its responses. Checks:
//  - bp_me_wb_master: every Wishbone beat has the expected address, we, sel,
//    write data, cycle type (cti) and burst type (bte: a 32 or 64 byte
//    request is a wrapped burst of 4 or 8 beats), and the master holds
//    each request (cyc, stb, adr, dat, sel, we) until its ack; one BedRock
//    response per request, in order, with the request's header and, for
//    reads, the bytes the host returned for its beats.
//  - bp_me_wb_client: one single-beat BedRock request on L3 per Wishbone
//    beat (address, type, size, write data, its own lce_id and did), and
//    each L3 response carries its request's header and, for a read, the
//    host's data.

localparam num_wb_reqs_lp = 1500;

typedef struct packed {
  bp_bedrock_mem_fwd_header_s header;
  logic [bedrock_fill_width_p-1:0] data;
} fwd_beat_s;

typedef struct packed {
  logic [wb_adr_width_lp-1:0]  adr;
  logic                        we;
  logic [wb_bytes_lp-1:0]      sel;
  logic [wb_data_width_lp-1:0] dat;
  wb_cti_e                     cti;
  wb_bte_e                     bte;
} wb_beat_s;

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

fwd_beat_s                  bm_fwd_q [$];   // beats to send into bp_me_wb_master
bp_bedrock_mem_fwd_header_s bm_req_q [$];   // requests awaiting their response
wb_beat_s                   wb_exp_q [$];   // expected Wishbone beats
fwd_beat_s                  l3_exp_q [$];   // expected bp_me_wb_client requests
int wb_reads = 0, wb_writes = 0, wb_beats = 0, l3_reqs = 0, bm_rev_beats = 0, bm_responses = 0;

// BedRock source
always @(posedge clk)
  if (reset)
    bm_fwd_v <= 1'b0;
  else begin
    if (bm_fwd_v & bm_fwd_ready_and) bm_fwd_v <= 1'b0;
    if ((~bm_fwd_v | bm_fwd_ready_and) && bm_fwd_q.size() != 0 && go()) begin
      {bm_fwd_header, bm_fwd_data} <= bm_fwd_q.pop_front();
      bm_fwd_v <= 1'b1;
    end
  end

// Wishbone: each beat as expected, and each request held until its ack
logic wb_busy_r;
logic [wb_adr_width_lp+wb_data_width_lp+wb_bytes_lp:0] wb_req_r;
wire  [wb_adr_width_lp+wb_data_width_lp+wb_bytes_lp:0] wb_req = {wb_adr, wb_dat_mosi, wb_sel, wb_we};
always @(posedge clk)
  if (reset)
    wb_busy_r <= 1'b0;
  else begin
    if (wb_stb & ~wb_cyc) $fatal(1, "wishbone: stb without cyc");
    if (wb_busy_r & ~(wb_cyc & wb_stb)) $fatal(1, "wishbone: master dropped a request before its ack");
    if (wb_busy_r && wb_req !== wb_req_r) $fatal(1, "wishbone: master changed a request before its ack");
    wb_busy_r <= wb_cyc & wb_stb & ~wb_ack;
    wb_req_r  <= wb_req;
    if (wb_cyc & wb_stb & wb_ack) begin
      automatic wb_beat_s exp;
      if (wb_exp_q.size() == 0) $fatal(1, "wishbone: unexpected beat to %h", wb_adr);
      exp = wb_exp_q.pop_front();
      if (wb_adr !== exp.adr || wb_we !== exp.we || wb_sel !== exp.sel)
        $fatal(1, "wishbone: beat %0d adr %h we %b sel %b, expected adr %h we %b sel %b",
               wb_beats, wb_adr, wb_we, wb_sel, exp.adr, exp.we, exp.sel);
      if (wb_we && wb_dat_mosi !== exp.dat)
        $fatal(1, "wishbone: write %0d to %h data %h, expected %h", wb_beats, wb_adr, wb_dat_mosi, exp.dat);
      if (wb_cti !== exp.cti || wb_bte !== exp.bte)
        $fatal(1, "wishbone: beat %0d cti %b bte %b, expected cti %b bte %b",
               wb_beats, wb_cti, wb_bte, exp.cti, exp.bte);
      wb_beats++;
    end
  end

// bp_me_wb_client's requests on L3
always @(posedge clk)
  if (!reset && l3_fwd_v && l3_fwd_ready_and) begin
    automatic fwd_beat_s exp;
    if (l3_exp_q.size() == 0) $fatal(1, "wb_client: unexpected request %s", hdr_str(l3_fwd_header));
    exp = l3_exp_q.pop_front();
    if (l3_fwd_header !== exp.header)
      $fatal(1, "wb_client: request %0d header %s, expected %s", l3_reqs, hdr_str(l3_fwd_header), hdr_str(exp.header));
    if (exp.header.msg_type == e_bedrock_mem_wr && l3_fwd_data !== exp.data)
      $fatal(1, "wb_client: write %0d to %h data %h, expected %h", l3_reqs, l3_fwd_header.addr, l3_fwd_data, exp.data);
    l3_reqs++;
  end

// bp_me_wb_master's responses
int bm_rev_beat = 0;
always @(posedge clk)
  if (reset)
    bm_rev_ready_and <= 1'b0;
  else begin
    if (bm_rev_v & bm_rev_ready_and) begin
      automatic bp_bedrock_mem_fwd_header_s req;
      automatic int n, beats;
      if (bm_req_q.size() == 0) $fatal(1, "wb_master: unexpected response %s", hdr_str(bm_rev_header));
      req = bm_req_q[0];
      n = 1 << req.size;
      beats = (req.msg_type == e_bedrock_mem_rd && n > fill_bytes_lp) ? n/fill_bytes_lp : 1;
      if (bm_rev_header !== req)
        $fatal(1, "wb_master: response %0d header %s, expected %s", bm_responses, hdr_str(bm_rev_header), hdr_str(req));
      if (req.msg_type == e_bedrock_mem_rd) begin
        automatic logic [8*max_bytes_lp-1:0] d = '0;
        automatic logic [bedrock_fill_width_p-1:0] exp;
        automatic int k = (n < fill_bytes_lp) ? n : fill_bytes_lp;
        if (wb_rd_bytes_q.size() < k)
          $fatal(1, "wb_master: response %0d to the read of %h came before the host returned its data", bm_responses, req.addr);
        for (int i = 0; i < k; i++) d[8*i+:8] = wb_rd_bytes_q.pop_front();
        exp = bedrock_fill_width_p'(beat_data(d, k, 0, bedrock_fill_width_p));
        if (bm_rev_data !== exp)
          $fatal(1, "wb_master: read %0d of %0d bytes at %h beat %0d returned %h, expected %h",
                 bm_responses, n, req.addr, bm_rev_beat, bm_rev_data, exp);
      end
      bm_rev_beats++;
      if (++bm_rev_beat == beats) begin
        bm_rev_beat = 0;
        void'(bm_req_q.pop_front());
        bm_responses++;
      end
    end
    bm_rev_ready_and <= go();
  end

task automatic wb_test();
  for (int i = 0; i < num_wb_reqs_lp; i++) begin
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
    // Natural alignment, and below the BFM's half of the address space
    align = (n > wb_bytes_lp) ? n : wb_bytes_lp;
    h.addr = paddr_width_p'(a) & ~paddr_width_p'(align-1);
    h.addr[paddr_width_p-1] = 1'b0;

    if (wr) begin
      wb_writes++;
      for (int j = 0; j < ((n > fill_bytes_lp) ? n/fill_bytes_lp : 1); j++)
        bm_fwd_q.push_back('{h, bedrock_fill_width_p'(beat_data(d, n, j, bedrock_fill_width_p))});
    end else begin
      wb_reads++;
      bm_fwd_q.push_back('{h, bedrock_fill_width_p'(beat_data(d, n, 0, bedrock_fill_width_p))});
    end
    bm_req_q.push_back(h);

    // One Wishbone beat, and one client request, per bus width
    for (int j = 0; j < ((n > wb_bytes_lp) ? n/wb_bytes_lp : 1); j++) begin
      automatic bp_bedrock_mem_fwd_header_s c = '0;
      automatic int cn = (n < wb_bytes_lp) ? n : wb_bytes_lp;
      automatic logic [8*max_bytes_lp-1:0] bd = beat_data(d >> (wb_data_width_lp*j), cn, 0, wb_data_width_lp);
      wb_exp_q.push_back('{adr : wb_adr_width_lp'((h.addr >> $clog2(wb_bytes_lp)) + j)
                           ,we : wr
                           ,sel: wb_bytes_lp'((1 << cn) - 1)
                           ,dat: wb_data_width_lp'(bd)
                           ,cti: (j+1)*wb_bytes_lp >= n ? e_wb_end_of_burst : e_wb_inc_addr_burst
                           ,bte: n == 4*wb_bytes_lp ? e_wb_4_beat_wrap_burst
                                 : n == 8*wb_bytes_lp ? e_wb_8_beat_wrap_burst
                                 : n == 16*wb_bytes_lp ? e_wb_16_beat_wrap_burst
                                 : e_wb_linear_burst
                           });
      c.msg_type = h.msg_type;
      c.subop    = e_bedrock_store;
      c.addr     = h.addr + paddr_width_p'(wb_bytes_lp*j);
      c.size     = bp_bedrock_msg_size_e'($clog2(cn));
      c.payload.lce_id  = wb_lce_id_lp;
      c.payload.src_did = wb_did_lp;
      l3_exp_q.push_back('{c, bedrock_fill_width_p'(beat_data(d >> (wb_data_width_lp*j), cn, 0, bedrock_fill_width_p))});
    end
  end
  while (bm_responses < num_wb_reqs_lp) @(posedge clk);
endtask

task automatic check_wb_done();
  automatic int k = 0;
  if (wb_exp_q.size() != 0) $fatal(1, "wishbone: %0d beats never happened", wb_exp_q.size());
  if (l3_exp_q.size() != 0) $fatal(1, "wb_client: %0d requests never came", l3_exp_q.size());
  if (wb_rd_bytes_q.size() != 0) $fatal(1, "wb_master: %0d bytes the host returned never came back", wb_rd_bytes_q.size());
  // L3's responses: in order, each with its request's header, reads with
  // the host's data (bp_me_wb_client has one request outstanding)
  if (mon_l3.rev_header_log.size() != mon_l3.fwd_header_log.size())
    $fatal(1, "wb_client: %0d responses to %0d requests", mon_l3.rev_header_log.size(), mon_l3.fwd_header_log.size());
  foreach (mon_l3.fwd_header_log[i]) begin
    automatic bp_bedrock_mem_fwd_header_s h = mon_l3.fwd_header_log[i];
    if (mon_l3.rev_header_log[i] !== h)
      $fatal(1, "endpoint: response %0d on L3 header %s, expected %s", i, hdr_str(mon_l3.rev_header_log[i]), hdr_str(h));
    if (h.msg_type.fwd == e_bedrock_mem_rd) begin
      while (from_bfm(host_replied[k].addr)) k++;
      if (mon_l3.rev_data_log[i][0+:64] !== host_replied[k].data)
        $fatal(1, "endpoint: read of %h on L3 returned %h, the host replied %h", h.addr
               , mon_l3.rev_data_log[i][0+:64], host_replied[k].data);
      k++;
    end
  end
  $display("[PASS] bp_me_wb_master -> Wishbone -> bp_me_wb_client: %0d requests (%0d reads, %0d writes), %0d Wishbone beats, %0d response beats",
           num_wb_reqs_lp, wb_reads, wb_writes, wb_beats, bm_rev_beats);
endtask
