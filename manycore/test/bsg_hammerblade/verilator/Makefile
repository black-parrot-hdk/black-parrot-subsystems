# Built for HammerBlade: BlackParrot with its configurations
BP_COMMON_PKG = $(BP_MANYCORE_DIR)/v/bp_common_hammerblade_pkg.sv
ELAB_TOP := bsg_hammerblade
VV_ELAB_OPTS += -Gbp_params_p=2 -Gbsg_manycore_network_cfg_p=2
VV_ELAB_OPTS += -Gnum_pods_x_p=1 -Gnum_pods_y_p=1 -Gnum_tiles_x_p=16 -Gnum_tiles_y_p=8
VV_ELAB_OPTS += -Gx_cord_width_p=7 -Gy_cord_width_p=7 -Gpod_x_cord_width_p=3 -Gpod_y_cord_width_p=4
VV_ELAB_OPTS += -Gaddr_width_p=28 -Gdata_width_p=32 -Gscratchpad_els_p=1024
VV_ELAB_OPTS += -Gruche_factor_X_p=3 -Gbarrier_ruche_factor_X_p=3 -Gnum_subarray_x_p=1 -Gnum_subarray_y_p=1
VV_ELAB_OPTS += -Gdmem_size_p=1024 -Gmc_icache_entries_p=1024 -Gmc_icache_tag_width_p=12 -Gmc_icache_block_size_in_words_p=4
VV_ELAB_OPTS += -Gvcache_addr_width_p=29 -Gvcache_data_width_p=32 -Gvcache_ways_p=4 -Gvcache_sets_p=64
VV_ELAB_OPTS += -Gvcache_block_size_in_words_p=8 -Gvcache_size_p=2048 -Gvcache_dma_data_width_p=32 -Gvcache_word_tracking_p=1
VV_ELAB_OPTS += -Gipoly_hashing_p=1 -Gwh_ruche_factor_p=2 -Gwh_cid_width_p=2 -Gwh_flit_width_p=32 -Gwh_cord_width_p=7 -Gwh_len_width_p=4
VV_ELAB_OPTS += -Greset_depth_p=3 -Grev_use_credits_p=1

TOP ?= $(shell git rev-parse --show-toplevel)
include $(TOP)/Makefile.common
include $(TOP)/Makefile.env
include $(BP_MK_DIR)/Makefile.test
