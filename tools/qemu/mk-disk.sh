#!/bin/sh
# Create a sparse raw disk image. This writes a file only; it never starts
# a virtual machine and never needs root or loop devices.
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/../lib/log.sh"
log_init mk-disk

usage() {
    cat <<'EOF'
usage: mk-disk.sh --size SIZE --output FILE [--force]

  --size SIZE    image size, for example 64M or 64G
  --output FILE  raw image to create
  --force        overwrite FILE when it already exists
  --help         show this help
EOF
}

bad_usage() {
    log_warn "$1"
    usage >&2
    exit 2
}

size=
output=
force=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --size)
            [ "$#" -ge 2 ] || bad_usage "--size needs a value"
            size=$2
            shift 2
            ;;
        --output)
            [ "$#" -ge 2 ] || bad_usage "--output needs a value"
            output=$2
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

[ -n "$size" ] || bad_usage "missing --size"
[ -n "$output" ] || bad_usage "missing --output"

case "$size" in
    *[KMGTP]) ;;
    *) bad_usage "bad size (expected [0-9]+[KMGTP]): $size" ;;
esac
case "${size%?}" in
    ''|*[!0-9]*) bad_usage "bad size (expected [0-9]+[KMGTP]): $size" ;;
esac

if [ -e "$output" ] || [ -L "$output" ]; then
    if [ "$force" -eq 0 ]; then
        log_warn "output exists: $output (use --force)"
        exit 2
    fi
fi

command -v truncate >/dev/null 2>&1 || log_die "missing tool: truncate"
truncate -s "$size" "$output" || log_die "cannot create $output"
log_info "$output $size"
