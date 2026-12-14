# Built for HammerBlade: BlackParrot with its configurations
BP_COMMON_PKG = $(BP_MANYCORE_DIR)/v/bp_common_hammerblade_pkg.sv
ELAB_TOP := bsg_manycore_tile_blackparrot_mesh
VV_ELAB_OPTS += -Gbp_params_p=2 -Gx_cord_width_p=7 -Gy_cord_width_p=7 -Gpod_x_cord_width_p=3 -Gpod_y_cord_width_p=4
VV_ELAB_OPTS += -Gdata_width_p=32 -Gaddr_width_p=28 -Gicache_block_size_in_words_p=4
VV_ELAB_OPTS += -Gvcache_block_size_in_words_p=8 -Gvcache_size_p=2048 -Gvcache_sets_p=64
VV_ELAB_OPTS += -Gnum_tiles_x_p=16 -Gnum_tiles_y_p=8 -Gipoly_hashing_p=0 -Gscratchpad_els_p=1024
VV_ELAB_OPTS += -Grev_use_credits_p=1

TOP ?= $(shell git rev-parse --show-toplevel)
include $(TOP)/Makefile.common
include $(TOP)/Makefile.env
include $(BP_MK_DIR)/Makefile.test
