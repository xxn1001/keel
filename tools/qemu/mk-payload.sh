#!/bin/sh
# Pack the top-level payload files into a vfat image. This writes a file
# only; it never starts a virtual machine and never needs root or loop
# devices.
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/../lib/log.sh"
log_init mk-payload

usage() {
    cat <<'EOF'
usage: mk-payload.sh --source DIR --output FILE [--label KEELPAYLOAD] [--force]

  --source DIR   directory with the payload files
  --output FILE  vfat image to create
  --label NAME   filesystem label (default KEELPAYLOAD)
  --force        overwrite FILE when it already exists
  --help         show this help
EOF
}

bad_usage() {
    log_warn "$1"
    usage >&2
    exit 2
}

source_dir=
output=
label=KEELPAYLOAD
force=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --source)
            [ "$#" -ge 2 ] || bad_usage "--source needs a value"
            source_dir=$2
            shift 2
            ;;
        --output)
            [ "$#" -ge 2 ] || bad_usage "--output needs a value"
            output=$2
            shift 2
            ;;
        --label)
            [ "$#" -ge 2 ] || bad_usage "--label needs a value"
            label=$2
            shift 2
            ;;
        --force)
            force=1
            shift
            ;;
        --help)
            usage
            exit 0
            ;;
        *)
            bad_usage "unknown argument: $1"
            ;;
    esac
done

[ -n "$source_dir" ] || bad_usage "missing --source"
[ -n "$output" ] || bad_usage "missing --output"
[ -n "$label" ] || bad_usage "empty --label"
[ -d "$source_dir" ] || bad_usage "source is not a directory: $source_dir"

for name in manifest.txt rootfs.erofs recovery.erofs keel-a.efi keel-b.efi; do
    [ -f "$source_dir/$name" ] || \
        bad_usage "source is missing $name: $source_dir"
done

if [ -e "$output" ] || [ -L "$output" ]; then
    if [ "$force" -eq 0 ]; then
        log_warn "output exists: $output (use --force)"
        exit 2
    fi
fi

for tool in truncate mkfs.vfat mcopy; do
    command -v "$tool" >/dev/null 2>&1 || log_die "missing tool: $tool"
done

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/keel-mk-payload.XXXXXX")
trap 'rm -rf "$tmp_dir"' EXIT HUP INT TERM

find -L "$source_dir" -mindepth 1 -maxdepth 1 -type f \
    -exec cp -L {} "$tmp_dir"/ \;

truncate -s 2G "$output"
mkfs.vfat -F 32 -n "$label" "$output" >/dev/null
find "$tmp_dir" -mindepth 1 -maxdepth 1 -type f \
    -exec mcopy -i "$output" {} ::/ \;

log_info "$output"
