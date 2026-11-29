#!/bin/sh
# Test the counted-UKI repair selection against fake boot trees.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
# shellcheck source=/dev/null
. "$test_dir/../initrd/lib.sh"

test_tmp="${TMPDIR:-/tmp}/keel-test-boot-repair.$$"
boot_dir="$test_tmp/boot"
marker="$test_tmp/boot-ok"
repaired="$test_tmp/boot-repaired"
trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM

setup() {
    rm -rf "$boot_dir" "$marker" "$repaired"
    mkdir -p "$boot_dir/EFI/Linux"
    printf '2026-11-29T00:00:00Z slot=a boot_id=test\n' > "$marker"
}

run_repair() {
    KEEL_BOOT_DIR="$boot_dir" \
    KEEL_BOOT_OK="$marker" \
    KEEL_BOOT_REPAIRED="$repaired" \
    KEEL_CURRENT_SLOT="${1:-}" \
        sh "$repo_dir/board/qemu/x86_64/rootfs-overlay/usr/libexec/keel/keel-boot-repair" \
        >"$test_tmp/output" 2>&1
}

assert_exists() {
    [ -e "$1" ] || test_fail "$2: $1 does not exist"
}

setup
printf x > "$boot_dir/EFI/Linux/keel-a+9-1.efi"
printf x > "$boot_dir/EFI/Linux/keel-a+8-2.efi"
run_repair a
assert_not_exists "$boot_dir/EFI/Linux/keel-a+10.efi" \
    "current slot is not renamed"
assert_exists "$boot_dir/EFI/Linux/keel-a+9-1.efi" \
    "current counted file remains"

setup
printf x > "$boot_dir/EFI/Linux/keel-a+9-1.efi"
printf x > "$boot_dir/EFI/Linux/keel-a+8-2.efi"
run_repair b
assert_exists "$boot_dir/EFI/Linux/keel-a+10.efi" \
    "other slot is restored"
assert_not_exists "$boot_dir/EFI/Linux/keel-a+9-1.efi" \
    "stale counter is removed"
assert_not_exists "$boot_dir/EFI/Linux/keel-a+8-2.efi" \
    "older counter is removed"
assert_exists "$repaired" "repair state is recorded"

run_repair b
assert_exists "$boot_dir/EFI/Linux/keel-a+10.efi" \
    "repeated repair leaves the target"
assert_not_exists "$boot_dir/EFI/Linux/keel-a+8-2.efi" \
    "repeated repair does not add counters"

setup
printf x > "$boot_dir/EFI/Linux/keel-a+10.efi"
printf x > "$boot_dir/EFI/Linux/keel-a+8-2.efi"
run_repair b
assert_exists "$boot_dir/EFI/Linux/keel-a+10.efi" \
    "fresh counter survives"
assert_not_exists "$boot_dir/EFI/Linux/keel-a+8-2.efi" \
    "stale counter is removed when the target exists"

setup
printf '2026-11-29T00:00:00Z slot=a boot_id=test\n' > "$repaired"
printf x > "$boot_dir/EFI/Linux/keel-a+8-2.efi"
run_repair b
assert_not_exists "$boot_dir/EFI/Linux/keel-a+10.efi" \
    "already repaired marker blocks a second reset"
assert_exists "$boot_dir/EFI/Linux/keel-a+8-2.efi" \
    "failed slot keeps its counter"

setup
printf x > "$boot_dir/EFI/Linux/keel-a+8-2.efi"
run_repair ""
assert_not_exists "$boot_dir/EFI/Linux/keel-a+10.efi" \
    "unknown current slot is not repaired"

test_finish test-boot-repair
