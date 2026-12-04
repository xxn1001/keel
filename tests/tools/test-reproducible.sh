#!/bin/sh
# Rebuild the staged payload artifacts twice and compare their bytes.
# Writes only under a temp directory; out/ is treated as read-only input.
# Requires a completed build in out/; skips otherwise.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
images="$repo_dir/out/images"
test_tmp="${TMPDIR:-/tmp}/keel-test-reproducible.$$"
stage="$test_tmp/payload"

if [ ! -d "$repo_dir/out/target" ] || [ ! -f "$images/bzImage" ]; then
    echo "test-reproducible: no build in out/, skipped"
    exit 0
fi

trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM
mkdir -p "$stage"

hash() {
    sha256sum "$1" | cut -d' ' -f1
}

fail() {
    echo "test-reproducible: $*" >&2
    exit 1
}

KEEL_PAYLOAD_DIR="$stage" "$repo_dir/tools/mkinitrd.sh" >/dev/null
[ -f "$stage/initrd.cpio" ] || \
    fail "mkinitrd.sh did not write initrd.cpio to KEEL_PAYLOAD_DIR"
first=$(hash "$stage/initrd.cpio")
KEEL_PAYLOAD_DIR="$stage" "$repo_dir/tools/mkinitrd.sh" >/dev/null
second=$(hash "$stage/initrd.cpio")
[ "$first" = "$second" ] || \
    fail "initrd.cpio is not reproducible: $first != $second"

if [ -f "$images/keel-install" ]; then
    KEEL_PAYLOAD_DIR="$stage" "$repo_dir/tools/mkrecovery.sh" >/dev/null
    [ -f "$stage/recovery.erofs" ] || \
        fail "mkrecovery.sh did not write recovery.erofs to KEEL_PAYLOAD_DIR"
    [ -f "$stage/recovery.cpio" ] || \
        fail "mkrecovery.sh did not write recovery.cpio to KEEL_PAYLOAD_DIR"
    first=$(hash "$stage/recovery.erofs")
    second=$(hash "$stage/recovery.cpio")
    KEEL_PAYLOAD_DIR="$stage" "$repo_dir/tools/mkrecovery.sh" >/dev/null
    [ "$first" = "$(hash "$stage/recovery.erofs")" ] || \
        fail "recovery.erofs is not reproducible"
    [ "$second" = "$(hash "$stage/recovery.cpio")" ] || \
        fail "recovery.cpio is not reproducible"
fi

if [ -f "$stage/initrd.cpio" ]; then
    KEEL_PAYLOAD_DIR="$stage" "$repo_dir/tools/mkuki.sh" \
        --root /dev/system/root_a --output "$test_tmp/a1.efi" >/dev/null
    KEEL_PAYLOAD_DIR="$stage" "$repo_dir/tools/mkuki.sh" \
        --root /dev/system/root_a --output "$test_tmp/a2.efi" >/dev/null
    [ "$(hash "$test_tmp/a1.efi")" = "$(hash "$test_tmp/a2.efi")" ] || \
        fail "keel-a.efi is not reproducible"
fi

echo "test-reproducible: ok"
