#!/bin/sh
# Run boot service tests that need no root, loop devices, or QEMU.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
status=0
for test in test-boot-repair.sh test-boot-ok.sh; do
    echo "== $test"
    sh "$test_dir/$test" || status=1
done
[ "$status" -eq 0 ] || { echo "tests/boot: failed"; exit 1; }
echo "tests/boot: ok"
