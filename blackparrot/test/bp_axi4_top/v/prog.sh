#!/bin/bash
# Regenerates prog.svh from prog.S: assembles it for the DRAM base and
# writes its 32-bit words as a SystemVerilog array.
#   prog.sh [toolchain prefix, default riscv64-unknown-elf-]
set -e
cd "$(dirname "$0")"
p=${1:-riscv64-unknown-elf-}
t=$(mktemp -d)
trap 'rm -rf $t' EXIT
${p}gcc -march=rv64i -mabi=lp64 -nostdlib -nostartfiles -Wl,-Ttext=0x80000000 -o $t/prog.elf prog.S
${p}objcopy -O binary $t/prog.elf $t/prog.bin
words=$(od -An -v -tx4 -w4 $t/prog.bin | tr -d ' ')
n=$(echo "$words" | wc -l)
{
  echo "// Generated from prog.S by prog.sh: don't edit"
  echo "localparam prog_words_lp = $n;"
  echo "localparam logic [31:0] prog_lp [prog_words_lp] = '{"
  echo "$words" | sed 's/^/  32'"'"'h/; $!s/$/,/'
  echo "};"
} > prog.svh
