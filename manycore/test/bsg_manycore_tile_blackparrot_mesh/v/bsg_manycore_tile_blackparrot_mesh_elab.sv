// Elaboration top for bsg_manycore_tile_blackparrot_mesh. Verilator's -G
// cannot set an unpacked-array parameter such as rev_fifo_els_p, so the
// parameters are set here instead: a HammerBlade pod's widths and BlackParrot
// configuration, with the router P ports using response credits as
// bsg_hammerblade does.

`include "bp_common_defines.svh"
`include "bsg_manycore_defines.svh"

module bsg_manycore_tile_blackparrot_mesh_elab
 import bp_common_pkg::*;
 import bsg_manycore_pkg::*;
 import bsg_noc_pkg::*;
 #(parameter x_cord_width_p = 7
   , parameter y_cord_width_p = 7
   , parameter addr_width_p = 28
   , parameter data_width_p = 32
   , localparam link_sif_width_lp = `bsg_manycore_link_sif_width(addr_width_p, data_width_p, x_cord_width_p, y_cord_width_p)
   )
  (input                                         clk_i
   , input                                       rt_clk_i
   , input                                       reset_i

   , input [3:0][x_cord_width_p-1:0]             global_x_i
   , input [0:0][y_cord_width_p-1:0]             global_y_i

   , input [E:W][0:0][link_sif_width_lp-1:0]     hor_link_sif_i
   , output [E:W][0:0][link_sif_width_lp-1:0]    hor_link_sif_o

   , input [S:N][3:0][link_sif_width_lp-1:0]     ver_link_sif_i
   , output [S:N][3:0][link_sif_width_lp-1:0]    ver_link_sif_o
   );

  bsg_manycore_tile_blackparrot_mesh
   #(.bp_params_p(e_bp_unicore_hammerblade_cfg)
     ,.x_cord_width_p(x_cord_width_p)
     ,.y_cord_width_p(y_cord_width_p)
     ,.pod_x_cord_width_p(3)
     ,.pod_y_cord_width_p(4)
     ,.data_width_p(data_width_p)
     ,.addr_width_p(addr_width_p)
     ,.icache_block_size_in_words_p(4)
     ,.vcache_block_size_in_words_p(8)
     ,.vcache_size_p(2048)
     ,.vcache_sets_p(64)
     ,.num_tiles_x_p(16)
     ,.num_tiles_y_p(8)
     ,.ipoly_hashing_p(0)
     ,.scratchpad_els_p(1024)
     ,.rev_use_credits_p(5'b00001)
     ,.rev_fifo_els_p('{2,2,2,2,3})
     )
   dut
    (.*);

endmodule
