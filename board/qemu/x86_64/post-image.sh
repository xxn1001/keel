#!/bin/sh
# Assemble the payload artifacts and snapshot them into out/releases/<id>.
#
# out/images is Buildroot's workshop. out/payload is the self-contained set
# of deliverables for this build. out/releases/<id> is a hardlinked snapshot
# of the payload. post-image runs on every make, so every step must be
# idempotent and atomic.
set -eu

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)
images_dir="${repo_dir}/out/images"
payload_dir="${repo_dir}/out/payload"
releases_dir="${repo_dir}/out/releases"
tmp_dir="${releases_dir}/.tmp"
tmp_prefix="${payload_dir}/.tmp-post-image.$$"
backup_dir=
dest_dir=
committed=0

# Keep the helpers on the same payload directory even if the caller exported
# KEEL_PAYLOAD_DIR.
KEEL_PAYLOAD_DIR="$payload_dir"
export KEEL_PAYLOAD_DIR

cleanup() {
    status=$?
    trap - EXIT HUP INT TERM
    rm -f "${tmp_prefix}".* 2>/dev/null || :
    rm -f "${payload_dir}/initrd.cpio.tmp" \
        "${payload_dir}/recovery.cpio.tmp" \
        "${payload_dir}/recovery.erofs.tmp."* 2>/dev/null || :
    rm -f "${payload_dir}/keel-a.efi.tmp."* \
        "${payload_dir}/keel-b.efi.tmp."* \
        "${payload_dir}/keel-recovery.efi.tmp."* \
        "${payload_dir}/keel-update.efi.tmp."* 2>/dev/null || :
    if [ -n "$backup_dir" ] && [ -e "$backup_dir" ]; then
        if [ -e "$dest_dir" ]; then
            rm -rf "$backup_dir" 2>/dev/null || :
        else
            mv "$backup_dir" "$dest_dir" 2>/dev/null || :
        fi
    fi
    if [ "$committed" -eq 0 ]; then
        rm -rf "$tmp_dir" 2>/dev/null || :
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

prune_retired_images() {
    # v0.1 assembled files and rootfs.cpio in images. Remove known retired
    # outputs so an upgraded tree keeps the three-file images layer.
    rm -f "${images_dir}/initrd.cpio" "${images_dir}/recovery.erofs" \
        "${images_dir}/recovery.cpio" "${images_dir}/keel-a.efi" \
        "${images_dir}/keel-b.efi" "${images_dir}/keel-recovery.efi" \
        "${images_dir}/keel-update.efi" "${images_dir}/manifest.txt"
    rm -rf "${images_dir}/efi-part"
    config="${repo_dir}/out/.config"
    if ! { [ -f "$config" ] && \
        grep -q '^BR2_TARGET_ROOTFS_CPIO=y$' "$config"; }; then
        rm -f "${images_dir}/rootfs.cpio"
    fi
    if ! { [ -f "$config" ] && \
        grep -q '^BR2_TARGET_ROOTFS_TAR=y$' "$config"; }; then
        rm -f "${images_dir}/rootfs.tar"
    fi
}

copy_to_payload() {
    name=$1
    src="${images_dir}/${name}"
    dst="${payload_dir}/${name}"
    test -f "$src" || {
        echo "post-image: missing ${src}" >&2
        exit 1
    }
    rm -f "${tmp_prefix}.${name}"
    cp -- "$src" "${tmp_prefix}.${name}"
    mv -f -- "${tmp_prefix}.${name}" "$dst"
}

# read_build_id <release dir>
read_build_id() {
    release_file="$1/release.txt"
    [ -f "$release_file" ] || return 0
    while IFS= read -r line; do
        case "$line" in
            build-id=*)
                printf '%s\n' "${line#build-id=}"
                return 0
                ;;
        esac
    done < "$release_file"
    return 0
}

prune_retired_images
mkdir -p "$payload_dir"

# make exports SOURCE_DATE_EPOCH. A bare post-image run does not inherit it;
# use the same pinned Buildroot epoch so the rerun reproduces make's bytes.
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
    buildroot_dir="${repo_dir}/vendor/buildroot"
    if [ -d "${buildroot_dir}/.git" ] && command -v git >/dev/null 2>&1; then
        SOURCE_DATE_EPOCH=$(git -C "$buildroot_dir" log -1 --format=%at \
            2>/dev/null || true)
    fi
    if [ -z "${SOURCE_DATE_EPOCH:-}" ] && [ -f "${buildroot_dir}/Makefile" ]; then
        SOURCE_DATE_EPOCH=$(sed -n 's/^BR2_VERSION_EPOCH *= *//p' \
            "${buildroot_dir}/Makefile" | head -n 1)
    fi
    case "${SOURCE_DATE_EPOCH:-}" in
        ''|*[!0-9]*) SOURCE_DATE_EPOCH=0 ;;
    esac
    export SOURCE_DATE_EPOCH
fi

"${repo_dir}/tools/mkinitrd.sh"
"${repo_dir}/tools/mkrecovery.sh"
"${repo_dir}/tools/mkuki.sh" --root /dev/system/root_a \
    --output "${payload_dir}/keel-a.efi"
"${repo_dir}/tools/mkuki.sh" --root /dev/system/root_b \
    --output "${payload_dir}/keel-b.efi"
# The recovery command line must not carry root= or keel.mode=: without root=
# the initrd cannot find the system LVM and falls through to recovery.
"${repo_dir}/tools/mkuki.sh" --initrd "${payload_dir}/recovery.cpio" \
    --cmdline 'console=tty0 console=ttyS0,115200 panic=-1' \
    --output "${payload_dir}/keel-recovery.efi"
# The update entry shares the recovery initrd and kernel; only the cmdline
# differs, so recovery init runs "keel-update stage" and reboots into the
# other slot.
"${repo_dir}/tools/mkuki.sh" --initrd "${payload_dir}/recovery.cpio" \
    --cmdline 'console=tty0 console=ttyS0,115200 panic=-1 keel.mode=update' \
    --output "${payload_dir}/keel-update.efi"

# The payload must never share an inode with out/images: Buildroot's install
# and ukify rewrite their outputs in place.
copy_to_payload bzImage
copy_to_payload rootfs.erofs
copy_to_payload keel-install

# The manifest is last: every hash must describe a finished artifact.
manifest="${payload_dir}/manifest.txt"
manifest_tmp="${tmp_prefix}.manifest.txt"
rm -f "$manifest_tmp"
{
    for name in bzImage initrd.cpio rootfs.erofs recovery.erofs \
        recovery.cpio keel-a.efi keel-b.efi keel-recovery.efi \
        keel-update.efi keel-install; do
        file="${payload_dir}/${name}"
        test -f "$file" || {
            echo "post-image: missing ${file}" >&2
            exit 1
        }
        sum=$(sha256sum "$file")
        printf '%s  %s  %s\n' "${sum%% *}" "$(stat -c %s "$file")" "$name"
    done
} > "$manifest_tmp"
mv -f -- "$manifest_tmp" "$manifest"

build_id=$(sha256sum "$manifest" | cut -c1-12)

version=unknown
os_release="${repo_dir}/out/target/usr/lib/os-release"
if [ -f "$os_release" ]; then
    while IFS= read -r line; do
        case "$line" in
            VERSION=*)
                version=${line#VERSION=}
                case "$version" in
                    \"*\") version=${version#\"}; version=${version%\"} ;;
                esac
                break
                ;;
        esac
    done < "$os_release"
    [ -n "$version" ] || version=unknown
fi

# Buildroot puts a fakedate wrapper in PATH that forces SOURCE_DATE_EPOCH.
# Clear the variable for this call so date= is the real build time.
now_utc=$(SOURCE_DATE_EPOCH='' date -u +%Y-%m-%dT%H:%M:%SZ)
build_date=${now_utc%%T*}
commit=unknown
if command -v git >/dev/null 2>&1; then
    commit=$(git -C "$repo_dir" rev-parse --short=7 HEAD 2>/dev/null) || \
        commit=unknown
fi
dirty=
if [ "$commit" != unknown ]; then
    if [ -n "$(git -C "$repo_dir" status --porcelain 2>/dev/null)" ]; then
        dirty=-dirty
    fi
fi
id="${build_date}-${commit}${dirty}"

release="${payload_dir}/release.txt"
release_tmp="${tmp_prefix}.release.txt"
rm -f "$release_tmp"
{
    printf 'build-id=%s\n' "$build_id"
    printf 'version=%s\n' "$version"
    printf 'commit=%s\n' "$commit"
    printf 'date=%s\n' "$now_utc"
} > "$release_tmp"
mv -f -- "$release_tmp" "$release"

# Pick the final directory without touching any existing release.
dest_dir="${releases_dir}/${id}"
replace=0
if [ -e "$dest_dir" ]; then
    if [ "$(read_build_id "$dest_dir")" = "$build_id" ]; then
        replace=1
    else
        dest_dir="${releases_dir}/${id}-${build_id}"
        if [ -e "$dest_dir" ]; then
            if [ "$(read_build_id "$dest_dir")" = "$build_id" ]; then
                replace=1
            else
                echo "post-image: ${dest_dir} exists with a different build-id" >&2
                exit 1
            fi
        fi
    fi
fi

mkdir -p "$releases_dir"
rm -rf "$tmp_dir"
mkdir "$tmp_dir"
for name in bzImage initrd.cpio rootfs.erofs recovery.erofs recovery.cpio \
    keel-a.efi keel-b.efi keel-recovery.efi keel-update.efi keel-install \
    manifest.txt release.txt; do
    test -f "${payload_dir}/${name}" || {
        echo "post-image: missing ${payload_dir}/${name}" >&2
        exit 1
    }
    ln "${payload_dir}/${name}" "${tmp_dir}/${name}"
done

if [ "$replace" -eq 1 ]; then
    backup_dir="${releases_dir}/.old.$$"
    rm -rf "$backup_dir"
    mv "$dest_dir" "$backup_dir"
    mv "$tmp_dir" "$dest_dir"
    committed=1
    rm -rf "$backup_dir" 2>/dev/null || :
else
    mv "$tmp_dir" "$dest_dir"
    committed=1
fi

printf 'post-image: %s\n' "$dest_dir"
