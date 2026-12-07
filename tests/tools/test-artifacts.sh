#!/bin/sh
# Verify the M1 artifact layout contract on a completed build.
# Read-only: this test never creates or modifies anything under out/.
# Requires out/payload/manifest.txt and at least one out/releases/<id>/;
# skips when either is absent.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
# shellcheck source=/dev/null
. "$test_dir/../initrd/lib.sh"

images="$repo_dir/out/images"
payload="$repo_dir/out/payload"
releases="$repo_dir/out/releases"
manifest="$payload/manifest.txt"
test_tmp="${TMPDIR:-/tmp}/keel-test-artifacts.$$"
trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM
mkdir -p "$test_tmp"

payload_names='bzImage
rootfs.erofs
keel-install
initrd.cpio
recovery.erofs
recovery.cpio
keel-a.efi
keel-b.efi
keel-recovery.efi
keel-update.efi
manifest.txt
release.txt'
manifest_names='bzImage
initrd.cpio
rootfs.erofs
recovery.erofs
recovery.cpio
keel-a.efi
keel-b.efi
keel-recovery.efi
keel-update.efi
keel-install'

printf '%s\n' "$payload_names" | LC_ALL=C sort > "$test_tmp/payload.names"
printf '%s\n' "$manifest_names" > "$test_tmp/manifest.names"
expected_payload=$(cat "$test_tmp/payload.names")
expected_images=$(printf '%s\n' bzImage rootfs.erofs keel-install keel-update | LC_ALL=C sort)

list_entries() {
    (CDPATH='' cd -- "$1" && find . -mindepth 1 -maxdepth 1 -print |
        sed 's|^\./||' | LC_ALL=C sort)
}

assert_regular() {
    if [ ! -f "$1" ] || [ -L "$1" ]; then
        test_fail "$2: not a regular file"
    fi
}

assert_layout() {
    _dir=$1
    _label=$2
    assert_eq "$expected_payload" "$(list_entries "$_dir")" "$_label entries"
    for _name in $payload_names; do
        assert_regular "$_dir/$_name" "$_label/$_name"
    done
}

# Validate a directory's own manifest against the files next to it.
check_manifest() {
    _dir=$1
    _label=$2
    _mf="$_dir/manifest.txt"
    if [ ! -f "$_mf" ]; then
        test_fail "$_label/manifest.txt: missing"
        return
    fi
    assert_eq "10" "$(wc -l < "$_mf" | tr -d ' ')" "$_label manifest lines"
    _n=0
    while IFS= read -r _line || [ -n "$_line" ]; do
        _n=$((_n + 1))
        _name=$(sed -n "${_n}p" "$test_tmp/manifest.names")
        if ! printf '%s\n' "$_line" | grep -Eq \
            "^[0-9a-f]{64}  [0-9]+  ${_name}\$"; then
            test_fail "$_label manifest line $_n: bad format or name"
            continue
        fi
        _sha=${_line%%  *}
        _rest=${_line#*  }
        _size=${_rest%%  *}
        _file="$_dir/$_name"
        if [ ! -f "$_file" ]; then
            test_fail "$_label manifest lists missing file: $_name"
            continue
        fi
        assert_eq "$_size" "$(stat -c %s "$_file")" \
            "$_label size of $_name"
        assert_eq "$_sha" "$(sha256sum "$_file" | cut -d' ' -f1)" \
            "$_label sha256 of $_name"
    done < "$_mf"
    assert_eq "10" "$_n" "$_label manifest lines parsed"

    awk '{print $1"  "$3}' "$_mf" > "$test_tmp/check.sha"
    if ! (CDPATH='' cd -- "$_dir" && sha256sum -c "$test_tmp/check.sha") \
        > "$test_tmp/check.out" 2>&1; then
        test_fail "$_label: sha256sum -c failed"
        cat "$test_tmp/check.out" >&2
    fi
}

br_epoch=
if [ -f "$repo_dir/vendor/buildroot/Makefile" ]; then
    br_epoch=$(sed -n 's/^BR2_VERSION_EPOCH *= *//p' \
        "$repo_dir/vendor/buildroot/Makefile" | head -n 1)
fi

release_dirs="$test_tmp/releases"
: > "$release_dirs"
if [ -d "$releases" ]; then
    for dir in "$releases"/*; do
        [ -d "$dir" ] || continue
        case "${dir##*/}" in
            .*) continue ;;
        esac
        printf '%s\n' "$dir" >> "$release_dirs"
    done
fi

if [ ! -f "$manifest" ] || [ ! -s "$release_dirs" ]; then
    echo "test-artifacts: no complete build in out/, skipped"
    exit 0
fi

# 1. out/images holds only the Buildroot-built delivery inputs.
if [ ! -d "$images" ]; then
    test_fail "out/images: missing"
else
    assert_eq "$expected_images" "$(list_entries "$images")" "images entries"
    for name in bzImage rootfs.erofs keel-install keel-update; do
        assert_regular "$images/$name" "images/$name"
    done
    assert_not_exists "$images/rootfs.cpio" \
        "images must not contain rootfs.cpio"
fi

# 2. out/payload holds exactly the 12 self-contained delivery files.
assert_layout "$payload" "payload"
check_manifest "$payload" "payload"
current_build_id=$(sha256sum "$manifest" | cut -c1-12)

for name in bzImage rootfs.erofs keel-install; do
    if [ "$payload/$name" -ef "$images/$name" ]; then
        test_fail "payload/$name: hardlinked to out/images"
    fi
done

# 3-8. Every release is self-consistent. Exactly one (the current build) is
# hardlinked to the current payload; archived releases keep their own inodes.
current_count=0
while IFS= read -r release; do
    rname=${release##*/}
    assert_layout "$release" "releases/$rname"
    check_manifest "$release" "releases/$rname"

    if ! printf '%s\n' "$rname" | grep -Eq \
        '^[0-9]{4}-[0-9]{2}-[0-9]{2}-([0-9a-f]{7,}|unknown)(-dirty)?(-[0-9a-f]{12})?$'; then
        test_fail "releases/$rname: directory name violates the id contract"
    fi
    for name in bzImage rootfs.erofs keel-install; do
        if [ "$release/$name" -ef "$images/$name" ]; then
            test_fail "releases/$rname/$name: hardlinked to out/images"
        fi
    done

    release_txt="$release/release.txt"
    if [ ! -f "$release_txt" ]; then
        test_fail "releases/$rname/release.txt: missing"
        continue
    fi
    seen=
    key_count=0
    build_id=
    version=
    commit=
    date=
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            *=*) ;;
            *)
                test_fail "releases/$rname/release.txt: not key=value"
                continue
                ;;
        esac
        key=${line%%=*}
        value=${line#*=}
        key_count=$((key_count + 1))
        case " $seen " in
            *" $key "*)
                test_fail "releases/$rname/release.txt: duplicate key: $key"
                ;;
        esac
        seen="$seen $key"
        case "$key" in
            build-id) build_id=$value ;;
            version) version=$value ;;
            commit) commit=$value ;;
            date) date=$value ;;
            *) test_fail "releases/$rname/release.txt: unexpected key: $key" ;;
        esac
    done < "$release_txt"
    assert_eq "4" "$key_count" "releases/$rname/release.txt keys"

    if ! printf '%s\n' "$build_id" | grep -Eq '^[0-9a-f]{12}$'; then
        test_fail "releases/$rname: build-id is not 12 lowercase hex"
    fi
    assert_eq "$(sha256sum "$release/manifest.txt" | cut -c1-12)" "$build_id" \
        "releases/$rname: build-id"
    [ -n "$version" ] || test_fail "releases/$rname: version is empty"
    if ! printf '%s\n' "$commit" | grep -Eq '^([0-9a-f]{7}|unknown)$'; then
        test_fail "releases/$rname: commit is neither 7 hex nor unknown"
    fi
    if ! printf '%s\n' "$date" | grep -Eq \
        '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'; then
        test_fail "releases/$rname: date is not UTC ISO-8601"
    fi
    case "$date" in
        2025-02-19T*)
            test_fail "releases/$rname: date is the Buildroot release date"
            ;;
    esac
    if [ -n "$br_epoch" ]; then
        release_epoch=$(date -u -d "$date" +%s 2>/dev/null || true)
        if [ "$release_epoch" = "$br_epoch" ]; then
            test_fail "releases/$rname: date is the Buildroot epoch"
        fi
    fi

    linked=1
    for name in $payload_names; do
        if ! [ "$release/$name" -ef "$payload/$name" ]; then
            linked=0
            break
        fi
    done
    if [ "$linked" -eq 1 ]; then
        current_count=$((current_count + 1))
        assert_eq "$current_build_id" "$build_id" \
            "releases/$rname: current build-id"
        if ! cmp -s "$manifest" "$release/manifest.txt"; then
            test_fail "releases/$rname/manifest.txt: differs from payload"
        fi
    fi
done < "$release_dirs"

assert_eq "1" "$current_count" \
    "exactly one release hardlinked to the current payload"

test_finish test-artifacts
