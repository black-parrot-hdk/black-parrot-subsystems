// Nonsynthesizable OpenPiton L1.5 for testbenches: answers bp_pce requests
// (encodings in openpiton/v/bp_pce_l15_if.svh) from a sparse byte memory.
//
// OpenPiton is big-endian: in a request's data and in each return dword
// data_k, the byte at the lowest address is in bits [63:56]. Requests are
// answered one at a time, in order:
//   load / imiss, nc=0   whole line (16 B in data_0..1 / 32 B in data_0..3),
//                        e_load_ret / e_ifill_ret
//   load / imiss, nc=1   the 2^(size-1) bytes at address, replicated across
//                        every dword (so they also sit at their own offset),
//                        noncacheable set
//   store                writes its bytes (taken from their address's byte
//                        position in data), e_st_ack
//   amo, amo_op lr       reserves address, returns its 16 B line, atomic set
//   amo, amo_op sc       stores if address is reserved; returns 0 if it
//                        stored, 1 if not, replicated, atomic+noncacheable
//   amo, other amo_op    read-modify-write; returns the old value,
//                        replicated, atomic+noncacheable
// Any store or amo ends the reservation. Bytes never written read as
// init_byte(addr). inval(...) queues an e_evict_req invalidation and wakeup()
// an e_int_ret (what wakes a tile that is waiting for one), sent ahead
// of the next response. Every accepted request is logged in req_log. With
// random_delay_p, ready and valid wait a random number of cycles.
`include "bp_pce_l15_if.svh"

module bp_nonsynth_l15
 #(parameter paddr_width_p = 40
   , parameter random_delay_p = 1
   `declare_bp_pce_l15_if_widths(paddr_width_p, 64)
   )
  (input                                       clk_i
   , input                                     reset_i

   , input                                     pce_l15_req_v_i
   , input [bp_pce_l15_req_width_lp-1:0]       pce_l15_req_i
   , output logic                              pce_l15_req_ready_and_o

   , output logic                              l15_pce_ret_v_o
   , output logic [bp_l15_pce_ret_width_lp-1:0] l15_pce_ret_o
   , input                                     l15_pce_ret_ready_and_i
   );

  `declare_bp_pce_l15_if(paddr_width_p, 64);

  logic [7:0] mem [logic [paddr_width_p-1:0]];
  logic [paddr_width_p-1:0] resv_addr;
  logic resv_v = 1'b0;

  bp_pce_l15_req_s req_q [$];
  bp_l15_pce_ret_s note_q [$];
  logic [bp_pce_l15_req_width_lp-1:0] req_log [$];

  function automatic bit go();
    return (random_delay_p == 0) || ($urandom_range(3) != 0);
  endfunction

  function automatic logic [7:0] init_byte(logic [paddr_width_p-1:0] addr);
    return 8'(addr) ^ 8'(addr >> 8) ^ 8'(addr >> 16) ^ 8'(addr >> 24) ^ 8'h3c;
  endfunction

  function automatic logic [7:0] load_byte(logic [paddr_width_p-1:0] addr);
    return mem.exists(addr) ? mem[addr] : init_byte(addr);
  endfunction

  // n little-endian bytes from addr
  function automatic logic [63:0] load(logic [paddr_width_p-1:0] addr, int n);
    logic [63:0] r = '0;
    for (int i = 0; i < n; i++) r[8*i+:8] = load_byte(addr+i);
    return r;
  endfunction

  function automatic void store(logic [paddr_width_p-1:0] addr, int n, logic [63:0] v);
    for (int i = 0; i < n; i++) mem[addr+i] = v[8*i+:8];
  endfunction

  // Big-endian dword of the 8 bytes from addr
  function automatic logic [63:0] be_dword(logic [paddr_width_p-1:0] addr);
    logic [63:0] r;
    for (int j = 0; j < 8; j++) r[63-8*j-:8] = load_byte(addr+j);
    return r;
  endfunction

  // n little-endian bytes of v, replicated across a big-endian dword
  function automatic logic [63:0] be_repl(logic [63:0] v, int n);
    logic [63:0] r;
    for (int j = 0; j < 8; j++) r[63-8*j-:8] = v[8*(j%n)+:8];
    return r;
  endfunction

  // The n bytes a request carries for addr, little-endian
  function automatic logic [63:0] req_bytes(bp_pce_l15_req_s r, int n);
    logic [63:0] v = '0;
    for (int i = 0; i < n; i++) v[8*i+:8] = r.data[63-8*((r.address+i)%8)-:8];
    return v;
  endfunction

  function automatic logic [63:0] sext(logic [63:0] v, int n);
    return (n == 8) ? v : {{32{v[31]}}, v[31:0]};
  endfunction

  function automatic logic [63:0] amo(bp_pce_l15_amo_type_e op, logic [63:0] a, logic [63:0] b, int n);
    logic signed [63:0] sa = sext(a, n), sb = sext(b, n);
    logic [63:0] ua = (n == 8) ? a : {32'b0, a[31:0]}, ub = (n == 8) ? b : {32'b0, b[31:0]};
    case (op)
      e_amo_op_swap: return b;
      e_amo_op_add : return a + b;
      e_amo_op_and : return a & b;
      e_amo_op_or  : return a | b;
      e_amo_op_xor : return a ^ b;
      e_amo_op_max : return (sa > sb) ? a : b;
      e_amo_op_min : return (sa < sb) ? a : b;
      e_amo_op_maxu: return (ua > ub) ? a : b;
      e_amo_op_minu: return (ua < ub) ? a : b;
      default: $fatal(1, "%m: unsupported amo_op %s", op.name());
    endcase
  endfunction

  function automatic bp_l15_pce_ret_s respond(bp_pce_l15_req_s r);
    bp_l15_pce_ret_s t = '0;
    int n = (r.size == e_l15_size_0B) ? 0 : (1 << (r.size - 1));
    logic [63:0] d = '0;
    bit repl = 1'b0;
    if (r.address % ((n == 0) ? 1 : n) != 0)
      $fatal(1, "%m: %0d-byte request to unaligned address %h", n, r.address);
    case (r.rqtype)
      e_load_req, e_imiss_req: begin
        t.rtntype = (r.rqtype == e_imiss_req) ? e_ifill_ret : e_load_ret;
        t.noncacheable = r.nc;
        if (!r.nc) begin
          automatic int line = (r.rqtype == e_imiss_req) ? 32 : 16;
          automatic logic [paddr_width_p-1:0] base = r.address & ~(paddr_width_p'(line-1));
          t.data_0 = be_dword(base);
          t.data_1 = be_dword(base+8);
          if (line == 32) begin
            t.data_2 = be_dword(base+16);
            t.data_3 = be_dword(base+24);
          end
        end else begin
          d = be_repl(load(r.address, n), n);
          repl = 1'b1;
        end
      end
      e_store_req: begin
        t.rtntype = e_st_ack;
        store(r.address, n, req_bytes(r, n));
        resv_v = 1'b0;
      end
      e_amo_req: begin
        t.rtntype = e_atomic_ret;
        t.atomic = 1'b1;
        t.noncacheable = 1'b1;
        case (r.amo_op)
          e_amo_op_lr: begin
            automatic logic [paddr_width_p-1:0] base = r.address & ~(paddr_width_p'(15));
            t.noncacheable = 1'b0;
            t.data_0 = be_dword(base);
            t.data_1 = be_dword(base+8);
            resv_v = 1'b1;
            resv_addr = r.address;
          end
          e_amo_op_sc: begin
            automatic bit ok = resv_v && (resv_addr == r.address);
            if (ok) store(r.address, n, req_bytes(r, n));
            d = be_repl(ok ? 64'h0 : 64'h1, n);
            repl = 1'b1;
            resv_v = 1'b0;
          end
          default: begin
            automatic logic [63:0] old = load(r.address, n);
            store(r.address, n, amo(r.amo_op, old, req_bytes(r, n), n));
            d = be_repl(old, n);
            repl = 1'b1;
            resv_v = 1'b0;
          end
        endcase
      end
      default: $fatal(1, "%m: unsupported rqtype %b", r.rqtype);
    endcase
    if (repl)
      {t.data_0, t.data_1, t.data_2, t.data_3} = {4{d}};
    return t;
  endfunction

  task automatic inval(input bit icache, input bit all_way, input logic [11:0] addr_15_4
                       , input logic [1:0] way);
    bp_l15_pce_ret_s t = '0;
    t.rtntype = e_evict_req;
    t.inval_address_15_4 = addr_15_4;
    t.inval_way = way;
    if (icache) begin
      t.inval_icache_inval   = ~all_way;
      t.inval_icache_all_way =  all_way;
    end else begin
      t.inval_dcache_inval   = ~all_way;
      t.inval_dcache_all_way =  all_way;
    end
    note_q.push_back(t);
  endtask

  task automatic wakeup();
    bp_l15_pce_ret_s t = '0;
    t.rtntype = e_int_ret;
    note_q.push_back(t);
  endtask

  always @(posedge clk_i) begin
    if (reset_i) begin
      pce_l15_req_ready_and_o <= 1'b0;
      l15_pce_ret_v_o         <= 1'b0;
    end else begin
      if (pce_l15_req_v_i & pce_l15_req_ready_and_o) begin
        req_q.push_back(pce_l15_req_i);
        req_log.push_back(pce_l15_req_i);
      end

      if (l15_pce_ret_v_o & l15_pce_ret_ready_and_i) l15_pce_ret_v_o <= 1'b0;
      if ((~l15_pce_ret_v_o | l15_pce_ret_ready_and_i) && go()) begin
        if (note_q.size() != 0) begin
          l15_pce_ret_o   <= note_q.pop_front();
          l15_pce_ret_v_o <= 1'b1;
        end else if (req_q.size() != 0) begin
          l15_pce_ret_o   <= respond(req_q.pop_front());
          l15_pce_ret_v_o <= 1'b1;
        end
      end

      pce_l15_req_ready_and_o <= (req_q.size() == 0) && go();
    end
  end

endmodule
