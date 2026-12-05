#!/bin/sh
# Build a vfat ESP with systemd-boot and one or more UKIs. This writes a
# file only; it never starts a virtual machine and never needs root or loop
# devices.
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/../lib/log.sh"
log_init mk-esp

usage() {
    cat <<'EOF'
usage: mk-esp.sh --output FILE --systemd-boot FILE --uki NAME=PATH [...]
                 [--loader-conf TEXT] [--force]

  --output FILE       vfat ESP image to create
  --systemd-boot FILE systemd-boot binary, installed as EFI/BOOT/BOOTX64.EFI
  --uki NAME=PATH     UKI to install as EFI/Linux/NAME (at least one)
  --loader-conf TEXT  loader/loader.conf contents; TEXT plus a newline
  --force             overwrite FILE when it already exists
  --help              show this help
EOF
}

bad_usage() {
    log_warn "$1"
    usage >&2
    exit 2
}

output=
systemd_boot=
loader_conf=
loader_conf_set=0
ukis=
uki_count=0
force=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --output)
            [ "$#" -ge 2 ] || bad_usage "--output needs a value"
            output=$2
            shift 2
            ;;
        --systemd-boot)
            [ "$#" -ge 2 ] || bad_usage "--systemd-boot needs a value"
            systemd_boot=$2
            shift 2
            ;;
        --uki)
            [ "$#" -ge 2 ] || bad_usage "--uki needs NAME=PATH"
            uki=$2
            case "$uki" in
                *=*) ;;
                *) bad_usage "--uki needs NAME=PATH: $uki" ;;
            esac
            uki_name=${uki%%=*}
            uki_path=${uki#*=}
            case "$uki_name" in
                ''|.|..|*/*)
                    bad_usage "bad UKI name (simple file name expected): $uki_name"
                    ;;
            esac
            if [ "${#uki_name}" -gt 255 ]; then
                bad_usage "UKI name too long (max 255): $uki_name"
            fi
            [ -n "$uki_path" ] || bad_usage "empty UKI path: $uki"
            [ -f "$uki_path" ] || bad_usage "UKI is not a file: $uki_path"
            ukis="${ukis}${uki_name}=${uki_path}
"
            uki_count=$((uki_count + 1))
            shift 2
            ;;
        --loader-conf)
            [ "$#" -ge 2 ] || bad_usage "--loader-conf needs a value"
            loader_conf=$2
            loader_conf_set=1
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

[ -n "$output" ] || bad_usage "missing --output"
[ -n "$systemd_boot" ] || bad_usage "missing --systemd-boot"
[ "$uki_count" -ge 1 ] || bad_usage "at least one --uki is required"
[ -f "$systemd_boot" ] || bad_usage "systemd-boot is not a file: $systemd_boot"

if [ -e "$output" ] || [ -L "$output" ]; then
    if [ "$force" -eq 0 ]; then
        log_warn "output exists: $output (use --force)"
        exit 2
    fi
fi

if [ "$loader_conf_set" -eq 0 ]; then
    loader_conf='default keel-a
timeout 3'
fi

for tool in truncate mkfs.vfat mmd mcopy mktemp; do
    command -v "$tool" >/dev/null 2>&1 || log_die "missing tool: $tool"
done

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/keel-mk-esp.XXXXXX")
tmp_img="${output}.tmp.$$"
cleanup() {
    rm -rf "$tmp_dir"
    rm -f "$tmp_img"
}
trap cleanup EXIT HUP INT TERM

printf '%s' "$ukis" > "$tmp_dir/ukis"
printf '%s\n' "$loader_conf" > "$tmp_dir/loader.conf"

truncate -s 64M "$tmp_img" || log_die "cannot create $tmp_img"
mkfs.vfat -F 32 -n KEELESP "$tmp_img" >/dev/null || \
    log_die "cannot create vfat image $tmp_img"
mmd -i "$tmp_img" ::/EFI ::/EFI/BOOT ::/EFI/Linux ::/loader || \
    log_die "cannot create ESP directories"
mcopy -i "$tmp_img" "$systemd_boot" ::/EFI/BOOT/BOOTX64.EFI || \
    log_die "cannot add systemd-boot"

while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    uki_name=${entry%%=*}
    uki_path=${entry#*=}
    mcopy -i "$tmp_img" "$uki_path" "::/EFI/Linux/$uki_name" || \
        log_die "cannot add UKI $uki_name"
done < "$tmp_dir/ukis"

mcopy -i "$tmp_img" "$tmp_dir/loader.conf" ::/loader/loader.conf || \
    log_die "cannot add loader.conf"
mv -f "$tmp_img" "$output"
log_info "$output"
