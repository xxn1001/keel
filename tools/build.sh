#!/bin/sh
# Build keel2 images with a job count sized to the host.
#
# This file is safe to source: it only defines functions. Run it directly
# to configure and build; source it to use keel_jobs in tests.

# keel_size_default <mkfile> <name>
# Print the value of "NAME ?= value" in mkfile.
keel_size_default() {
    _keel_mkfile=$1
    _keel_size_name=$2
    awk -v name="$_keel_size_name" \
        '$1 == name && $2 == "?=" { print $3; exit }' "$_keel_mkfile"
}
# keel_validate_sizes <esp> <recovery> <system> <root> <etc> <data_min>
keel_validate_sizes() {
    for _keel_pair in "ESP:$1" "RECOVERY:$2" "SYSTEM:$3" "ROOT:$4" \
        "ETC:$5" "DATA_MIN:$6"; do
        _keel_name=${_keel_pair%%:*}
        _keel_value=${_keel_pair#*:}
        case "$_keel_value" in
            ''|0|0*|*[!0-9]*)
                echo "keel: KEEL_${_keel_name}_MB must be a positive decimal integer: $_keel_value" >&2
                return 1
                ;;
        esac
    done
}

# keel_sync_sizes <out_dir> <esp> <recovery> <system> <root> <etc> <data_min>
# Record the final size values. Rebuild keel-install only when they change.
keel_sync_sizes() {
    _keel_sync_out=$1
    _keel_sync_file="$_keel_sync_out/.keel-sizes"
    _keel_sync_tmp="$_keel_sync_file.tmp.$$"

    if ! {
        printf 'KEEL_ESP_MB=%s\n' "$2"
        printf 'KEEL_RECOVERY_MB=%s\n' "$3"
        printf 'KEEL_SYSTEM_MB=%s\n' "$4"
        printf 'KEEL_ROOT_MB=%s\n' "$5"
        printf 'KEEL_ETC_MB=%s\n' "$6"
        printf 'KEEL_DATA_MIN_MB=%s\n' "$7"
    } > "$_keel_sync_tmp"; then
        rm -f "$_keel_sync_tmp"
        return 1
    fi
    if [ -f "$_keel_sync_file" ] && \
        cmp -s "$_keel_sync_tmp" "$_keel_sync_file"; then
        rm -f "$_keel_sync_tmp"
        return 0
    fi
    if ! mv -f "$_keel_sync_tmp" "$_keel_sync_file"; then
        rm -f "$_keel_sync_tmp"
        return 1
    fi
    rm -f "$_keel_sync_out"/build/keel-install-*/.stamp_built || return 1
    return 0
}

# keel_jobs <nproc> <ram_gib>
# Print min(nproc, ram_gib - 2, 16), with a lower bound of 1.
keel_jobs() {
    _keel_nproc=$1
    _keel_ram_gib=$2
    _keel_jobs=$_keel_nproc
    _keel_ram_jobs=$((_keel_ram_gib - 2))
    if [ "$_keel_jobs" -gt "$_keel_ram_jobs" ]; then
        _keel_jobs=$_keel_ram_jobs
    fi
    if [ "$_keel_jobs" -gt 16 ]; then
        _keel_jobs=16
    fi
    if [ "$_keel_jobs" -lt 1 ]; then
        _keel_jobs=1
    fi
    printf '%s\n' "$_keel_jobs"
}

keel_nproc() {
    _keel_nproc=$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)
    case "$_keel_nproc" in
        ''|*[!0-9]*) _keel_nproc=1 ;;
    esac
    if [ "$_keel_nproc" -lt 1 ]; then
        _keel_nproc=1
    fi
    printf '%s\n' "$_keel_nproc"
}

keel_ram_gib() {
    _keel_kb=$(awk '/^MemTotal:/ { print $2; exit }' /proc/meminfo 2>/dev/null || true)
    case "$_keel_kb" in
        ''|*[!0-9]*) _keel_kb=1048576 ;;
    esac
    _keel_gib=$((_keel_kb / 1024 / 1024))
    if [ "$_keel_gib" -lt 1 ]; then
        _keel_gib=1
    fi
    printf '%s\n' "$_keel_gib"
}

keel_validate_jobs() {
    case "$1" in
        ''|*[!0-9]*)
            echo "keel: jobs must be a positive integer: $1" >&2
            return 1
            ;;
    esac
    if [ "$1" -lt 1 ]; then
        echo "keel: jobs must be at least 1 (BR2_JLEVEL=0 means nproc+1)" >&2
        return 1
    fi
}

keel_config_is_stale() {
    _keel_config=$1
    _keel_repo=$2
    _keel_defconfig=$3

    [ -f "$_keel_config" ] || return 0
    _keel_configured=$(sed -n \
        's/^BR2_EXTERNAL_KEEL_PATH="\(.*\)"$/\1/p' "$_keel_config" | \
        head -n 1)
    if [ -n "$_keel_configured" ] && [ "$_keel_configured" != "$_keel_repo" ]; then
        return 0
    fi
    [ "$_keel_defconfig" -nt "$_keel_config" ] && return 0
    return 1
}

keel_usage() {
    cat <<'EOF'
usage: tools/build.sh [--jobs N] [--reconfigure] [--dry-run]

  --jobs N        override the computed job count
  --reconfigure   rerun defconfig even when out/.config exists
  --dry-run       print the commands without running them

The job count comes from --jobs, then KEEL_JOBS in build.local, then
min(nproc, RAM_GiB - 2, 16).
EOF
}

keel_load_local() {
    if [ -f "$1" ]; then
        # shellcheck source=/dev/null
        . "$1"
    fi
}

keel_build_main() {
    set -eu

    repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
    buildroot_dir="$repo_dir/vendor/buildroot"
    out_dir="$repo_dir/out"
    defconfig=keel_qemu_x86_64_defconfig

    jobs_override=
    reconfigure=0
    dry_run=0

    while [ "$#" -gt 0 ]; do
        case "$1" in
            --jobs)
                if [ "$#" -lt 2 ]; then
                    echo "keel: --jobs needs a value" >&2
                    return 2
                fi
                jobs_override=$2
                shift 2
                ;;
            --jobs=*)
                jobs_override=${1#*=}
                shift
                ;;
            --reconfigure)
                reconfigure=1
                shift
                ;;
            --dry-run)
                dry_run=1
                shift
                ;;
            -h|--help)
                keel_usage
                return 0
                ;;
            *)
                echo "keel: unknown argument: $1" >&2
                keel_usage >&2
                return 2
                ;;
        esac
    done

    nproc=$(keel_nproc)
    ram_gib=$(keel_ram_gib)
    keel_load_local "$repo_dir/build.local"

    defaults_mk="$repo_dir/board/common/install-defaults.mk"
    esp_mb=${KEEL_ESP_MB:-$(keel_size_default "$defaults_mk" KEEL_ESP_MB)}
    recovery_mb=${KEEL_RECOVERY_MB:-$(keel_size_default "$defaults_mk" KEEL_RECOVERY_MB)}
    system_mb=${KEEL_SYSTEM_MB:-$(keel_size_default "$defaults_mk" KEEL_SYSTEM_MB)}
    root_mb=${KEEL_ROOT_MB:-$(keel_size_default "$defaults_mk" KEEL_ROOT_MB)}
    etc_mb=${KEEL_ETC_MB:-$(keel_size_default "$defaults_mk" KEEL_ETC_MB)}
    data_min_mb=${KEEL_DATA_MIN_MB:-$(keel_size_default "$defaults_mk" KEEL_DATA_MIN_MB)}

    keel_validate_sizes "$esp_mb" "$recovery_mb" "$system_mb" "$root_mb" \
        "$etc_mb" "$data_min_mb" || return 1

    size_vars="KEEL_ESP_MB=$esp_mb KEEL_RECOVERY_MB=$recovery_mb KEEL_SYSTEM_MB=$system_mb KEEL_ROOT_MB=$root_mb KEEL_ETC_MB=$etc_mb KEEL_DATA_MIN_MB=$data_min_mb"

    if [ -n "$jobs_override" ]; then
        jobs=$jobs_override
    elif [ -n "${KEEL_JOBS:-}" ]; then
        jobs=$KEEL_JOBS
    else
        jobs=$(keel_jobs "$nproc" "$ram_gib")
    fi
    keel_validate_jobs "$jobs"

    if [ ! -f "$buildroot_dir/Makefile" ]; then
        echo "keel: Buildroot not found; run tools/bootstrap-buildroot.sh first" >&2
        return 1
    fi

    cd "$repo_dir"

    if [ "$reconfigure" -eq 1 ] || \
        keel_config_is_stale "$out_dir/.config" "$repo_dir" \
        "$repo_dir/configs/$defconfig"; then
        defconfig_cmd="make -C vendor/buildroot BR2_EXTERNAL=$repo_dir O=$out_dir $defconfig"
        if [ "$dry_run" -eq 1 ]; then
            printf '%s\n' "$defconfig_cmd"
        else
            make -C vendor/buildroot BR2_EXTERNAL="$repo_dir" O="$out_dir" "$defconfig"
        fi
    fi

    build_cmd="make -C out BR2_JLEVEL=$jobs $size_vars"
    if [ "$dry_run" -eq 1 ]; then
        printf '%s\n' "$build_cmd"
        return 0
    fi

    keel_sync_sizes "$out_dir" "$esp_mb" "$recovery_mb" "$system_mb" \
        "$root_mb" "$etc_mb" "$data_min_mb" || return 1

    make -C out BR2_JLEVEL="$jobs" \
        KEEL_ESP_MB="$esp_mb" \
        KEEL_RECOVERY_MB="$recovery_mb" \
        KEEL_SYSTEM_MB="$system_mb" \
        KEEL_ROOT_MB="$root_mb" \
        KEEL_ETC_MB="$etc_mb" \
        KEEL_DATA_MIN_MB="$data_min_mb"

    printf 'keel: build done, jobs=%s, images in out/images/, payload in out/payload/, releases in out/releases/<id>/\n' "$jobs"
}

# Run only when executed, not when sourced. A POSIX dot script can use
# return, so the subshell test succeeds only in that case.
if (return 0 2>/dev/null); then
    :
else
    keel_build_main "$@"
fi
