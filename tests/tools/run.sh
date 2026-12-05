#!/bin/sh
# Run host-side tool tests.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
status=0
for test in test-jobs.sh test-mkuki.sh test-build.sh test-post-build.sh \
    test-artifacts.sh test-reproducible.sh test-qemu-tools.sh; do
    echo "== $test"
    sh "$test_dir/$test" || status=1
done
[ "$status" -eq 0 ] || { echo "tests/tools: failed"; exit 1; }
echo "tests/tools: ok"
