ELAB_TOP := bp_axi_top
VV_ELAB_OPTS += -Gm_axil_addr_width_p=32 -Gm_axil_data_width_p=32
VV_ELAB_OPTS += -Gs_axil_addr_width_p=32 -Gs_axil_data_width_p=32
VV_ELAB_OPTS += -Gaxi_addr_width_p=32 -Gaxi_data_width_p=128 -Gaxi_id_width_p=6

TOP ?= $(shell git rev-parse --show-toplevel)
include $(TOP)/Makefile.common
include $(TOP)/Makefile.env
include $(BP_MK_DIR)/Makefile.test
