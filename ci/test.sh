#!/bin/bash
# Builds and runs one Verilator test.
#
#   ci/test.sh <test dir>      e.g. ci/test.sh axi/test/bsg_axil_demux
#
# The test passes when its simulation exits 0; the log is left in
# results/ci/<test name>.log. The ethernet test needs `make gen` first.
set -uo pipefail

test=$1
top=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
log=$top/results/ci/$(basename "$test").log
mkdir -p "$(dirname "$log")"

make -C "$top/$test/verilator" build > "$log" 2>&1 \
    && make -C "$top/$test/verilator" run >> "$log" 2>&1
rc=$?
tail -n 20 "$log"
if [ $rc -eq 0 ]; then
    echo "PASS $test"
else
    echo "FAIL $test (exit $rc; full log: $log)"
fi
exit $rc
