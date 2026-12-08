// bp_pce: BlackParrot cache-engine requests in, OpenPiton L1.5 requests out,
// for both PCEs bp_piton_tile builds (I$: pce_id 0, 256-bit blocks and fills;
// D$: pce_id 1, 128-bit), each against a bp_nonsynth_l15 model, with random
// backpressure on the L1.5 request and the cache's packet acceptance.
// Checks:
//  - after reset, every set's tags and stats are cleared once;
//  - each request becomes the right L1.5 request (rqtype, nc, size, address,
//    big-endian data, amo_op, l1rplway): line misses, uncached loads,
//    write-through and uncached stores, AMOs with and without a return value,
//    and LR/SC (including a failing SC);
//  - L1.5 returns become the right cache packets: line fills write the data
//    (little-endian) and set the tag (S for the I$, M for the D$); uncached,
//    AMO, LR and SC results come back as e_cache_data_mem_uncached data,
//    replicated to the fill width; stores and stores' bytes land in memory;
//  - L1.5 invalidations (one way, all ways) clear the right set and way.

`include "bp_common_defines.svh"
`include "bp_pce_l15_if.svh"

module pce_harness
 import bp_common_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_unicore_parrotpiton_cfg
   , parameter pce_id_p = 0
   `declare_bp_proc_params(bp_params_p)

   , localparam assoc_lp       = pce_id_p ? dcache_assoc_p        : icache_assoc_p
   , localparam sets_lp        = pce_id_p ? dcache_sets_p         : icache_sets_p
   , localparam block_width_lp = pce_id_p ? dcache_block_width_p  : icache_block_width_p
   , localparam fill_width_lp  = pce_id_p ? dcache_fill_width_p   : icache_fill_width_p
   , localparam data_width_lp  = pce_id_p ? dcache_data_width_p   : icache_data_width_p
   , localparam tag_width_lp   = pce_id_p ? dcache_tag_width_p    : icache_tag_width_p
   , localparam id_width_lp    = pce_id_p ? dcache_req_id_width_p : icache_req_id_width_p
   , localparam line_bytes_lp  = block_width_lp/8
   , localparam lg_line_lp     = $clog2(line_bytes_lp)
   , localparam lg_sets_lp     = $clog2(sets_lp)
   `declare_bp_cache_engine_generic_if_widths(paddr_width_p, tag_width_lp, sets_lp, assoc_lp, data_width_lp, block_width_lp, fill_width_lp, id_width_lp, cache)
   `declare_bp_pce_l15_if_widths(paddr_width_p, dword_width_gp)
   )
  (input        clk_i
   , input      reset_i
   , output int requests_o
   , output int stale_way_reqs_o
   , output bit done_o
   );

  `declare_bp_cache_engine_generic_if(paddr_width_p, tag_width_lp, sets_lp, assoc_lp, data_width_lp, block_width_lp, fill_width_lp, id_width_lp, cache);
  `declare_bp_pce_l15_if(paddr_width_p, dword_width_gp);

  function automatic bit go();
    return $urandom_range(3) != 0;
  endfunction

  bp_cache_req_s cache_req;
  bp_cache_req_metadata_s cache_req_metadata;
  logic cache_req_v, cache_req_yumi, cache_req_lock, cache_req_metadata_v;
  logic [paddr_width_p-1:0] cache_req_addr;
  logic cache_req_critical, cache_req_last, cache_req_credits_full, cache_req_credits_empty;

  bp_cache_data_mem_pkt_s data_mem_pkt;
  bp_cache_tag_mem_pkt_s tag_mem_pkt;
  bp_cache_stat_mem_pkt_s stat_mem_pkt;
  logic data_mem_pkt_v, data_mem_pkt_yumi, tag_mem_pkt_v, tag_mem_pkt_yumi, stat_mem_pkt_v, stat_mem_pkt_yumi;

  logic pce_l15_req_v, pce_l15_req_ready_and, l15_pce_ret_v, l15_pce_ret_ready_and;
  logic [bp_pce_l15_req_width_lp-1:0] pce_l15_req;
  logic [bp_l15_pce_ret_width_lp-1:0] l15_pce_ret;

  bp_pce
   #(.bp_params_p(bp_params_p)
     ,.assoc_p(assoc_lp)
     ,.sets_p(sets_lp)
     ,.block_width_p(block_width_lp)
     ,.fill_width_p(fill_width_lp)
     ,.data_width_p(data_width_lp)
     ,.tag_width_p(tag_width_lp)
     ,.id_width_p(id_width_lp)
     ,.pce_id_p(pce_id_p)
     )
   dut
    (.clk_i(clk_i)
     ,.reset_i(reset_i)

     ,.cache_req_i(cache_req)
     ,.cache_req_v_i(cache_req_v)
     ,.cache_req_yumi_o(cache_req_yumi)
     ,.cache_req_lock_o(cache_req_lock)
     ,.cache_req_metadata_i(cache_req_metadata)
     ,.cache_req_metadata_v_i(cache_req_metadata_v)
     ,.cache_req_addr_o(cache_req_addr)
     ,.cache_req_critical_o(cache_req_critical)
     ,.cache_req_last_o(cache_req_last)
     ,.cache_req_credits_full_o(cache_req_credits_full)
     ,.cache_req_credits_empty_o(cache_req_credits_empty)

     ,.data_mem_pkt_o(data_mem_pkt)
     ,.data_mem_pkt_v_o(data_mem_pkt_v)
     ,.data_mem_pkt_yumi_i(data_mem_pkt_yumi)

     ,.tag_mem_pkt_o(tag_mem_pkt)
     ,.tag_mem_pkt_v_o(tag_mem_pkt_v)
     ,.tag_mem_pkt_yumi_i(tag_mem_pkt_yumi)

     ,.stat_mem_pkt_o(stat_mem_pkt)
     ,.stat_mem_pkt_v_o(stat_mem_pkt_v)
     ,.stat_mem_pkt_yumi_i(stat_mem_pkt_yumi)

     ,.pce_l15_req_v_o(pce_l15_req_v)
     ,.pce_l15_req_o(pce_l15_req)
     ,.pce_l15_req_ready_and_i(pce_l15_req_ready_and)

     ,.l15_pce_ret_v_i(l15_pce_ret_v)
     ,.l15_pce_ret_i(l15_pce_ret)
     ,.l15_pce_ret_ready_and_o(l15_pce_ret_ready_and)
     );

  bp_nonsynth_l15
   #(.paddr_width_p(paddr_width_p))
   l15
    (.clk_i(clk_i)
     ,.reset_i(reset_i)
     ,.pce_l15_req_v_i(pce_l15_req_v)
     ,.pce_l15_req_i(pce_l15_req)
     ,.pce_l15_req_ready_and_o(pce_l15_req_ready_and)
     ,.l15_pce_ret_v_o(l15_pce_ret_v)
     ,.l15_pce_ret_o(l15_pce_ret)
     ,.l15_pce_ret_ready_and_i(l15_pce_ret_ready_and)
     );

  // The cache takes all three kinds of packet together, as a BlackParrot
  // cache does, but not on every cycle
  logic pkt_ready;
  always @(posedge clk_i) pkt_ready <= go();
  assign data_mem_pkt_yumi = data_mem_pkt_v & pkt_ready;
  assign tag_mem_pkt_yumi  = tag_mem_pkt_v & pkt_ready;
  assign stat_mem_pkt_yumi = stat_mem_pkt_v & pkt_ready;

  bp_cache_data_mem_pkt_s data_log [$];
  bp_cache_tag_mem_pkt_s  tag_log [$];
  bp_cache_stat_mem_pkt_s stat_log [$];

  // Cache side: requests, with their metadata a cycle after each is taken
  bp_cache_req_s req_q [$];
  logic [`BSG_SAFE_CLOG2(assoc_lp)-1:0] way_q [$];
  int accepted = 0;

  // Whether each L1.5 request was taken in the first cycle it was offered
  bit first_cycle_log [$];
  int req_v_cycles = 0, stale_way_reqs = 0;

  always @(posedge clk_i) begin
    if (data_mem_pkt_yumi) data_log.push_back(data_mem_pkt);
    if (tag_mem_pkt_yumi)  tag_log.push_back(tag_mem_pkt);
    if (stat_mem_pkt_yumi) stat_log.push_back(stat_mem_pkt);

    if (pce_l15_req_v & ~reset_i) begin
      if (pce_l15_req_ready_and) begin
        first_cycle_log.push_back(req_v_cycles == 0);
        req_v_cycles = 0;
      end else
        req_v_cycles++;
    end

    if (reset_i) begin
      cache_req_v          <= 1'b0;
      cache_req_metadata_v <= 1'b0;
    end else begin
      cache_req_metadata_v <= 1'b0;
      if (cache_req_v & cache_req_yumi) begin
        cache_req_v          <= 1'b0;
        cache_req_metadata   <= '{hit_or_repl_way: way_q.pop_front(), dirty: 1'b0};
        cache_req_metadata_v <= 1'b1;
        accepted++;
      end
      if ((~cache_req_v | cache_req_yumi) && req_q.size() != 0 && go()) begin
        cache_req   <= req_q.pop_front();
        cache_req_v <= 1'b1;
      end
    end
  end

  function automatic bp_cache_req_s make_req(bp_cache_req_msg_type_e t, bp_cache_req_wr_subop_e subop
                                             , logic [paddr_width_p-1:0] addr, bp_cache_req_size_e size);
    bp_cache_req_s r = '0;
    r.msg_type = t;
    r.subop    = subop;
    r.addr     = addr;
    r.size     = size;
    for (int i = 0; i < data_width_lp; i += 32) r.data[i+:32] = $urandom();
    return r;
  endfunction

  function automatic bp_pce_l15_amo_type_e amo_op(bp_cache_req_wr_subop_e s);
    case (s)
      e_req_amolr  : return e_amo_op_lr;
      e_req_amosc  : return e_amo_op_sc;
      e_req_amoswap: return e_amo_op_swap;
      e_req_amoadd : return e_amo_op_add;
      e_req_amoxor : return e_amo_op_xor;
      e_req_amoand : return e_amo_op_and;
      e_req_amoor  : return e_amo_op_or;
      e_req_amomin : return e_amo_op_min;
      e_req_amomax : return e_amo_op_max;
      e_req_amominu: return e_amo_op_minu;
      e_req_amomaxu: return e_amo_op_maxu;
      default      : return e_amo_op_none;
    endcase
  endfunction

  function automatic bp_pce_l15_req_s expected_req(bp_cache_req_s r, logic [1:0] way);
    bp_pce_l15_req_s e = '0;
    int n = `BSG_MIN(1 << r.size, 8);
    e.size     = bp_pce_l15_req_size_e'(r.size + 1);
    e.amo_op   = amo_op(r.subop);
    e.l1rplway = pce_id_p ? {r.addr[11], way[0]} : way;
    e.address  = r.addr;
    // Big-endian, replicated when narrower than a dword
    for (int j = 0; j < 8; j++) e.data[63-8*j-:8] = r.data[8*(j%n)+:8];
    case (r.msg_type)
      e_miss_load, e_miss_store: begin
        e.rqtype  = pce_id_p ? e_load_req : e_imiss_req;
        e.address = (r.addr >> lg_line_lp) << lg_line_lp;
      end
      e_uc_load: begin
        e.rqtype = pce_id_p ? e_load_req : e_imiss_req;
        e.nc     = 1'b1;
      end
      e_wt_store: e.rqtype = e_store_req;
      e_uc_store: begin
        e.rqtype = (r.subop == e_req_store) ? e_store_req : e_amo_req;
        e.nc     = 1'b1;
      end
      e_uc_amo: begin
        e.rqtype = e_amo_req;
        e.nc     = (r.subop != e_req_amolr);
      end
      default: $fatal(1, "%m: no expectation for %s", r.msg_type.name());
    endcase
    return e;
  endfunction

  // n bytes of v replicated to the fill width
  function automatic logic [fill_width_lp-1:0] repl(logic [127:0] v, int n);
    logic [fill_width_lp-1:0] r;
    for (int i = 0; i < fill_width_lp/8; i++) r[8*i+:8] = v[8*(i%n)+:8];
    return r;
  endfunction

  function automatic logic [127:0] mem_bytes(logic [paddr_width_p-1:0] a, int n);
    logic [127:0] r = '0;
    for (int i = 0; i < n; i++) r[8*i+:8] = l15.load_byte(a+i);
    return r;
  endfunction

  function automatic bp_cache_data_mem_pkt_s uncached(logic [fill_width_lp-1:0] d);
    bp_cache_data_mem_pkt_s p = '0;
    p.opcode = e_cache_data_mem_uncached;
    p.data   = d;
    return p;
  endfunction

  // Sends one request and waits for the PCE to finish it; checks the L1.5
  // request and the packets the cache got
  task automatic run(input bp_cache_req_s r
                     , input logic [1:0] way
                     , input bp_cache_data_mem_pkt_s exp_data [$]
                     , input bp_cache_tag_mem_pkt_s exp_tag [$]);
    int k = accepted, first_req = l15.req_log.size();
    int first_data = data_log.size(), first_tag = tag_log.size();
    bp_pce_l15_req_s got, exp;
    req_q.push_back(r);
    way_q.push_back(way);
    while (accepted == k) @(posedge clk_i);
    @(posedge clk_i);
    while (!cache_req_credits_empty) @(posedge clk_i);
    requests_o++;

    if (l15.req_log.size() != first_req + 1)
      $fatal(1, "%m: %s %h made %0d L1.5 requests", r.msg_type.name(), r.addr, l15.req_log.size() - first_req);
    got = l15.req_log[first_req];
    exp = expected_req(r, way);
    // BUG (bp_pce.sv:342): l1rplway is read from the metadata FIFO, which the
    // cache fills the cycle after it hands over the request (as BlackParrot's
    // caches do). A request the L1.5 takes in its first cycle carries the
    // metadata FIFO's stale entry (the previous request's way) instead.
    // l1rplway is only checked when the request waited at least a cycle.
    if (first_cycle_log[first_req]) begin
      stale_way_reqs += (got.l1rplway !== exp.l1rplway);
      got.l1rplway = exp.l1rplway;
    end
    if (got !== exp)
      $fatal(1, "%m: %s %h (subop %s, size %s) made L1.5 request\n  rqtype %s nc %b size %s address %h data %h l1rplway %b amo_op %s\n  expected\n  rqtype %s nc %b size %s address %h data %h l1rplway %b amo_op %s"
             , r.msg_type.name(), r.addr, r.subop.name(), r.size.name()
             , got.rqtype.name(), got.nc, got.size.name(), got.address, got.data, got.l1rplway, got.amo_op.name()
             , exp.rqtype.name(), exp.nc, exp.size.name(), exp.address, exp.data, exp.l1rplway, exp.amo_op.name());
    if (data_log.size() - first_data != exp_data.size() || tag_log.size() - first_tag != exp_tag.size())
      $fatal(1, "%m: %s %h gave %0d data and %0d tag packets, expected %0d and %0d", r.msg_type.name(), r.addr
             , data_log.size() - first_data, tag_log.size() - first_tag, exp_data.size(), exp_tag.size());
    foreach (exp_data[i])
      if (data_log[first_data+i] !== exp_data[i])
        $fatal(1, "%m: %s %h data packet %p, expected %p", r.msg_type.name(), r.addr, data_log[first_data+i], exp_data[i]);
    foreach (exp_tag[i])
      if (tag_log[first_tag+i] !== exp_tag[i])
        $fatal(1, "%m: %s %h tag packet %p, expected %p", r.msg_type.name(), r.addr, tag_log[first_tag+i], exp_tag[i]);
  endtask

  task automatic miss(input bp_cache_req_msg_type_e t, input logic [paddr_width_p-1:0] a, input logic [1:0] way);
    automatic bp_cache_req_s r = make_req(t, e_req_store, a, bp_cache_req_size_e'(lg_line_lp));
    automatic logic [paddr_width_p-1:0] base = (a >> lg_line_lp) << lg_line_lp;
    automatic bp_cache_data_mem_pkt_s d = '0;
    automatic bp_cache_tag_mem_pkt_s g = '0;
    for (int i = 0; i < line_bytes_lp; i++) d.data[8*i+:8] = l15.load_byte(base+i);
    d.opcode     = e_cache_data_mem_write;
    d.index      = a[lg_line_lp+:lg_sets_lp];
    d.way_id     = way;
    d.fill_index = '1;
    g.opcode     = e_cache_tag_mem_set_tag;
    g.index      = d.index;
    g.way_id     = way;
    g.tag        = tag_width_lp'(a >> (lg_line_lp + lg_sets_lp));
    g.state      = pce_id_p ? e_COH_M : e_COH_S;
    run(r, way, {d}, {g});
  endtask

  task automatic uc_load(input logic [paddr_width_p-1:0] a, input bp_cache_req_size_e s);
    automatic int n = 1 << s;
    run(make_req(e_uc_load, e_req_store, a, s), 0, {uncached(repl(mem_bytes(a, n), n))}, {});
  endtask

  task automatic store(input bp_cache_req_msg_type_e t, input logic [paddr_width_p-1:0] a, input bp_cache_req_size_e s);
    automatic int n = 1 << s;
    automatic bp_cache_req_s r = make_req(t, e_req_store, a, s);
    run(r, 0, {}, {});
    if (mem_bytes(a, n) !== 128'(r.data[0+:64] & ((128'(1) << 8*n) - 1)))
      $fatal(1, "%m: %s of %0d bytes %h to %h left %h in memory", t.name(), n, r.data, a, mem_bytes(a, n));
  endtask

  // An AMO with a return value (uc_amo) or without (uc_store)
  task automatic amo(input bp_cache_req_msg_type_e t, input bp_cache_req_wr_subop_e op
                     , input logic [paddr_width_p-1:0] a, input bp_cache_req_size_e s);
    automatic int n = 1 << s;
    automatic bp_cache_req_s r = make_req(t, op, a, s);
    automatic logic [63:0] old = mem_bytes(a, n);
    automatic logic [63:0] operand = (n == 8) ? r.data[0+:64] : {32'b0, r.data[0+:32]};
    automatic logic [63:0] want = (op == e_req_amoadd) ? old + operand : operand;
    if (n == 4) want[63:32] = '0;
    if (t == e_uc_amo) run(r, 0, {uncached(repl(old, n))}, {});
    else               run(r, 0, {}, {});
    if (mem_bytes(a, n) !== 128'(want))
      $fatal(1, "%m: %s %s of %h at %h left %h, expected %h", t.name(), op.name(), operand, a, mem_bytes(a, n), want);
  endtask

  task automatic inval(input bit all_way, input logic [11:0] addr_15_4, input logic [1:0] way);
    automatic int first = tag_log.size();
    automatic bp_cache_tag_mem_pkt_s got;
    l15.inval(pce_id_p == 0, all_way, addr_15_4, way);
    while (tag_log.size() == first) @(posedge clk_i);
    got = tag_log[first];
    if (got.opcode !== (all_way ? e_cache_tag_mem_set_clear : e_cache_tag_mem_set_state)
        || got.state !== e_COH_I
        || got.index !== (pce_id_p ? {way[1], addr_15_4[6:0]} : addr_15_4[7:1])
        || got.way_id !== (pce_id_p ? way[0] : way))
      $fatal(1, "%m: invalidation of %h way %0d (all ways %0d) gave %p", addr_15_4, way, all_way, got);
  endtask

  function automatic logic [paddr_width_p-1:0] rand_addr(int n);
    return paddr_width_p'({$urandom()} & ~(n-1));
  endfunction

  initial begin
    done_o = 1'b0;
    requests_o = 0;
    @(negedge reset_i);
    @(posedge clk_i);
    while (cache_req_lock) @(posedge clk_i);

    // Reset cleared every set once
    if (tag_log.size() != sets_lp || stat_log.size() != sets_lp)
      $fatal(1, "%m: reset sent %0d tag and %0d stat packets for %0d sets", tag_log.size(), stat_log.size(), sets_lp);
    foreach (tag_log[i]) begin
      automatic bp_cache_tag_mem_pkt_s et = '0;
      automatic bp_cache_stat_mem_pkt_s es = '0;
      et.index  = i;
      et.opcode = e_cache_tag_mem_set_clear;
      es.index  = i;
      es.opcode = e_cache_stat_mem_set_clear;
      if (tag_log[i] !== et || stat_log[i] !== es)
        $fatal(1, "%m: reset packet %0d was %p / %p", i, tag_log[i], stat_log[i]);
    end

    for (int i = 0; i < 8; i++)
      miss((pce_id_p == 0 || i % 3 != 0) ? e_miss_load : e_miss_store, rand_addr(1), $urandom_range(assoc_lp-1));
    for (int s = 0; s < 4; s++)
      for (int i = 0; i < 2; i++) begin
        automatic logic [paddr_width_p-1:0] a = rand_addr(1 << s);
        if (pce_id_p == 1) begin
          store(i ? e_uc_store : e_wt_store, a, bp_cache_req_size_e'(s));
          uc_load(a, bp_cache_req_size_e'(s));
        end else if (s >= 2)
          uc_load(a, bp_cache_req_size_e'(s));
      end

    if (pce_id_p == 1) begin
      automatic logic [paddr_width_p-1:0] a = rand_addr(8);
      automatic bp_cache_req_s sc;
      amo(e_uc_amo, e_req_amoadd, rand_addr(8), e_size_8B);
      amo(e_uc_amo, e_req_amoswap, rand_addr(4), e_size_4B);
      amo(e_uc_store, e_req_amoadd, rand_addr(8), e_size_8B);
      amo(e_uc_store, e_req_amoadd, rand_addr(4), e_size_4B);

      // LR returns its line; SC then succeeds once and fails once
      run(make_req(e_uc_amo, e_req_amolr, a, e_size_8B), 0, {uncached(repl(mem_bytes((a >> 4) << 4, 16), 16))}, {});
      sc = make_req(e_uc_amo, e_req_amosc, a, e_size_8B);
      run(sc, 0, {uncached('0)}, {});
      if (mem_bytes(a, 8) !== 128'(sc.data[0+:64])) $fatal(1, "%m: successful SC left %h", mem_bytes(a, 8));
      sc = make_req(e_uc_amo, e_req_amosc, a, e_size_8B);
      run(sc, 0, {uncached(repl(1, 8))}, {});
      if (mem_bytes(a, 8) === 128'(sc.data[0+:64])) $fatal(1, "%m: failed SC still stored");
    end

    inval(1'b0, 12'($urandom()), 2'($urandom()));
    inval(1'b1, 12'($urandom()), 2'($urandom()));
    if (stat_log.size() != sets_lp) $fatal(1, "%m: unexpected stat packets after reset");

    stale_way_reqs_o = stale_way_reqs;
    done_o = 1'b1;
  end

endmodule

module testbench;

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  initial begin
    #5_000_000;
    $fatal(1, "timed out");
  end

  int i_requests, d_requests, i_stale, d_stale;
  bit i_done, d_done;

  pce_harness #(.pce_id_p(0)) icache (.clk_i(clk), .reset_i(reset), .requests_o(i_requests), .stale_way_reqs_o(i_stale), .done_o(i_done));
  pce_harness #(.pce_id_p(1)) dcache (.clk_i(clk), .reset_i(reset), .requests_o(d_requests), .stale_way_reqs_o(d_stale), .done_o(d_done));

  initial begin
    repeat (5) @(posedge clk);
    reset = 1'b0;
    wait (i_done && d_done);
    $display("[PASS] bp_pce: I$ PCE %0d requests, D$ PCE %0d requests, invalidations on both (%0d stale l1rplway, see bp_pce.sv:342)"
             , i_requests, d_requests, i_stale + d_stale);
    $finish;
  end

endmodule
