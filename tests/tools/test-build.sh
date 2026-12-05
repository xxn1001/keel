#!/bin/sh
# Test the stale out/.config detection and size sync used by tools/build.sh.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
# shellcheck source=/dev/null
. "$test_dir/../initrd/lib.sh"
# shellcheck source=/dev/null
. "$repo_dir/tools/build.sh"

test_tmp="${TMPDIR:-/tmp}/keel-test-build.$$"
config="$test_tmp/.config"
defconfig="$test_tmp/defconfig"
out_dir="$test_tmp/out"
sizes="$out_dir/.keel-sizes"
stamp="$out_dir/build/keel-install-0.1/.stamp_built"
trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM
mkdir -p "$test_tmp" "$out_dir/build/keel-install-0.1"

default_system=$(keel_size_default \
    "$repo_dir/board/common/install-defaults.mk" KEEL_SYSTEM_MB)
assert_eq 6144 "$default_system" "install default system size"

if keel_config_is_stale "$config" "$repo_dir" "$defconfig"; then
    :
else
    test_fail "missing config should be stale"
fi

printf 'BR2_EXTERNAL_KEEL_PATH="/old/repo"\n' > "$config"
if keel_config_is_stale "$config" "$repo_dir" "$defconfig"; then
    :
else
    test_fail "config for another repository should be stale"
fi

printf 'BR2_EXTERNAL_KEEL_PATH="%s"\n' "$repo_dir" > "$config"
touch -t 202601010000 "$defconfig"
touch -t 202601020000 "$config"
if keel_config_is_stale "$config" "$repo_dir" "$defconfig"; then
    test_fail "config newer than defconfig should not be stale"
fi

touch -t 202601030000 "$defconfig"
if keel_config_is_stale "$config" "$repo_dir" "$defconfig"; then
    :
else
    test_fail "newer defconfig should make the config stale"
fi

expected='KEEL_ESP_MB=1024
KEEL_RECOVERY_MB=1024
KEEL_SYSTEM_MB=6144
KEEL_ROOT_MB=2048
KEEL_ETC_MB=1024
KEEL_DATA_MIN_MB=1024'

: > "$stamp"
keel_sync_sizes "$out_dir" 1024 1024 6144 2048 1024 1024
[ -f "$sizes" ] || test_fail "first sync should write .keel-sizes"
assert_eq "$expected" "$(cat "$sizes")" "first sync contents"
assert_not_exists "$stamp" "first sync removes the build stamp"

: > "$stamp"
before=$(stat -c '%i %Y %s' "$sizes")
keel_sync_sizes "$out_dir" 1024 1024 6144 2048 1024 1024
[ -f "$stamp" ] || test_fail "identical sync should keep the build stamp"
assert_eq "$before" "$(stat -c '%i %Y %s' "$sizes")" \
    "identical sync should not rewrite .keel-sizes"

: > "$stamp"
keel_sync_sizes "$out_dir" 1024 1024 6144 2048 512 1024
assert_not_exists "$stamp" "changed size removes the build stamp"
assert_contains "$(cat "$sizes")" "KEEL_ETC_MB=512" "changed size contents"

test_finish test-build
