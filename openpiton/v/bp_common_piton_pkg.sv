/*
 * bp_common_piton_pkg.sv
 *
 * BlackParrot's bp_common_pkg for OpenPiton (ParrotPiton): list this file
 * INSTEAD of bp_common/src/include/bp_common_pkg.sv. It is BlackParrot's
 * package with the configuration list (bp_common_aviary_pkgdef.svh) replaced
 * by the configurations below, which add e_bp_unicore_parrotpiton_cfg, the
 * one bp_piton_tile and bp_pce are built for.
 *
 * From the OpenPiton BYOC integration (jbalkind/openpiton, branch bp-u200,
 * piton/design/chip/tile/blackparrot/rtl/bp_common_piton_pkg.sv), updated to
 * the current bp_common_pkg. Keep the includes in step with
 * bp_common_pkg.sv.
 *
 * The L1 geometry must match the OpenPiton L1.5 (CVA6's OpenPiton config,
 * config/target/cv64a6_openpiton, is the reference):
 *   - I$ blocks and fills are 256 bits: an L1.5 instruction fill returns 32 B
 *   - D$ blocks and fills are 128 bits: the L1.5 returns a whole 16 B line
 *   - each way is at most 4 KB (128 x 32 B, 256 x 16 B), as BlackParrot's
 *     virtually indexed L1s need
 * The L1.5 performs LR/SC and AMOs, so those are l2_features here (the
 * instruction decoder accepts them if the D$ or the "L2" supports them); the
 * L2 itself isn't enabled.
 */

  `include "bp_common_defines.svh"

package bp_common_pkg;

  `include "bp_common_accelerator_pkgdef.svh"
  `include "bp_common_addr_pkgdef.svh"
  `include "bp_common_aviary_cfg_pkgdef.svh"

  localparam bp_proc_param_s bp_unicore_cfg_p = bp_default_cfg_p;

  localparam bp_proc_param_s bp_unicore_parrotpiton_override_p =
    '{cc_x_dim              : 16 // Maximum number of BlackParrot cores, increase if more are needed
      ,cc_y_dim             : 1
      ,ic_y_dim             : 0
      ,icache_features      : (1 << e_cfg_enabled) | (1 << e_cfg_coherent)
      ,icache_sets          : 128
      ,icache_assoc         : 4
      ,icache_block_width   : 256
      ,icache_fill_width    : 256
      ,dcache_features      : (1 << e_cfg_enabled) | (1 << e_cfg_coherent)
      ,dcache_sets          : 256
      ,dcache_assoc         : 2
      ,dcache_block_width   : 128
      ,dcache_fill_width    : 128
      // Actually L1.5 features
      ,l2_features          : (1 << e_cfg_lr_sc)
                              | (1 << e_cfg_amo_swap)
                              | (1 << e_cfg_amo_fetch_logic)
                              | (1 << e_cfg_amo_fetch_arithmetic)
      ,default : "inv"
      };
  `bp_aviary_derive_cfg(bp_unicore_parrotpiton_cfg_p
                        ,bp_unicore_parrotpiton_override_p
                        ,bp_unicore_cfg_p
                        );

  /* verilator lint_off WIDTH */
  parameter bp_proc_param_s [max_cfgs-1:0] all_cfgs_gp =
  {
    bp_unicore_parrotpiton_cfg_p
    ,bp_unicore_cfg_p

    // A custom BP configuration generated from Makefile
    ,bp_custom_cfg_p
    // The default BP
    ,bp_default_cfg_p
  };
  /* verilator lint_on WIDTH */

  // This enum MUST be kept up to date with the parameter array above
  typedef enum bit [lg_max_cfgs-1:0]
  {
    e_bp_unicore_parrotpiton_cfg                    = 3
    ,e_bp_unicore_cfg                               = 2

    // A custom BP configuration generated from `defines
    ,e_bp_custom_cfg                                = 1
    // The default BP
    ,e_bp_default_cfg                               = 0
  } bp_params_e;

  `include "bp_common_bedrock_pkgdef.svh"
  `include "bp_common_cache_pkgdef.svh"
  `include "bp_common_cache_engine_pkgdef.svh"
  `include "bp_common_cfg_bus_pkgdef.svh"
  `include "bp_common_clint_pkgdef.svh"
  `include "bp_common_core_pkgdef.svh"
  `include "bp_common_host_pkgdef.svh"
  `include "bp_common_rv64_pkgdef.svh"

endpackage
