#!/bin/sh
# Test the UKI command line text and the argument handling that selects it.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
# shellcheck source=/dev/null
. "$test_dir/../initrd/lib.sh"
# shellcheck source=/dev/null
. "$repo_dir/tools/mkuki.sh"

assert_eq \
    "root=/dev/system/root_a ro rootfstype=erofs console=tty0 console=ttyS0,115200 systemd.gpt_auto=no panic=-1" \
    "$(uki_cmdline /dev/system/root_a)" \
    "cmdline A"

assert_eq \
    "root=/dev/system/root_b ro rootfstype=erofs console=tty0 console=ttyS0,115200 systemd.gpt_auto=no panic=-1" \
    "$(uki_cmdline /dev/system/root_b)" \
    "cmdline B"

# Exercise the real script end to end in a throwaway tree: a fake ukify
# captures the arguments, so --cmdline and --initrd are checked without a
# Buildroot build.
test_tmp="${TMPDIR:-/tmp}/keel-test-mkuki.$$"
trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM
fake_repo="$test_tmp/repo"
fake_bin="$test_tmp/bin"
capture="$test_tmp/ukify.args"
output="$test_tmp/out.efi"
mkuki_status=0

mkdir -p "$fake_repo/tools" \
    "$fake_repo/out/target/usr/lib/systemd/boot/efi" \
    "$fake_repo/out/target/usr/lib" "$fake_repo/out/images" \
    "$fake_repo/out/payload" "$fake_bin"
cp "$repo_dir/tools/mkuki.sh" "$fake_repo/tools/mkuki.sh"
: > "$fake_repo/out/target/usr/lib/systemd/boot/efi/linuxx64.efi.stub"
: > "$fake_repo/out/target/usr/lib/os-release"
: > "$fake_repo/out/images/bzImage"
printf 'default-initrd' > "$fake_repo/out/payload/initrd.cpio"
printf 'recovery-initrd' > "$fake_repo/out/payload/recovery.cpio"

cat > "$fake_bin/ukify" <<'EOF'
#!/bin/sh
: > "$UKI_CAPTURE"
while [ "$#" -gt 0 ]; do
    printf '%s\n' "$1" >> "$UKI_CAPTURE"
    case "$1" in
        --output)
            shift
            : > "$1"
            ;;
    esac
    shift
done
EOF
chmod +x "$fake_bin/ukify"

capture_value() {
    awk -v key="$1" '$0 == key { getline; print; exit }' "$capture"
}

run_mkuki() {
    mkuki_status=0
    rm -f "$capture" "$output"
    if PATH="$fake_bin:$PATH" UKI_CAPTURE="$capture" \
        sh "$fake_repo/tools/mkuki.sh" "$@" \
        > "$test_tmp/stdout" 2> "$test_tmp/stderr"; then
        mkuki_status=0
    else
        mkuki_status=$?
    fi
}

# A root-only invocation keeps the previous command line and initrd.
run_mkuki --root /dev/system/root_a --output "$output"
assert_status 0 "$mkuki_status" "root-only status"
assert_eq \
    "root=/dev/system/root_a ro rootfstype=erofs console=tty0 console=ttyS0,115200 systemd.gpt_auto=no panic=-1" \
    "$(capture_value --cmdline)" \
    "root-only cmdline"
assert_eq "$fake_repo/out/payload/initrd.cpio" \
    "$(capture_value --initrd)" "root-only default initrd"

# The recovery UKI uses --cmdline and a different initrd, with no --root.
run_mkuki --initrd "$fake_repo/out/payload/recovery.cpio" \
    --cmdline "console=tty0 console=ttyS0,115200 panic=-1" --output "$output"
assert_status 0 "$mkuki_status" "cmdline-only status"
assert_eq "console=tty0 console=ttyS0,115200 panic=-1" \
    "$(capture_value --cmdline)" "cmdline-only cmdline"
assert_eq "$fake_repo/out/payload/recovery.cpio" \
    "$(capture_value --initrd)" "cmdline-only initrd"

# When both are given, --cmdline wins over the generated root line.
run_mkuki --root /dev/system/root_b --cmdline "console=ttyS0,115200 panic=-1" \
    --output "$output"
assert_status 0 "$mkuki_status" "cmdline override status"
assert_eq "console=ttyS0,115200 panic=-1" "$(capture_value --cmdline)" \
    "cmdline override wins"
assert_eq "$fake_repo/out/payload/initrd.cpio" \
    "$(capture_value --initrd)" "cmdline override default initrd"

# Neither --root nor --cmdline is an error, and nothing is written.
run_mkuki --output "$output"
assert_status 1 "$mkuki_status" "missing root and cmdline status"
assert_contains "$(cat "$test_tmp/stderr")" "--root or --cmdline" \
    "missing root and cmdline message"
assert_not_exists "$output" "missing root and cmdline output"

test_finish "test-mkuki"
