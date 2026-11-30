#!/bin/sh
# Check keel-boot-ok's bless decision without a real ESP or boot loader.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
# shellcheck source=/dev/null
. "$test_dir/../initrd/lib.sh"

test_tmp="${TMPDIR:-/tmp}/keel-test-boot-ok.$$"
boot_dir="$test_tmp/boot"
marker="$test_tmp/var/lib/keel/boot-ok"
repaired="$test_tmp/var/lib/keel/boot-repaired"
cmdline="$test_tmp/cmdline"
bless_log="$test_tmp/bless.log"
out="$test_tmp/output"
script="$repo_dir/board/qemu/x86_64/rootfs-overlay/usr/libexec/keel/keel-boot-ok"
trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM

mkdir -p "$test_tmp/bin" "$boot_dir/EFI/Linux" "$(dirname "$marker")"
printf 'root=/dev/system/root_a ro\n' > "$cmdline"

cat > "$test_tmp/bin/findmnt" <<'EOF'
#!/bin/sh
field=$3
target=$4
case "$field:$target" in
    FSTYPE:/) echo erofs ;;
    OPTIONS:/) echo ro ;;
    TARGET:/etc) echo /etc ;;
    FSTYPE:/var|FSTYPE:/home) echo btrfs ;;
    SOURCE:/var) echo '/dev/vda4[/var]' ;;
    SOURCE:/home) echo '/dev/vda4[/home]' ;;
esac
if [ "$field" = TARGET ] && [ "$target" = "$TEST_BOOT_DIR" ] && \
    [ "${TEST_BOOT_MOUNTED:-0}" = 1 ]; then
    echo "$TEST_BOOT_DIR"
fi
exit 0
EOF
cat > "$test_tmp/bin/systemctl" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$test_tmp/bin/bless" <<'EOF'
#!/bin/sh
echo "$*" >> "$TEST_BLESS_LOG"
exit "${TEST_BLESS_RC:-0}"
EOF
chmod +x "$test_tmp/bin/"*

run() {
    TEST_BOOT_DIR="$boot_dir" TEST_BOOT_MOUNTED="$1" \
    TEST_BLESS_LOG="$bless_log" TEST_BLESS_RC="${2:-0}" \
    KEEL_CMDLINE_FILE="$cmdline" KEEL_BOOT_DIR="$boot_dir" \
    KEEL_BLESS_BOOT="$test_tmp/bin/bless" KEEL_BOOT_OK="$marker" \
    KEEL_BOOT_REPAIRED="$repaired" PATH="$test_tmp/bin:$PATH" \
        sh "$script" > "$out" 2>&1
    run_out=$(cat "$out")
}

reset() {
    rm -rf "$boot_dir" "$marker" "$repaired" "$bless_log" "$out"
    mkdir -p "$boot_dir/EFI/Linux" "$(dirname "$marker")"
}

reset
run 0
assert_contains "$run_out" "ESP not mounted; skipping bless" "ESP outage"
assert_contains "$(cat "$marker")" "slot=a" "ESP outage writes marker"
assert_not_exists "$bless_log" "ESP outage skips bless"

reset
run 1
assert_contains "$run_out" "slot a already blessed" "already blessed"
assert_not_exists "$bless_log" "already blessed skips bless"
assert_contains "$(cat "$marker")" "slot=a" "already blessed writes marker"

reset
: > "$boot_dir/EFI/Linux/keel-a+10.efi"
run 1 0
assert_contains "$run_out" "blessed slot a" "counted entry bless"
assert_contains "$(cat "$bless_log")" "good" "bless invoked"
assert_contains "$(cat "$marker")" "slot=a" "bless writes marker"

reset
: > "$boot_dir/EFI/Linux/keel-a+10.efi"
run 1 1
assert_contains "$run_out" "bless failed" "bless failure is reported"
assert_contains "$(cat "$marker")" "slot=a" "bless failure still writes marker"

test_finish test-boot-ok
