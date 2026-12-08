ELAB_TOP := bp_piton_tile
# Built for OpenPiton: BlackParrot with its configurations
BP_COMMON_PKG = $(BP_OPENPITON_DIR)/v/bp_common_piton_pkg.sv

TOP ?= $(shell git rev-parse --show-toplevel)
include $(TOP)/Makefile.common
include $(TOP)/Makefile.env
include $(BP_MK_DIR)/Makefile.test
