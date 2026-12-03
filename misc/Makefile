# Ben's quick build for the double permutation network testbench.
# Dec 3 reorganization: files now live in components/ and testbenches/; run from the repo root:
#   make -f misc/Makefile
# The testbench is the fixed copy: the original (testbenches/vhdl/team/) has a Verilog
# @(posedge clk) line that GHDL can't compile; the copy keeps the same entity and checks.
ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
C    := $(ROOT)/components

VHDL_FILES = $(C)/key_generation/trng_sim_model.vhd $(C)/address_permutation/switch.vhd \
             $(C)/common/n_bit_register.vhd $(C)/common/mux2to1_nbit.vhd \
             $(C)/address_permutation/permutation_network.vhd $(C)/address_permutation/double_permutation_network.vhd \
             $(ROOT)/testbenches/vhdl/team_copies/tb_double_permutation_network_fixed.vhd
TB_TOP = tb_double_permutation_network

all: compile run view

compile:
	ghdl -a --std=08 $(VHDL_FILES)
	ghdl -e --std=08 $(TB_TOP)

run:
	ghdl -r --std=08 $(TB_TOP) --wave=dump.ghw --stop-time=10us

view:
	gtkwave dump.ghw &
