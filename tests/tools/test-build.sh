#!/bin/sh
# Test the stale out/.config detection used by tools/build.sh.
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
trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM
mkdir -p "$test_tmp"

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

test_finish test-build
