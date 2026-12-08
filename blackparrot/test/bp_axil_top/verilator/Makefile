ELAB_TOP := bp_axil_top
VV_ELAB_OPTS += -Gaxil_addr_width_p=32 -Gaxil_data_width_p=64

TOP ?= $(shell git rev-parse --show-toplevel)
include $(TOP)/Makefile.common
include $(TOP)/Makefile.env
include $(BP_MK_DIR)/Makefile.test
