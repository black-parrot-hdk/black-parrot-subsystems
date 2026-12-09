#!/bin/bash
# Runs every smoke test: each <area>/test/<name>/ with a verilator/Makefile.
#
#   ci/tests.sh [--list]
#
# Run `make checkout && make gen` first (some tests simulate generated RTL).
# --list only prints the tests. Every test runs; the script fails at the end if
# any failed, and logs are left in results/ci/<name>.log.
#
# Tests in ci/known-failing.txt run too, but their failure is expected (XFAIL)
# and doesn't fail the script. One that passes (XPASS) does, so the list is
# trimmed as soon as whatever broke the test is fixed.
set -uo pipefail

top=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
cd "$top" || exit 1

known=$(sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e '/^$/d' ci/known-failing.txt)
tests=$(find . \( -path ./import -o -path ./work \) -prune -o -path '*/test/*/verilator/Makefile' -print \
          | sed -e 's|^\./||' -e 's|/verilator/Makefile$||' | sort)

if [ "${1:-}" = --list ]; then
    echo "$tests"
    exit 0
fi

for k in $known; do
    printf '%s\n' "$tests" | grep -q -x -F "$k" \
        || { echo "ci/known-failing.txt lists $k, which is not a test"; exit 1; }
done

failed=
for t in $tests; do
    if printf '%s\n' "$known" | grep -q -x -F "$t"; then
        if ci/test.sh "$t" > /dev/null; then
            echo "XPASS $t (passes now: remove it from ci/known-failing.txt)"
            failed="$failed $t"
        else
            echo "XFAIL $t (ci/known-failing.txt)"
        fi
    else
        ci/test.sh "$t" | tail -n 1 || failed="$failed $t"
    fi
done

if [ -n "$failed" ]; then
    echo "failed:$failed"
    exit 1
fi
