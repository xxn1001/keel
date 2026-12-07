#!/bin/sh
# Build a Unified Kernel Image with the host's ukify.
#
# The stub always comes from the target tree, never from the host: the
# stub and the target systemd must be the same version.
set -eu

uki_die() {
    echo "mkuki: $*" >&2
    exit 1
}

# uki_cmdline <root device>
uki_cmdline() {
    printf 'root=%s ro rootfstype=erofs console=tty0 console=ttyS0,115200 systemd.gpt_auto=no panic=-1' "$1"
}

uki_find_ukify() {
    if command -v ukify >/dev/null 2>&1; then
        command -v ukify
        return 0
    fi
    for candidate in /usr/lib/systemd/ukify /usr/bin/ukify; do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    uki_die "ukify not found; install the systemd ukify tool (systemd package, or systemd-ukify on Debian/Ubuntu)"
}

# Buildroot puts its host python3 first in PATH. ukify's shebang uses
# "env python3", and that interpreter lacks pefile, so drop out/host from
# PATH before running the host ukify.
uki_host_path() {
    _uki_repo=$1
    _uki_path=
    _uki_ifs=$IFS
    IFS=:
    for _uki_dir in $PATH; do
        case "$_uki_dir" in
            "$_uki_repo/out/host"|"$_uki_repo/out/host/"*) continue ;;
        esac
        if [ -z "$_uki_path" ]; then
            _uki_path=$_uki_dir
        else
            _uki_path="${_uki_path}:${_uki_dir}"
        fi
    done
    IFS=$_uki_ifs
    printf '%s\n' "$_uki_path"
}

uki_usage() {
    cat <<'EOF'
usage: tools/mkuki.sh (--root <device> | --cmdline <text>)
                      [--initrd <file>] --output <file>

  --root    value for root= in the UKI command line
  --cmdline full command line; wins over --root when both are given
  --initrd  initramfs path (default <payload>/initrd.cpio)
  --output  output .efi path
EOF
}

uki_main() {
    set -eu

    repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
    stub="${repo_dir}/out/target/usr/lib/systemd/boot/efi/linuxx64.efi.stub"
    osrel="${repo_dir}/out/target/usr/lib/os-release"
    kernel="${repo_dir}/out/images/bzImage"
    payload_dir="${KEEL_PAYLOAD_DIR:-${repo_dir}/out/payload}"
    initrd="${payload_dir}/initrd.cpio"
    root=
    cmdline=
    output=

    while [ "$#" -gt 0 ]; do
        case "$1" in
            --root)
                [ "$#" -ge 2 ] || uki_die "--root needs a value"
                root=$2
                shift 2
                ;;
            --cmdline)
                [ "$#" -ge 2 ] || uki_die "--cmdline needs a value"
                cmdline=$2
                shift 2
                ;;
            --initrd)
                [ "$#" -ge 2 ] || uki_die "--initrd needs a value"
                initrd=$2
                shift 2
                ;;
            --output)
                [ "$#" -ge 2 ] || uki_die "--output needs a value"
                output=$2
                shift 2
                ;;
            -h|--help)
                uki_usage
                exit 0
                ;;
            *)
                uki_die "unknown argument: $1"
                ;;
        esac
    done

    if [ -z "$root" ] && [ -z "$cmdline" ]; then
        uki_die "one of --root or --cmdline is required"
    fi
    [ -n "$output" ] || uki_die "--output is required"
    if [ -n "$cmdline" ]; then
        kernel_cmdline=$cmdline
    else
        kernel_cmdline=$(uki_cmdline "$root")
    fi
    test -f "$stub" || uki_die "missing stub: $stub"
    test -f "$osrel" || uki_die "missing os-release: $osrel"
    test -f "$kernel" || uki_die "missing kernel: $kernel"
    test -f "$initrd" || uki_die "missing initrd: $initrd"

    kernel_release=
    for _uki_modules in "$repo_dir"/out/target/lib/modules/*; do
        [ -d "$_uki_modules" ] || continue
        kernel_release=${_uki_modules##*/}
        break
    done
    export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}"

    ukify=$(uki_find_ukify)
    PATH=$(uki_host_path "$repo_dir")
    mkdir -p "$(dirname -- "$output")"
    output_tmp="${output}.tmp.$$"
    rm -f "$output_tmp"

    set -- build \
        --linux "$kernel" \
        --initrd "$initrd" \
        --cmdline "$kernel_cmdline" \
        --os-release "@${osrel}" \
        --stub "$stub" \
        --output "$output_tmp"
    if [ -n "$kernel_release" ]; then
        set -- "$@" --uname "$kernel_release"
    fi
    if ! "$ukify" "$@"; then
        rm -f "$output_tmp"
        uki_die "ukify build failed; check its Python dependencies (python-pefile on Arch, python3-pefile on Debian/Ubuntu)"
    fi
    if ! mv -f "$output_tmp" "$output"; then
        rm -f "$output_tmp"
        uki_die "cannot move $output_tmp to $output"
    fi

    printf 'mkuki: %s (ukify %s)\n' "$output" "$ukify"
}

# Run only when executed, not when sourced for tests.
if (return 0 2>/dev/null); then
    :
else
    uki_main "$@"
fi
