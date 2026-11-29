#!/bin/sh
# Build the post-image artifacts twice and compare their bytes.
# Requires a completed build in out/; skips otherwise.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
images="$repo_dir/out/images"
test_tmp="${TMPDIR:-/tmp}/keel-test-reproducible.$$"
mkdir -p "$test_tmp"

if [ ! -d "$repo_dir/out/target" ] || [ ! -f "$images/bzImage" ]; then
    echo "test-reproducible: no build in out/, skipped"
    exit 0
fi

backup=
restore() {
    for name in $backup; do
        [ -f "$test_tmp/orig-$name" ] || continue
        cp "$test_tmp/orig-$name" "$images/$name"
    done
    rm -rf "$test_tmp"
}
trap restore EXIT HUP INT TERM

save() {
    name=$1
    [ -f "$images/$name" ] || return 0
    cp "$images/$name" "$test_tmp/orig-$name"
    backup="$backup $name"
}

hash() {
    sha256sum "$1" | cut -d' ' -f1
}

fail() {
    echo "test-reproducible: $*" >&2
    exit 1
}

save initrd.cpio
save recovery.erofs
save recovery.cpio

"$repo_dir/tools/mkinitrd.sh" >/dev/null
first=$(hash "$images/initrd.cpio")
"$repo_dir/tools/mkinitrd.sh" >/dev/null
second=$(hash "$images/initrd.cpio")
[ "$first" = "$second" ] || \
    fail "initrd.cpio is not reproducible: $first != $second"

if [ -x "$images/keel-install" ]; then
    "$repo_dir/tools/mkrecovery.sh" >/dev/null
    first=$(hash "$images/recovery.erofs")
    second=$(hash "$images/recovery.cpio")
    "$repo_dir/tools/mkrecovery.sh" >/dev/null
    [ "$first" = "$(hash "$images/recovery.erofs")" ] || \
        fail "recovery.erofs is not reproducible"
    [ "$second" = "$(hash "$images/recovery.cpio")" ] || \
        fail "recovery.cpio is not reproducible"
fi

if [ -f "$images/initrd.cpio" ]; then
    "$repo_dir/tools/mkuki.sh" --root /dev/system/root_a \
        --output "$test_tmp/a1.efi" >/dev/null
    "$repo_dir/tools/mkuki.sh" --root /dev/system/root_a \
        --output "$test_tmp/a2.efi" >/dev/null
    [ "$(hash "$test_tmp/a1.efi")" = "$(hash "$test_tmp/a2.efi")" ] || \
        fail "keel-a.efi is not reproducible"
fi

echo "test-reproducible: ok"
