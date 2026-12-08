// Nonsynthesizable Wishbone B4 classic-cycle RAM for testbenches.
//
// els_p bytes at byte address base_addr_p. Each request (cyc & stb) is
// acknowledged after a random 0-3 extra cycles with registered feedback;
// reads return the addressed word with the ack, writes update the lanes sel_i
// selects. cti/bte are ignored: a slave without burst support treats every
// beat as a classic cycle, which the spec allows. Memory starts as
// init_byte(offset), which a testbench can call hierarchically for its model.
// Fails the simulation if the master changes or drops a request before its
// ack, raises stb without cyc, or addresses outside the RAM.
module wb_ram
 #(parameter data_width_p = 64
   , parameter adr_width_p = 37
   , parameter base_addr_p = 0
   , parameter els_p = 4096
   , localparam sel_width_lp = data_width_p/8
   , localparam lg_sel_width_lp = $clog2(sel_width_lp)
   )
  (input                             clk_i
   , input                           reset_i

   , input [adr_width_p-1:0]         adr_i
   , input [data_width_p-1:0]        dat_i
   , input                           cyc_i
   , input                           stb_i
   , input [sel_width_lp-1:0]        sel_i
   , input                           we_i

   , output logic [data_width_p-1:0] dat_o
   , output logic                    ack_o
   );

  function automatic logic [7:0] init_byte(int unsigned offset);
    return 8'((offset * 37) ^ (offset >> 8) ^ 8'h5a);
  endfunction

  logic [7:0] mem [els_p];
  initial for (int i = 0; i < els_p; i++) mem[i] = init_byte(i);

  typedef struct packed {
    logic [adr_width_p-1:0]  adr;
    logic [data_width_p-1:0] dat;
    logic [sel_width_lp-1:0] sel;
    logic                    we;
  } req_s;

  req_s req_li;
  assign req_li = '{adr: adr_i, dat: dat_i, sel: sel_i, we: we_i};
  req_s req_r;
  logic busy_r;
  int wait_r;

  always @(posedge clk_i)
    if (reset_i) begin
      ack_o  <= 1'b0;
      busy_r <= 1'b0;
    end else begin
      ack_o <= 1'b0;
      if (stb_i & ~cyc_i)
        $fatal(1, "wb_ram: stb without cyc");
      if (busy_r & ~(cyc_i & stb_i))
        $fatal(1, "wb_ram: master dropped request %p before its ack", req_r);
      if (busy_r && req_li !== req_r)
        $fatal(1, "wb_ram: master changed request %p to %p before its ack", req_r, req_li);

      if (cyc_i & stb_i & ~ack_o) begin
        automatic int wait_n = busy_r ? wait_r : $urandom_range(3);
        if (wait_n == 0) begin
          automatic longint unsigned addr = longint'(adr_i) << lg_sel_width_lp;
          automatic int unsigned offset = 32'(addr - 64'(base_addr_p));
          if (addr < 64'(base_addr_p) || addr >= 64'(base_addr_p) + els_p)
            $fatal(1, "wb_ram: address %h outside the RAM", addr);
          for (int i = 0; i < sel_width_lp; i++) begin
            dat_o[8*i+:8] <= mem[offset+i];
            if (we_i & sel_i[i]) mem[offset+i] <= dat_i[8*i+:8];
          end
          ack_o  <= 1'b1;
          busy_r <= 1'b0;
        end else begin
          wait_r <= wait_n - 1;
          req_r  <= req_li;
          busy_r <= 1'b1;
        end
      end
    end

endmodule
