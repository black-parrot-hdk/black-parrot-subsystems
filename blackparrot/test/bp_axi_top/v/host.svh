// The host device each top's I/O reaches: a bsg_nonsynth_axil_mem whose
// writes are decoded by address, as BlackParrot's host device map has them
// (bp_common_host_pkgdef.svh): putchar 0x0010_1xxx, finish 0x0010_2xxx,
// putint 0x0010_5xxx; a write's data byte (or word) is at the lane its
// address selects. Reads may only be of getchar (0x0010_0xxx), which
// returns the memory's init_data.

typedef struct {
  string out;
  logic [31:0] putints [$];
  int finish;           // -1 until the program finishes
  int finish_cycle;
  int seen;             // writes decoded
} dev_ctx_s;

dev_ctx_s a_dev_ctx = '{out: "", putints: '{}, finish: -1, finish_cycle: 0, seen: 0};
dev_ctx_s b_dev_ctx = '{out: "", putints: '{}, finish: -1, finish_cycle: 0, seen: 0};

`define HOST_DEVICE(ctx, dev, dw, who) \
  always @(posedge clk) \
    if (!reset) begin \
      while (ctx.seen < dev.w_addr_log.size()) begin \
        automatic logic [31:0] a = dev.w_addr_log[ctx.seen]; \
        automatic logic [dw-1:0] d = dev.w_data_log[ctx.seen]; \
        automatic int lane = a % (dw/8); \
        if (ctx.finish != -1) \
          $fatal(1, "%s: I/O write to %h after it finished", who, a); \
        case (a & 32'hffff_f000) \
          32'h0010_1000: ctx.out = {ctx.out, string'(d[8*lane+:8])}; \
          32'h0010_5000: ctx.putints.push_back(d[8*lane+:32]); \
          32'h0010_2000: begin ctx.finish = d[8*lane+:8]; ctx.finish_cycle = cycle; end \
          default: $fatal(1, "%s: I/O write to %h, not a host device address", who, a); \
        endcase \
        ctx.seen++; \
      end \
      foreach (dev.r_addr_log[i]) \
        if ((dev.r_addr_log[i] & 32'hffff_f000) != getchar_lp) \
          $fatal(1, "%s: I/O read from %h, not getchar", who, dev.r_addr_log[i]); \
    end

`HOST_DEVICE(a_dev_ctx, a_dev, a_axil_dw_lp, "bp_axi_top")
`HOST_DEVICE(b_dev_ctx, b_dev, b_axil_dw_lp, "bp_axil_top")

`define WAIT_FINISH(ctx) while (ctx.finish == -1) @(posedge clk)

`define CHECK_DEVICE(ctx, dev, who, getchar_data) \
  begin \
    if (ctx.finish != 0) \
      $fatal(1, "%s: finished with %0d: a doubleword of its lines read back wrong", who, ctx.finish); \
    if (ctx.out != message_lp) \
      $fatal(1, "%s: printed \"%s\", expected \"%s\"", who, ctx.out, message_lp); \
    if (ctx.putints.size() != 1 || ctx.putints[0] !== (getchar_data)) \
      $fatal(1, "%s: %0d putints (first %h), expected one of %h, the word getchar returned", who \
             , ctx.putints.size(), ctx.putints.size() ? ctx.putints[0] : 32'h0, getchar_data); \
    if (dev.r_addr_log.size() != 1) \
      $fatal(1, "%s: %0d I/O reads, expected the one of getchar", who, dev.r_addr_log.size()); \
  end
