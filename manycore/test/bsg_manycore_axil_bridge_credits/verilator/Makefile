# bsg_manycore_axil_bridge/v/testbench.sv, with the bridge on a credit-based
# router port with one credit (the hardest case for the credit count)
VV_BUILD_OPTS += -Gcredits_p=1

TOP ?= $(shell git rev-parse --show-toplevel)
include $(TOP)/Makefile.common
include $(TOP)/Makefile.env
include $(BP_MK_DIR)/Makefile.test
