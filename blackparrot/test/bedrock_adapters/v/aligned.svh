// bp_endpoint_to_fifos's FIFO format: a BedRock message as a 224-bit
// "aligned" message, every field padded to bytes, sent LSBs first, a FIFO
// word at a time.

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

localparam aligned_words_lp = $bits(aligned_msg_s)/fifo_width_lp;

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

function automatic string hdr_str(bp_bedrock_mem_fwd_header_s h);
  return $sformatf("{%s addr %h size %0d subop %0d payload %h}", h.msg_type.fwd.name()
                   , h.addr, 1 << h.size, h.subop, h.payload);
endfunction

// A header with every field random but the ones given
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

// n bytes at the LSB of d, replicated across the 64 bits (BedRock's
// convention for data narrower than the bus)
function automatic logic [63:0] replicate64(logic [63:0] d, int n);
  for (int b = n; b < 8; b++) d[8*b+:8] = d[8*(b % n)+:8];
  return d;
endfunction
