#!/bin/bash
# Downloads the prebuilt tools (Verilator) the tests build with, from the
# black-parrot-tools GitHub release.
#
#   ci/deps.sh <platform> [dir]
#
# Unpacks into <dir> (default: work/tools); point BP_TOOLS_INSTALL_DIR there.
# TOOLS_TAG picks a release; the default is the latest.
set -euo pipefail

platform=$1
top=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
dir=${2:-$top/work/tools}
asset=tools-$platform.tar.gz

if [ -n "${TOOLS_TAG:-}" ]; then
    url=https://github.com/black-parrot/black-parrot-tools/releases/download/$TOOLS_TAG/$asset
else
    url=https://github.com/black-parrot/black-parrot-tools/releases/latest/download/$asset
fi
echo "fetching $url"
rm -rf "$dir"
mkdir -p "$dir"
curl -fsSL --retry 3 "$url" | tar -C "$dir" -xz
echo "Use it with: export BP_TOOLS_INSTALL_DIR=$dir"
