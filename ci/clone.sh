#!/bin/bash
# Clones the repos the BlackParrot-dependent smoke tests build against, at
# their current master, into work/ (where Makefile.env looks by default).
#
#   ci/clone.sh [black-parrot] [bsg_manycore]   (default: both)
#
# They aren't submodules, so projects that include this repo next to their own
# black-parrot (zynq-parrot) don't get a second copy. To test against a local
# checkout instead, point BLACKPARROT_DIR / BSG_MANYCORE_DIR at it.
set -euo pipefail

top=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
work=$top/work

clone() {  # <url> <dir> [submodule...]
    local url=$1 dir=$2
    shift 2
    rm -rf "$dir"
    git clone -q --depth 1 "$url" "$dir"
    if [ $# -gt 0 ]; then
        git -C "$dir" submodule -q update --init --depth 1 -- "$@"
    fi
    echo "$(basename "$dir"): $(git -C "$dir" log -1 --format='%h (%cs) %s')"
}

repos=("$@")
[ $# -gt 0 ] || repos=(black-parrot bsg_manycore)
for r in "${repos[@]}"; do
    case $r in
        black-parrot)
            clone https://github.com/black-parrot/black-parrot "$work/black-parrot" \
                external/basejump_stl external/HardFloat ;;
        bsg_manycore)
            clone https://github.com/bespoke-silicon-group/bsg_manycore "$work/bsg_manycore" ;;
        *)
            echo "unknown repo $r" >&2
            exit 1 ;;
    esac
done
