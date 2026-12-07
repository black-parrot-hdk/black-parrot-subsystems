// Smoke test for the generated rv_plic (make gen), through the register
// interface patches/import/opentitan gives it in place of TL-UL: programs a
// source's priority and enable, then checks that raising it interrupts the
// target, that a claim returns its ID and clears the interrupt, that it can't
// interrupt again until completed, and that the threshold masks it.

module testbench;
  import rv_plic_reg_pkg::*;

  localparam int SRCW = $clog2(NumSrc);

  // Register offsets (rv_plic_reg_pkg); the IDs the PLIC reports are source
  // indices, and source 0 means no interrupt
  localparam logic [31:0] Prio1Addr     = 32'h0000_0004;
  localparam logic [31:0] IpAddr        = 32'h0000_1000;
  localparam logic [31:0] Ie0Addr       = 32'h0000_2000;
  localparam logic [31:0] Threshold0Addr = 32'h0020_0000;
  localparam logic [31:0] Cc0Addr       = 32'h0020_0004;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  logic reg_we = 1'b0, reg_re = 1'b0, reg_error;
  logic [top_pkg::TL_AW-1:0] reg_addr = '0;
  logic [top_pkg::TL_DW-1:0] reg_wdata = '0, reg_rdata;
  logic [top_pkg::TL_DBW-1:0] reg_be = '1;

  logic [NumSrc-1:0]    intr_src = '0;
  logic [NumTarget-1:0] irq;
  logic [SRCW-1:0]      irq_id [NumTarget];

  rv_plic dut
    (.clk_i(clk)
     ,.rst_ni(rst_n)
     ,.reg_we(reg_we)
     ,.reg_re(reg_re)
     ,.reg_addr(reg_addr)
     ,.reg_wdata(reg_wdata)
     ,.reg_be(reg_be)
     ,.reg_rdata(reg_rdata)
     ,.reg_error(reg_error)
     ,.intr_src_i(intr_src)
     ,.irq_o(irq)
     ,.irq_id_o(irq_id)
     );

  task automatic write(input logic [31:0] addr, input logic [31:0] data);
    @(negedge clk);
    reg_addr = addr; reg_wdata = data; reg_we = 1'b1;
    @(posedge clk); #1;
    if (reg_error) $fatal(1, "write to %h errored", addr);
    reg_we = 1'b0;
  endtask

  task automatic read(input logic [31:0] addr, output logic [31:0] data);
    @(negedge clk);
    reg_addr = addr; reg_re = 1'b1;
    #1;
    data = reg_rdata;
    if (reg_error) $fatal(1, "read from %h errored", addr);
    @(posedge clk); #1;
    reg_re = 1'b0;
  endtask

  task automatic settle;
    repeat (8) @(posedge clk);
    #1;
  endtask

  task automatic expect_irq(input logic want, input string what);
    if (irq[0] !== want) $fatal(1, "%s: irq_o is %b, expected %b", what, irq[0], want);
    if (want && irq_id[0] !== SRCW'(1)) $fatal(1, "%s: irq_id_o is %0d, expected 1", what, irq_id[0]);
  endtask

  logic [31:0] data;

  initial begin
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    settle();
    expect_irq(1'b0, "after reset");

    write(Prio1Addr, 32'd1);
    write(Ie0Addr, 32'b10);
    write(Threshold0Addr, 32'd0);
    settle();
    expect_irq(1'b0, "enabled, source low");

    intr_src[1] = 1'b1;
    settle();
    read(IpAddr, data);
    if (data[1] !== 1'b1) $fatal(1, "IP is %h, expected bit 1 set", data);
    expect_irq(1'b1, "source raised");

    read(Cc0Addr, data);
    if (data[SRCW-1:0] !== SRCW'(1)) $fatal(1, "claim returned %0d, expected 1", data);
    settle();
    expect_irq(1'b0, "claimed");

    // Still claimed: the gateway holds the source until it is completed
    intr_src[1] = 1'b0;
    settle();
    intr_src[1] = 1'b1;
    settle();
    expect_irq(1'b0, "raised again before completion");

    write(Cc0Addr, 32'd1);
    settle();
    expect_irq(1'b1, "completed with the source still high");

    // Priority must exceed the threshold
    write(Threshold0Addr, 32'd1);
    settle();
    expect_irq(1'b0, "threshold equal to priority");
    write(Threshold0Addr, 32'd0);
    settle();
    expect_irq(1'b1, "threshold lowered");

    write(Ie0Addr, 32'b00);
    settle();
    expect_irq(1'b0, "disabled");

    $display("[PASS] rv_plic smoke test");
    $finish;
  end

  initial begin
    #100us;
    $fatal(1, "timed out");
  end

endmodule
