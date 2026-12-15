// Nonsynthesizable model of the register interface of a Xilinx AXI UART Lite,
// as bsg_axil_uart_bridge uses it, for testbenches. No serial line: the
// testbench pushes received bytes with push_rx(b) and finds transmitted bytes
// in tx_log.
//
//   base+0x0 RX    read: pops the next received byte (0 and counted in
//                  rx_underflows if there is none)
//   base+0x4 TX    write: logs wdata[7:0] in tx_log
//   base+0x8 STAT  read: bit 0 RX valid, bit 2 TX empty (always), bit 3 TX
//                  full (never)
//   base+0xC CTRL  write: ignored
//
// Any other access is logged in bad_log. With random_delay_p, ready and valid
// wait a random number of cycles.
module bsg_nonsynth_uartlite
 #(parameter addr_width_p = 32
   , parameter data_width_p = 32
   , parameter base_addr_p = 0
   , parameter random_delay_p = 1
   , localparam strb_width_lp = data_width_p/8
   )
  (input                               clk_i
   , input                             reset_i

   , input [addr_width_p-1:0]          awaddr_i
   , input [2:0]                       awprot_i
   , input                             awvalid_i
   , output logic                      awready_o

   , input [data_width_p-1:0]          wdata_i
   , input [strb_width_lp-1:0]         wstrb_i
   , input                             wvalid_i
   , output logic                      wready_o

   , output logic [1:0]                bresp_o
   , output logic                      bvalid_o
   , input                             bready_i

   , input [addr_width_p-1:0]          araddr_i
   , input [2:0]                       arprot_i
   , input                             arvalid_i
   , output logic                      arready_o

   , output logic [data_width_p-1:0]   rdata_o
   , output logic [1:0]                rresp_o
   , output logic                      rvalid_o
   , input                             rready_i
   );

  localparam rx_addr_lp   = addr_width_p'(base_addr_p + 'h0);
  localparam tx_addr_lp   = addr_width_p'(base_addr_p + 'h4);
  localparam stat_addr_lp = addr_width_p'(base_addr_p + 'h8);
  localparam ctrl_addr_lp = addr_width_p'(base_addr_p + 'hc);

  logic [7:0] rx_q [$];
  logic [7:0] tx_log [$];
  string      bad_log [$];
  int         rx_underflows = 0, stat_reads = 0, rx_reads = 0;

  logic [addr_width_p-1:0]  aw_q [$];
  logic [data_width_p-1:0]  w_data_q [$];
  logic [strb_width_lp-1:0] w_strb_q [$];
  logic [addr_width_p-1:0]  ar_q [$];

  function automatic bit go();
    return (random_delay_p == 0) || ($urandom_range(3) != 0);
  endfunction

  task automatic push_rx(input logic [7:0] b);
    rx_q.push_back(b);
  endtask

  assign bresp_o = 2'b00;
  assign rresp_o = 2'b00;

  always @(posedge clk_i) begin
    if (reset_i) begin
      awready_o <= 1'b0;
      wready_o  <= 1'b0;
      arready_o <= 1'b0;
      bvalid_o  <= 1'b0;
      rvalid_o  <= 1'b0;
    end else begin
      if (awvalid_i & awready_o) aw_q.push_back(awaddr_i);
      if (wvalid_i & wready_o) begin
        w_data_q.push_back(wdata_i);
        w_strb_q.push_back(wstrb_i);
      end
      if (arvalid_i & arready_o) ar_q.push_back(araddr_i);

      if (bvalid_o & bready_i) bvalid_o <= 1'b0;
      if ((~bvalid_o | bready_i) && aw_q.size() != 0 && w_data_q.size() != 0 && go()) begin
        automatic logic [addr_width_p-1:0]  a = aw_q.pop_front();
        automatic logic [data_width_p-1:0]  d = w_data_q.pop_front();
        automatic logic [strb_width_lp-1:0] s = w_strb_q.pop_front();
        if (a == tx_addr_lp && s[0]) tx_log.push_back(d[7:0]);
        else if (a != ctrl_addr_lp) bad_log.push_back($sformatf("write of %h (strobes %b) to %h", d, s, a));
        if (a == tx_addr_lp && d[data_width_p-1:8] != '0)
          bad_log.push_back($sformatf("write of %h to TX has bits above the byte", d));
        bvalid_o <= 1'b1;
      end

      if (rvalid_o & rready_i) rvalid_o <= 1'b0;
      if ((~rvalid_o | rready_i) && ar_q.size() != 0 && go()) begin
        automatic logic [addr_width_p-1:0] a = ar_q.pop_front();
        rdata_o <= '0;
        if (a == stat_addr_lp) begin
          rdata_o <= data_width_p'({rx_q.size() != 0}) | data_width_p'(1 << 2);
          stat_reads++;
        end else if (a == rx_addr_lp) begin
          rx_reads++;
          if (rx_q.size() != 0) rdata_o <= data_width_p'(rx_q.pop_front());
          else rx_underflows++;
        end else
          bad_log.push_back($sformatf("read of %h", a));
        rvalid_o <= 1'b1;
      end

      awready_o <= (aw_q.size() < 2) && go();
      wready_o  <= (w_data_q.size() < 2) && go();
      arready_o <= (ar_q.size() < 2) && go();
    end
  end

endmodule
