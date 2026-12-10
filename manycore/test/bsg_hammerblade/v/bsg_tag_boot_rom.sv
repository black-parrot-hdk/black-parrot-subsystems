// The bsg_tag trace bsg_nonsynth_manycore_tag_master replays to reset a 1x1
// pod array: bsg_manycore's testbenches/py/pod_trace_gen.py 1 1, through
// basejump_stl's bsg_mem/bsg_ascii_to_rom.py. Each entry is
// {opcode, masters, client, data_not_reset, length, payload}, or
// {opcode, count} for a wait.
`include "bsg_defines.sv"

module bsg_tag_boot_rom
 #(`BSG_INV_PARAM(width_p), `BSG_INV_PARAM(addr_width_p))
  (input [addr_width_p-1:0]  addr_i
   , output logic [width_p-1:0] data_o
   );

  always_comb
    case (addr_i)
       0: data_o = width_p'(9'b0001_1_0_0_0_0); // reset the tag master
       1: data_o = width_p'(9'b0110_10000);     // wait 16
       2: data_o = width_p'(9'b0101_00000);
       3: data_o = width_p'(9'b0001_1_0_0_1_1); // reset the pod's client
       4: data_o = width_p'(9'b0001_1_0_1_1_1); // pod reset = 1
       5: data_o = width_p'(9'b0001_1_0_1_1_0); // pod reset = 0
       6: data_o = width_p'(9'b0110_10000);     // wait 4 x 16
       7: data_o = width_p'(9'b0101_00000);
       8: data_o = width_p'(9'b0110_10000);
       9: data_o = width_p'(9'b0101_00000);
      10: data_o = width_p'(9'b0110_10000);
      11: data_o = width_p'(9'b0101_00000);
      12: data_o = width_p'(9'b0110_10000);
      13: data_o = width_p'(9'b0101_00000);
      14: data_o = width_p'(9'b0011_0_0_0_0_0); // done
      default: data_o = 'X;
    endcase

endmodule

`BSG_ABSTRACT_MODULE(bsg_tag_boot_rom)
