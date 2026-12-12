// bp_piton_tile: BlackParrot as an OpenPiton tile (e_bp_unicore_parrotpiton_cfg)
// running prog.S (RV64IA, M-mode) against bp_nonsynth_l15, an L1.5 model with
// random ready/valid delays, on the tile's transducer ports. The testbench
// loads the program into the model, wakes the frozen tile with one L1.5
// interrupt return, and acts as the program's host through the uncached
// stores the tile sends:
//   PUTCHAR  must spell "BlackParrot\n"
//   PUTINT   must be mhartid, config_coreid_flat (3)
//   IRQ      raises the pin for the cause written; IRQ_ACK, from the
//            handler, drops it (the handler checks mcause itself)
//   SYNC     round r: changes memory and invalidates the line the program
//            cached: DSYNC := r in the D$ (rounds 1, 2), getval returns r-2
//            in the I$ (rounds 3, 4); one way in rounds 1 and 3 (the way the
//            fill's l1rplway named), all ways in rounds 2 and 4
//   FINISH   must be 0 (otherwise the number of the check that failed)
//
// Tests:
//  - boot: an uncached fetch at 0x1_0000, then cached I$ fills from DRAM
//  - D$ uncached loads of every size and sign, uncached stores
//  - write-through stores of every size; more lines in one D$ set than it
//    has ways; values read back
//  - every AMO (.d and .w) with its result, LR/SC that succeeds and fails
//  - each interrupt pin once, taken in M-mode
//  - L1.5 invalidations of one way and of all ways, in each cache: the
//    program spins until it sees the new data, so a lost one times out
//  - each L1.5 request kind in want[] is sent at least once: uncached and
//    cached fetches, loads and stores, and each AMO op
//
// Does not test:
//  - the real OpenPiton L1.5, transducer or NoC, or more than one tile
//  - more than one request outstanding at the L1.5 (the model answers each
//    before taking the next), or returns with threadid set
//  - L1.5 request fields (size, address, data, l1rplway) except through what
//    the program reads back; requests held stable while not acked
//  - AMOs with rd = x0 (bp_pce's no-return path), fence, cbo.* (bp_pce
//    asserts that it gets no clean, inval or flush request)
//  - invalidations of other sets, of both caches at once, several queued,
//    racing a fill, or during the SC backoff; that a one-way invalidation
//    leaves the other ways valid
//  - that the tile stays frozen until its first e_int_ret, or a later one
//  - D$ write-allocate (this configuration writes through), other configs,
//    config_coreid_flat >= 16, config_coreid_x/y
//  - the debug interrupt, exceptions, S/U mode, virtual memory
//  - a trap in prog.S steps 1-4 (mtvec is set at step 5): it times out
//    rather than finishing with 0xbad0000 + mcause
//  - bp_pce's own outputs against expected values, as its unit test did
//    (request fields, reset clears of every set, random invalidations)

`include "bp_common_defines.svh"
`include "bp_pce_l15_if.svh"

module testbench
 import bp_common_pkg::*;
 #(parameter bp_params_e bp_params_p = e_bp_unicore_parrotpiton_cfg
   `declare_bp_proc_params(bp_params_p)
   `declare_bp_pce_l15_if_widths(paddr_width_p, dword_width_gp)
   );

  `declare_bp_pce_l15_if(paddr_width_p, dword_width_gp);
  `include "prog.svh"

  localparam timeout_cycles_lp = 500000;
  localparam logic [7:0] coreid_lp = 8'd3;
  localparam string msg_lp = "BlackParrot\n";

  // prog.S's addresses
  localparam logic [paddr_width_p-1:0] boot_addr_lp = 'h1_0000;
  localparam logic [paddr_width_p-1:0] dram_addr_lp = paddr_width_p'('h8000_0000);
  localparam logic [paddr_width_p-1:0] ucdata_lp    = 'h10_0000;
  localparam logic [paddr_width_p-1:0] putchar_lp   = 'h10_1000;
  localparam logic [paddr_width_p-1:0] finish_lp    = 'h10_2000;
  localparam logic [paddr_width_p-1:0] irq_lp       = 'h10_3000;
  localparam logic [paddr_width_p-1:0] irq_ack_lp   = 'h10_3008;
  localparam logic [paddr_width_p-1:0] sync_lp      = 'h10_4000;
  localparam logic [paddr_width_p-1:0] putint_lp    = 'h10_5000;
  localparam logic [paddr_width_p-1:0] dsync_lp     = paddr_width_p'('h8030_0840);

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  initial if ($test$plusargs("trace")) begin
    $dumpfile("dump.fst");
    $dumpvars(0, testbench);
  end

  logic timer_irq, software_irq, m_external_irq, s_external_irq;

  bp_pce_l15_req_s req;
  logic req_v, req_ack;
  bp_l15_pce_ret_s ret;
  logic ret_v, ret_ack;

  bp_piton_tile
   #(.bp_params_p(bp_params_p))
   dut
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.config_coreid_x(8'd0)
     ,.config_coreid_y(8'd0)
     ,.config_coreid_flat(coreid_lp)

     ,.timer_irq_i(timer_irq)
     ,.software_irq_i(software_irq)
     ,.m_external_irq_i(m_external_irq)
     ,.s_external_irq_i(s_external_irq)

     ,.transducer_l15_rqtype(req.rqtype)
     ,.transducer_l15_nc(req.nc)
     ,.transducer_l15_size(req.size)
     ,.transducer_l15_val(req_v)
     ,.transducer_l15_address(req.address)
     ,.transducer_l15_data(req.data)
     ,.transducer_l15_l1rplway(req.l1rplway)
     ,.transducer_l15_threadid()
     ,.transducer_l15_amo_op(req.amo_op)
     ,.transducer_l15_prefetch()
     ,.transducer_l15_invalidate_cacheline()
     ,.transducer_l15_blockstore()
     ,.transducer_l15_blockinitstore()
     ,.transducer_l15_data_next_entry()
     ,.transducer_l15_csm_data()
     ,.l15_transducer_ack(req_ack)

     ,.l15_transducer_val(ret_v)
     ,.l15_transducer_returntype(ret.rtntype)
     ,.l15_transducer_data_0(ret.data_0)
     ,.l15_transducer_data_1(ret.data_1)
     ,.l15_transducer_data_2(ret.data_2)
     ,.l15_transducer_data_3(ret.data_3)
     ,.l15_transducer_noncacheable(ret.noncacheable)
     ,.l15_transducer_atomic(ret.atomic)
     ,.l15_transducer_threadid(ret.threadid)
     ,.l15_transducer_inval_address_15_4(ret.inval_address_15_4)
     ,.l15_transducer_inval_icache_inval(ret.inval_icache_inval)
     ,.l15_transducer_inval_dcache_inval(ret.inval_dcache_inval)
     ,.l15_transducer_inval_icache_all_way(ret.inval_icache_all_way)
     ,.l15_transducer_inval_dcache_all_way(ret.inval_dcache_all_way)
     ,.l15_transducer_inval_way(ret.inval_way)
     ,.transducer_l15_req_ack(ret_ack)
     );

  // The tile holds a request until the L1.5 acks it, and the L1.5 holds a
  // return until the tile acks it: valid/ready handshakes
  logic l15_ready;
  bp_nonsynth_l15
   #(.paddr_width_p(paddr_width_p))
   l15
    (.clk_i(clk)
     ,.reset_i(reset)
     ,.pce_l15_req_v_i(req_v)
     ,.pce_l15_req_i(req)
     ,.pce_l15_req_ready_and_o(l15_ready)
     ,.l15_pce_ret_v_o(ret_v)
     ,.l15_pce_ret_o(ret)
     ,.l15_pce_ret_ready_and_i(ret_ack)
     );
  assign req_ack = l15_ready & req_v;

  function automatic int req_bytes(bp_pce_l15_req_s r);
    return (r.size == e_l15_size_0B) ? 0 : (1 << (r.size - 1));
  endfunction

  // The n bytes a store carries for its address, little-endian
  function automatic logic [63:0] store_value(bp_pce_l15_req_s r);
    logic [63:0] v = '0;
    for (int i = 0; i < req_bytes(r); i++) v[8*i+:8] = r.data[63-8*((r.address+i)%8)-:8];
    return v;
  endfunction

  function automatic void load_words(logic [paddr_width_p-1:0] addr, logic [31:0] w [], int n);
    for (int i = 0; i < n; i++) l15.store(addr + 4*i, 4, 64'(w[i]));
  endfunction

  // The way the latest cached fill of addr's line went into
  function automatic logic [1:0] fill_way(bit icache, logic [paddr_width_p-1:0] addr);
    logic [paddr_width_p-1:0] line = icache ? (addr & ~paddr_width_p'(31)) : (addr & ~paddr_width_p'(15));
    for (int i = l15.req_log.size()-1; i >= 0; i--) begin
      automatic bp_pce_l15_req_s r = l15.req_log[i];
      if (r.rqtype == (icache ? e_imiss_req : e_load_req) && !r.nc && r.address == line)
        return r.l1rplway;
    end
    $fatal(1, "no fill of %h's line to invalidate", addr);
    return '0;
  endfunction

  // Request kinds seen, by {rqtype, nc, amo_op} (amo_op only means something
  // in an AMO request: bp_pce fills it in from the cache request either way)
  bit seen [bit [9:0]];
  function automatic bit [9:0] kind(bp_pce_l15_req_type_e t, bit nc, bp_pce_l15_amo_type_e op = e_amo_op_none);
    return {t, nc, op};
  endfunction

  string putchars = "";
  logic [63:0] putints [$];
  int irq_cause = -1, irqs = 0, rounds = 0;
  bit finished = 1'b0;
  logic [63:0] finish_code;

  function automatic void set_irq(int cause, logic v);
    case (cause)
      3      : software_irq   = v;
      7      : timer_irq      = v;
      9      : s_external_irq = v;
      11     : m_external_irq = v;
      default: $fatal(1, "IRQ for unknown cause %0d", cause);
    endcase
  endfunction

  initial {timer_irq, software_irq, m_external_irq, s_external_irq} = '0;

  always @(posedge clk) if (!reset && req_v && req_ack) begin
    automatic logic [63:0] v = store_value(req);
    seen[kind(req.rqtype, req.nc, (req.rqtype == e_amo_req) ? req.amo_op : e_amo_op_none)] = 1'b1;
    if (req.rqtype == e_store_req && req.nc)
      case (req.address)
        putchar_lp: putchars = {putchars, string'(v[7:0])};
        putint_lp : putints.push_back(v);
        irq_lp: begin
          if (irq_cause != -1) $fatal(1, "IRQ %0d requested while %0d is up", v, irq_cause);
          irq_cause = int'(v);
          set_irq(irq_cause, 1'b1);
        end
        irq_ack_lp: begin
          if (int'(v) != irq_cause) $fatal(1, "handler acknowledged cause %0d, but IRQ %0d is up", v, irq_cause);
          set_irq(irq_cause, 1'b0);
          irq_cause = -1;
          irqs++;
        end
        sync_lp: begin
          rounds++;
          if (v != 64'(rounds)) $fatal(1, "SYNC round %0d, expected %0d", v, rounds);
          if (rounds <= 2) begin
            l15.store(dsync_lp, 8, v);
            l15.inval(1'b0, rounds == 2, dsync_lp[15:4], (rounds == 2) ? {dsync_lp[11], 1'b0} : fill_way(1'b0, dsync_lp));
          end else begin
            // li a0, r-2
            l15.store(getval_addr_lp, 4, 64'({12'(rounds-2), 20'h00513}));
            l15.inval(1'b1, rounds == 4, getval_addr_lp[15:4], (rounds == 4) ? 2'b0 : fill_way(1'b1, getval_addr_lp));
          end
        end
        finish_lp: begin
          finish_code = v;
          finished = 1'b1;
        end
        default: ;
      endcase
  end

  initial begin
    automatic bit [9:0] want [$] = '{
      kind(e_imiss_req, 1), kind(e_imiss_req, 0), kind(e_load_req, 1), kind(e_load_req, 0)
      , kind(e_store_req, 1), kind(e_store_req, 0)
      , kind(e_amo_req, 0, e_amo_op_lr), kind(e_amo_req, 1, e_amo_op_sc)
      , kind(e_amo_req, 1, e_amo_op_swap), kind(e_amo_req, 1, e_amo_op_add)
      , kind(e_amo_req, 1, e_amo_op_and), kind(e_amo_req, 1, e_amo_op_or)
      , kind(e_amo_req, 1, e_amo_op_xor), kind(e_amo_req, 1, e_amo_op_max)
      , kind(e_amo_req, 1, e_amo_op_maxu), kind(e_amo_req, 1, e_amo_op_min)
      , kind(e_amo_req, 1, e_amo_op_minu)
      };
    automatic int cycles = 0;

    load_words(boot_addr_lp, boot_lp, boot_words_lp);
    load_words(dram_addr_lp, prog_lp, prog_words_lp);
    l15.store(ucdata_lp, 8, 64'h0123456789abcdef);
    l15.store(dsync_lp, 8, 64'h0);

    repeat (10) @(posedge clk);
    reset = 1'b0;
    repeat (10) @(posedge clk);
    l15.wakeup();

    while (!finished) begin
      @(posedge clk);
      if (++cycles == timeout_cycles_lp)
        $fatal(1, "timed out after %0d cycles: %0d IRQs, %0d SYNC rounds, putchar \"%s\""
               , cycles, irqs, rounds, putchars);
    end

    if (finish_code != 0)
      $fatal(1, "program failed: FINISH %h (check number, or 0xbad0000 + mcause)", finish_code);
    if (putchars != msg_lp)
      $fatal(1, "putchar \"%s\", expected \"%s\"", putchars, msg_lp);
    if (putints.size() != 1 || putints[0] != 64'(coreid_lp))
      $fatal(1, "putint %p, expected the hart ID %0d", putints, coreid_lp);
    if (irqs != 4 || rounds != 4)
      $fatal(1, "%0d IRQs and %0d SYNC rounds, expected 4 and 4", irqs, rounds);
    foreach (want[i])
      if (!seen.exists(want[i]))
        $fatal(1, "no L1.5 request {rqtype, nc, amo_op} = %b", want[i]);

    $display("[PASS] bp_piton_tile: program ran in %0d cycles, %0d L1.5 requests", cycles, l15.req_log.size());
    $finish;
  end

endmodule
