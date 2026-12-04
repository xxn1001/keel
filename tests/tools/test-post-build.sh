#!/bin/sh
# Test the target-tree preparation done by post-build.sh.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
# shellcheck source=/dev/null
. "$test_dir/../initrd/lib.sh"

test_tmp="${TMPDIR:-/tmp}/keel-test-post-build.$$"
target="$test_tmp/target"
trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM

mkdir -p "$target/etc" "$target/usr/lib" "$target/root"
mkdir -p "$target/srv" "$target/opt" "$target/usr/local" "$target/media" \
    "$target/mnt"
printf 'stale\n' > "$target/mnt/stale"
printf 'root:x:0:0:root:/root:/bin/sh\n' > "$target/etc/passwd"
printf 'NAME=Buildroot\n' > "$target/usr/lib/os-release"
printf 'machine\n' > "$target/etc/machine-id"
printf 'old\n' > "$target/etc/fstab"
printf 'whoami\n' > "$target/root/.ash_history"

sh "$repo_dir/board/qemu/x86_64/post-build.sh" "$target"

assert_contains "$(cat "$target/etc/passwd")" \
    'root:x:0:0:root:/home/root:/bin/sh' "root home"
assert_contains "$(cat "$target/usr/etc/passwd")" \
    'root:x:0:0:root:/home/root:/bin/sh' "baseline root home"
assert_not_exists "$target/root/.ash_history" "build history removed"
assert_eq "700" "$(stat -c %a "$target/root")" "root home mode"
assert_eq "" "$(cat "$target/etc/machine-id")" "machine-id empty"
[ -L "$target/etc/os-release" ] || test_fail "os-release is not a symlink"
assert_contains "$(cat "$target/usr/etc/fstab")" "keel2" "fstab baseline"
assert_link_target "$target/srv" "/var/srv" "srv link"
assert_link_target "$target/opt" "/var/opt" "opt link"
assert_link_target "$target/usr/local" "/var/usrlocal" "usr/local link"
assert_link_target "$target/media" "/run/media" "media link"
if [ ! -d "$target/mnt" ]; then
    test_fail "mnt is not a directory"
fi
if [ -L "$target/mnt" ]; then
    test_fail "mnt is a symlink"
fi
assert_eq "" "$(find "$target/mnt" -mindepth 1 -print -quit)" "mnt is empty"

test_finish test-post-build
