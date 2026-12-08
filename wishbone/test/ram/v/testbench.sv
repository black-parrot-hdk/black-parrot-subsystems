// bp_me_wb_master driving a Wishbone RAM (wb_ram, classic cycles with random
// wait states). Random BedRock reads and writes of 1 to 64 bytes into a 4 KiB
// window: every Wishbone beat must have the expected address, we, sel, write
// data, cycle type (cti) and burst type (bte: a 4, 8 or 16 beat request is a
// wrapped burst of that length), and the master must return one BedRock
// response per request carrying the request's header and, for reads, the
// bytes a reference model of the RAM holds at that point (requests complete
// in order). Random backpressure and idle cycles on both BedRock channels.

`include "bp_common_defines.svh"
`include "bp_me_defines.svh"

module testbench
 import bp_common_pkg::*;
 import bp_me_pkg::*;
 import bsg_wb_pkg::*;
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
  localparam ram_bytes_lp     = 4096;
  localparam logic [paddr_width_p-1:0] ram_base_lp = paddr_width_p'(40'h93_5c6a_7000);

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

  logic [wb_adr_width_lp-1:0] adr;
  logic [wb_data_width_lp-1:0] dat_mosi, dat_miso;
  logic cyc, stb, we, ack;
  logic [wb_bytes_lp-1:0] sel;
  logic [2:0] cti;
  logic [1:0] bte;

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
     ,.cti_o(cti)
     ,.bte_o(bte)

     ,.dat_i(dat_miso)
     ,.ack_i(ack)
     );

  wb_ram
   #(.data_width_p(wb_data_width_lp)
     ,.adr_width_p(wb_adr_width_lp)
     ,.base_addr_p(ram_base_lp)
     ,.els_p(ram_bytes_lp)
     )
   ram
    (.clk_i(clk)
     ,.reset_i(reset)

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

  typedef struct packed {
    logic [wb_adr_width_lp-1:0]  adr;
    logic                        we;
    logic [wb_bytes_lp-1:0]      sel;
    logic [wb_data_width_lp-1:0] dat;
    wb_cti_e                     cti;
    wb_bte_e                     bte;
  } wb_beat_s;

  fwd_beat_s m_fwd_q [$];                   // beats to send into the master
  wb_beat_s wb_exp_q [$];                   // expected Wishbone beats
  bp_bedrock_mem_fwd_header_s req_q [$];    // requests awaiting their response
  logic [8*max_bytes_lp-1:0] rd_exp_q [$];  // expected data of each read
  logic [7:0] model [ram_bytes_lp];
  int reads = 0, writes = 0, wb_beats = 0, rev_beats = 0, responses = 0;

  // BedRock request source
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

  // Wishbone beat checker
  always @(posedge clk)
    if (~reset & cyc & stb & ack) begin
      automatic wb_beat_s exp;
      if (wb_exp_q.size() == 0)
        $fatal(1, "unexpected Wishbone beat to %h", adr);
      exp = wb_exp_q.pop_front();
      if (adr !== exp.adr || we !== exp.we || sel !== exp.sel)
        $fatal(1, "Wishbone beat %0d adr %h we %b sel %b, expected adr %h we %b sel %b",
               wb_beats, adr, we, sel, exp.adr, exp.we, exp.sel);
      if (we && dat_mosi !== exp.dat)
        $fatal(1, "Wishbone write %0d to %h data %h, expected %h", wb_beats, adr, dat_mosi, exp.dat);
      if (cti !== exp.cti || bte !== exp.bte)
        $fatal(1, "Wishbone beat %0d cti %b bte %b, expected cti %b bte %b",
               wb_beats, cti, bte, exp.cti, exp.bte);
      wb_beats++;
    end

  // BedRock response sink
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
          automatic logic [bedrock_fill_width_p-1:0] exp =
            bedrock_fill_width_p'(beat_data(rd_exp_q[0], n, rev_beat, bedrock_fill_width_p));
          if (m_rev_data !== exp)
            $fatal(1, "read %0d of %0d bytes at %h beat %0d returned %h, expected %h",
                   responses, n, req.addr, rev_beat, m_rev_data, exp);
        end
        rev_beats++;
        if (++rev_beat == beats) begin
          rev_beat = 0;
          if (req.msg_type == e_bedrock_mem_rd) void'(rd_exp_q.pop_front());
          void'(req_q.pop_front());
          responses++;
        end
      end
      m_rev_ready_and <= go();
    end

  initial begin
    for (int i = 0; i < ram_bytes_lp; i++) model[i] = ram.init_byte(i);

    // Requests complete in order, so the model is updated in issue order
    for (int i = 0; i < num_reqs_lp; i++) begin
      automatic bp_bedrock_mem_fwd_header_s h = '0;
      automatic logic [8*max_bytes_lp-1:0] d = random_bytes();
      automatic int n, align, offset;
      automatic bit wr = 1'($urandom_range(1));

      h.msg_type = wr ? e_bedrock_mem_wr : e_bedrock_mem_rd;
      h.subop    = e_bedrock_store;
      h.size     = bp_bedrock_msg_size_e'($urandom_range(e_bedrock_msg_size_64));
      // The response must carry the request's payload back untouched
      h.payload  = $bits(h.payload)'({$urandom(), $urandom()});
      n = 1 << h.size;
      // The master requires bus-aligned requests; use natural alignment
      align = (n > wb_bytes_lp) ? n : wb_bytes_lp;
      offset = $urandom_range(ram_bytes_lp-1) & ~(align-1);
      h.addr = ram_base_lp + paddr_width_p'(offset);

      if (wr) begin
        writes++;
        for (int j = 0; j < ((n > fill_bytes_lp) ? n/fill_bytes_lp : 1); j++)
          m_fwd_q.push_back('{h, bedrock_fill_width_p'(beat_data(d, n, j, bedrock_fill_width_p))});
        for (int k = 0; k < n; k++) model[offset+k] = d[8*k+:8];
      end else begin
        automatic logic [8*max_bytes_lp-1:0] r = '0;
        reads++;
        m_fwd_q.push_back('{h, bedrock_fill_width_p'(beat_data(d, n, 0, bedrock_fill_width_p))});
        for (int k = 0; k < n; k++) r[8*k+:8] = model[offset+k];
        rd_exp_q.push_back(r);
      end
      req_q.push_back(h);

      for (int j = 0; j < ((n > wb_bytes_lp) ? n/wb_bytes_lp : 1); j++) begin
        automatic int cn = (n < wb_bytes_lp) ? n : wb_bytes_lp;
        wb_exp_q.push_back('{adr : wb_adr_width_lp'((h.addr >> $clog2(wb_bytes_lp)) + j)
                             ,we : wr
                             ,sel: wb_bytes_lp'((1 << cn) - 1)
                             ,dat: wb_data_width_lp'(beat_data(d >> (wb_data_width_lp*j), cn, 0, wb_data_width_lp))
                             ,cti: (j+1)*wb_bytes_lp >= n ? e_wb_end_of_burst : e_wb_inc_addr_burst
                             ,bte: n == 4*wb_bytes_lp ? e_wb_4_beat_wrap_burst
                                   : n == 8*wb_bytes_lp ? e_wb_8_beat_wrap_burst
                                   : n == 16*wb_bytes_lp ? e_wb_16_beat_wrap_burst
                                   : e_wb_linear_burst
                             });
      end
    end

    repeat (5) @(posedge clk);
    reset <= 1'b0;

    while (responses < num_reqs_lp) @(posedge clk);
    repeat (100) begin
      @(posedge clk);
      if (m_rev_v) $fatal(1, "master sent a response after the last one");
      if (cyc) $fatal(1, "master started a Wishbone cycle after the last request");
    end
    if (wb_exp_q.size() != 0) $fatal(1, "%0d Wishbone beats never happened", wb_exp_q.size());

    $display("[PASS] bp_me_wb_master: %0d requests (%0d reads, %0d writes) to a Wishbone RAM, %0d Wishbone beats, %0d response beats",
             num_reqs_lp, reads, writes, wb_beats, rev_beats);
    $finish;
  end

  initial begin
    #50ms;
    $fatal(1, "timed out");
  end

endmodule
