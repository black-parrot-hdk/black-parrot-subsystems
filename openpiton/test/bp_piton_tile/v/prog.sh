#!/bin/bash
# Regenerates prog.svh from prog.S: assembles it (.boot at the tile's boot
# PC, the rest at the DRAM base) and writes each part's 32-bit words as a
# SystemVerilog array, with getval's address.
#   prog.sh [toolchain prefix, default riscv64-unknown-elf-]
set -e
cd "$(dirname "$0")"
p=${1:-riscv64-unknown-elf-}
t=$(mktemp -d)
trap 'rm -rf $t' EXIT
${p}gcc -march=rv64ia_zicsr -mabi=lp64 -nostdlib -nostartfiles \
  -Wl,-Ttext=0x80000000 -Wl,--section-start=.boot=0x10000 -o $t/prog.elf prog.S
array() {
  ${p}objcopy -O binary -j $2 $t/prog.elf $t/$1.bin
  local words n
  words=$(od -An -v -tx4 -w4 $t/$1.bin | tr -d ' ')
  n=$(echo "$words" | wc -l)
  echo "localparam $1_words_lp = $n;"
  echo "localparam logic [31:0] $1_lp [$1_words_lp] = '{"
  echo "$words" | sed 's/^/  32'"'"'h/; $!s/$/,/'
  echo "};"
}
{
  echo "// Generated from prog.S by prog.sh: don't edit"
  array boot .boot
  array prog .text
  echo "localparam logic [39:0] getval_addr_lp = 40'h$(${p}nm $t/prog.elf | awk '$3 == "getval" { print $1 }' | sed 's/^0*//');"
} > prog.svh
