#!/bin/sh
# Run updater tests that need no root, loop devices, or QEMU.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
test_tmp="${TMPDIR:-/tmp}/keel-update-tests.$$"
bin="${test_tmp}/keel-update"

mkdir -p "$test_tmp"
trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM

${CC:-cc} -std=c99 -Wall -Wextra -Werror \
    -I "$repo_dir/src/lib" -o "$bin" \
    "$repo_dir/src/update/main.c" \
    "$repo_dir/src/update/merge.c" \
    "$repo_dir/src/lib/keel/proc.c" \
    "$repo_dir/src/lib/keel/fs.c"

KEEL_UPDATE_BIN="$bin" sh "$test_dir/test-stage.sh"
KEEL_UPDATE_BIN="$bin" sh "$test_dir/test-etc-merge.sh"
echo "tests/update: ok"
