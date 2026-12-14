#!/bin/bash
# Runs every smoke test: each <area>/test/<name>/ with a verilator/Makefile,
# except those listed in ci/known-failing.txt.
#
#   ci/tests.sh [--list]
#
# Run `make checkout && make gen` first (some tests simulate generated RTL).
# --list only prints the tests. Every test runs; the script fails at the end if
# any failed, and logs are left in results/ci/<name>.log.
set -uo pipefail

top=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
cd "$top" || exit 1

skip=$(sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e '/^$/d' ci/known-failing.txt)
tests=$(find . \( -path ./import -o -path ./work \) -prune -o -path '*/test/*/verilator/Makefile' -print \
          | sed -e 's|^\./||' -e 's|/verilator/Makefile$||' | sort \
          | grep -v -x -F "${skip:-/}")

if [ "${1:-}" = --list ]; then
    echo "$tests"
    exit 0
fi

failed=
for t in $tests; do
    ci/test.sh "$t" | tail -n 1 || failed="$failed $t"
done
for t in $skip; do echo "SKIP $t (ci/known-failing.txt)"; done

if [ -n "$failed" ]; then
    echo "failed:$failed"
    exit 1
fi
