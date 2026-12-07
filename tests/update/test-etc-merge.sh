#!/bin/sh
# /etc three-way merge checks for keel-update. No root, no block devices.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$test_dir/../initrd/lib.sh"

: "${KEEL_UPDATE_BIN:?KEEL_UPDATE_BIN is required}"

test_tmp="${TMPDIR:-/tmp}/keel-test-etc-merge.$$"
old="$test_tmp/old"
new="$test_tmp/new"
live="$test_tmp/live"
state="$test_tmp/state"
out_file="$test_tmp/stdout"
err_file="$test_tmp/stderr"
test_status=0
test_out=
test_err=
case_failures=0

trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM
mkdir -p "$test_tmp"

reset_tree() {
    rm -rf "$old" "$new" "$live" "$state"
    mkdir -p "$old" "$new" "$live" "$state"
}

run_merge() {
    test_status=0
    if "$KEEL_UPDATE_BIN" etc-merge "$@" >"$out_file" 2>"$err_file"; then
        test_status=0
    else
        test_status=$?
    fi
    test_out=$(cat "$out_file")
    test_err=$(cat "$err_file")
}

merge_here() {
    run_merge --old "$old" --new "$new" --live "$live" \
        --state-dir "$state" "$@"
}

tree_sum() {
    _tree=$1
    (
        cd "$_tree" || exit 1
        find . -mindepth 1 -print | LC_ALL=C sort | while IFS= read -r _p; do
            if [ -L "$_p" ]; then
                printf 'l %s %s\n' "$_p" "$(readlink "$_p")"
            elif [ -d "$_p" ]; then
                printf 'd %s %s\n' "$_p" "$(stat -c %a "$_p")"
            elif [ -f "$_p" ]; then
                printf 'f %s %s %s\n' "$_p" "$(stat -c %a "$_p")" \
                    "$(sha256sum "$_p" | cut -d' ' -f1)"
            else
                printf 'o %s\n' "$_p"
            fi
        done
    )
}

assert_log() {
    if ! awk -v action="$1" -v path="$2" \
        '$2 == action && $3 == path { found = 1 } END { exit !found }' \
        "$state/merge.log"; then
        test_fail "log has no '$1 $2' line: $(cat "$state/merge.log")"
    fi
}

assert_no_log() {
    if [ ! -f "$state/merge.log" ]; then
        return 0
    fi
    if awk -v action="$1" -v path="$2" \
        '$2 == action && $3 == path { found = 1 } END { exit !found }' \
        "$state/merge.log"; then
        test_fail "log has unexpected '$1 $2' line: $(cat "$state/merge.log")"
    fi
}

assert_no_plan() {
    case "$test_out" in
        *"plan: $1 $2"*)
            test_fail "dry-run printed an unexpected plan: $1 $2"
            ;;
    esac
}

case_start() {
    case_name=$1
    case_failures=$TEST_FAILURES
    echo "$case_name"
}

case_done() {
    if [ "$TEST_FAILURES" -eq "$case_failures" ]; then
        echo "  ok"
    else
        echo "  FAILED"
    fi
}

# 1. The four main rules in one tree.
case_start "1. main rules"
reset_tree
printf 'same\n' > "$old/same"
cp "$old/same" "$new/same"
cp "$old/same" "$live/same"
printf 'old\n' > "$old/update"
printf 'new\n' > "$new/update"
cp "$old/update" "$live/update"
printf 'factory\n' > "$old/keep"
cp "$old/keep" "$new/keep"
printf 'user\n' > "$live/keep"
printf 'factory\n' > "$old/conflict"
printf 'default\n' > "$new/conflict"
printf 'user\n' > "$live/conflict"
merge_here
assert_status 0 "$test_status" "main rules status ($test_err)"
assert_eq "same" "$(cat "$live/same")" "main rules: same unchanged"
assert_eq "new" "$(cat "$live/update")" "main rules: update applied"
assert_eq "user" "$(cat "$live/keep")" "main rules: keep user"
assert_eq "user" "$(cat "$live/conflict")" "main rules: conflict keeps C"
assert_eq "default" "$(cat "$state/etc-conflicts/conflict")" \
    "main rules: conflict saved B"
assert_no_log keep same
assert_log update update
assert_log keep keep
assert_log conflict conflict
case_done

# 2. A file only the user has is never touched.
case_start "2. user-only file"
reset_tree
printf 'user\n' > "$live/user.conf"
merge_here
assert_status 0 "$test_status" "user-only status ($test_err)"
assert_eq "user" "$(cat "$live/user.conf")" "user-only: kept"
assert_no_log keep user.conf
assert_not_exists "$state/merge.log" "user-only: log created"
assert_not_exists "$state/etc-conflicts" "user-only: conflicts created"
case_done

# 3. A new default with no baseline entry and no live entry is installed.
case_start "3. new default"
reset_tree
printf 'new\n' > "$new/new.conf"
chmod 0600 "$new/new.conf"
mkdir -p "$new/newdir"
chmod 0700 "$new/newdir"
printf 'nested\n' > "$new/newdir/f"
chmod 0640 "$new/newdir/f"
printf 'equal\n' > "$new/present.conf"
cp "$new/present.conf" "$live/present.conf"
merge_here
assert_status 0 "$test_status" "new default status ($test_err)"
assert_eq "new" "$(cat "$live/new.conf")" "new default: copied"
assert_eq "600" "$(stat -c %a "$live/new.conf")" \
    "new default: file mode preserved"
assert_eq "700" "$(stat -c %a "$live/newdir")" \
    "new default: directory mode preserved"
assert_eq "640" "$(stat -c %a "$live/newdir/f")" \
    "new default: nested file mode preserved"
assert_eq "equal" "$(cat "$live/present.conf")" \
    "new default: already-equal file kept"
assert_log update new.conf
assert_log update newdir
assert_no_log keep present.conf
assert_no_log update present.conf
case_done

# 4. An unchanged baseline entry removed from B is deleted from C.
case_start "4. delete"
reset_tree
printf 'old\n' > "$old/removed"
cp "$old/removed" "$live/removed"
merge_here
assert_status 0 "$test_status" "delete status ($test_err)"
assert_not_exists "$live/removed" "delete: C entry remains"
assert_log delete removed
case_done

# 5. A user-modified removed entry is kept.
case_start "5. no delete"
reset_tree
printf 'old\n' > "$old/removed"
printf 'user\n' > "$live/removed"
merge_here
assert_status 0 "$test_status" "no delete status ($test_err)"
assert_eq "user" "$(cat "$live/removed")" "no delete: kept user content"
assert_log keep removed
case_done

# 6. A whole unchanged directory is deleted; a user addition prevents it.
case_start "6. directory delete"
reset_tree
mkdir -p "$old/dir/sub" "$live/dir/sub"
printf 'x\n' > "$old/dir/sub/x"
cp "$old/dir/sub/x" "$live/dir/sub/x"
merge_here
assert_status 0 "$test_status" "directory delete status ($test_err)"
assert_not_exists "$live/dir" "directory delete: tree remains"
assert_log delete dir

reset_tree
mkdir -p "$old/dir/sub" "$live/dir/sub"
printf 'x\n' > "$old/dir/sub/x"
cp "$old/dir/sub/x" "$live/dir/sub/x"
printf 'user\n' > "$live/dir/user"
merge_here
assert_status 0 "$test_status" "directory keep status ($test_err)"
assert_eq "x" "$(cat "$live/dir/sub/x")" \
    "directory keep: changed tree kept"
assert_eq "user" "$(cat "$live/dir/user")" \
    "directory keep: user file kept"
assert_log keep dir
case_done

# 7. Symlinks compare targets; a link-to-file type change is a conflict.
case_start "7. symlinks"
reset_tree
ln -s x "$old/link"
ln -s y "$new/link"
ln -s x "$live/link"
ln -s x "$old/type"
printf 'file\n' > "$new/type"
ln -s x "$live/type"
merge_here
assert_status 0 "$test_status" "symlink status ($test_err)"
assert_link_target "$live/link" y "symlink update: target changed"
assert_log update link
assert_link_target "$live/type" x "type conflict: link remains"
assert_eq "file" "$(cat "$state/etc-conflicts/type")" \
    "type conflict: file saved"
assert_log conflict type
case_done

# 8. A missing old baseline skips the merge and leaves C untouched.
case_start "8. old missing"
reset_tree
rm -rf "$old"
printf 'user\n' > "$live/user.conf"
live_before=$(tree_sum "$live")
merge_here
assert_status 0 "$test_status" "old missing status ($test_err)"
assert_eq "$live_before" "$(tree_sum "$live")" "old missing: C changed"
assert_log skip "$old"
assert_not_exists "$state/etc-conflicts" "old missing: conflicts created"

# The old-root skip comes before new/live validation.
run_merge --old "$old" --new "$test_tmp/no-new" \
    --live "$test_tmp/no-live" --state-dir "$state"
assert_status 0 "$test_status" \
    "old missing with invalid new/live status ($test_err)"
assert_eq "$live_before" "$(tree_sum "$live")" \
    "old missing with invalid new/live: C changed"
assert_log skip "$old"
case_done

# 9. A second identical run changes neither C nor conflicts and logs no
# mutation; the first run already recorded the conflict.
case_start "9. idempotency"
reset_tree
printf 'old\n' > "$old/update"
printf 'new\n' > "$new/update"
cp "$old/update" "$live/update"
printf 'old\n' > "$old/delete"
cp "$old/delete" "$live/delete"
printf 'factory\n' > "$old/keep"
cp "$old/keep" "$new/keep"
printf 'user\n' > "$live/keep"
printf 'factory\n' > "$old/conflict"
printf 'default\n' > "$new/conflict"
printf 'user\n' > "$live/conflict"
merge_here
assert_status 0 "$test_status" "idempotency first status ($test_err)"
assert_eq "new" "$(cat "$live/update")" "idempotency: update applied"
assert_not_exists "$live/delete" "idempotency: delete applied"
assert_eq "user" "$(cat "$live/keep")" "idempotency: keep preserved"
assert_eq "user" "$(cat "$live/conflict")" \
    "idempotency: conflict keeps C"
assert_eq "default" "$(cat "$state/etc-conflicts/conflict")" \
    "idempotency: conflict saved B"
assert_log update update
assert_log delete delete
assert_log keep keep
assert_log conflict conflict
live_before=$(tree_sum "$live")
conflicts_before=$(tree_sum "$state/etc-conflicts")
log_before=$(wc -l < "$state/merge.log")
merge_here
assert_status 0 "$test_status" "idempotency second status ($test_err)"
assert_eq "$live_before" "$(tree_sum "$live")" \
    "idempotency: C changed on the second run"
assert_eq "$conflicts_before" "$(tree_sum "$state/etc-conflicts")" \
    "idempotency: conflicts changed on the second run"
if tail -n +$((log_before + 1)) "$state/merge.log" | \
    awk '$2 == "update" || $2 == "delete" || $2 == "conflict" {
        found = 1
    } END { exit !found }'; then
    test_fail "idempotency: second run logged a mutation: $(cat "$err_file")"
fi
case_done

# 10. Dry-run prints the plan and changes nothing at all.
case_start "10. dry-run"
reset_tree
printf 'old\n' > "$old/update"
printf 'new\n' > "$new/update"
cp "$old/update" "$live/update"
printf 'old\n' > "$old/delete"
cp "$old/delete" "$live/delete"
printf 'factory\n' > "$old/conflict"
printf 'default\n' > "$new/conflict"
printf 'user\n' > "$live/conflict"
printf 'new\n' > "$new/new.conf"
printf 'same\n' > "$old/same"
cp "$old/same" "$new/same"
cp "$old/same" "$live/same"
live_before=$(tree_sum "$live")
state_before=$(tree_sum "$state")
merge_here --dry-run
assert_status 0 "$test_status" "dry-run status ($test_err)"
assert_contains "$test_out" "plan: update update" "dry-run: update plan"
assert_contains "$test_out" "plan: delete delete" "dry-run: delete plan"
assert_contains "$test_out" "plan: conflict conflict" "dry-run: conflict plan"
assert_contains "$test_out" "plan: update new.conf" \
    "dry-run: new default plan"
assert_no_plan keep same
assert_no_plan update same
assert_eq "$live_before" "$(tree_sum "$live")" "dry-run: C changed"
assert_eq "$state_before" "$(tree_sum "$state")" "dry-run: state changed"
assert_not_exists "$state/merge.log" "dry-run: log created"
assert_not_exists "$state/etc-conflicts" "dry-run: conflicts created"
case_done

# 11. One byte changed in C on a path B also changed is a conflict.
case_start "11. mutant conflict"
reset_tree
printf 'base\n' > "$old/mut"
printf 'new\n' > "$new/mut"
printf 'basf\n' > "$live/mut"
merge_here
assert_status 0 "$test_status" "mutant status ($test_err)"
assert_eq "basf" "$(cat "$live/mut")" "mutant: C unchanged"
assert_eq "new" "$(cat "$state/etc-conflicts/mut")" \
    "mutant: B saved to conflicts"
assert_log conflict mut
case_done

# 12. An A->B type change conflicts at the node and saves the whole B node.
case_start "12. A->B type conflict"
reset_tree
printf 'a\n' > "$old/t"
mkdir -p "$new/t" "$live/t"
printf '1\n' > "$new/t/f1"
printf '2\n' > "$new/t/f2"
cp "$new/t/f1" "$live/t/f1"
cp "$new/t/f2" "$live/t/f2"
live_before=$(tree_sum "$live")
merge_here
assert_status 0 "$test_status" "file->dir equal status ($test_err)"
assert_eq "$live_before" "$(tree_sum "$live")" \
    "file->dir equal: C changed"
assert_eq "$(tree_sum "$new/t")" "$(tree_sum "$state/etc-conflicts/t")" \
    "file->dir equal: B tree saved"
assert_log conflict t
assert_no_log update t/f1
assert_no_log update t/f2

reset_tree
printf 'a\n' > "$old/t"
mkdir -p "$new/t" "$live/t"
printf '1\n' > "$new/t/f1"
printf '2\n' > "$new/t/f2"
printf 'user\n' > "$live/t/f1"
printf 'mine\n' > "$live/t/mine"
live_before=$(tree_sum "$live")
merge_here
assert_status 0 "$test_status" "file->dir divergent status ($test_err)"
assert_eq "$live_before" "$(tree_sum "$live")" \
    "file->dir divergent: C changed"
assert_not_exists "$live/t/f2" "file->dir divergent: B-only file added"
assert_eq "$(tree_sum "$new/t")" "$(tree_sum "$state/etc-conflicts/t")" \
    "file->dir divergent: B tree saved"
assert_log conflict t

reset_tree
mkdir -p "$old/t"
printf 'old\n' > "$old/t/x"
printf 'b\n' > "$new/t"
cp "$new/t" "$live/t"
live_before=$(tree_sum "$live")
merge_here
assert_status 0 "$test_status" "dir->file equal status ($test_err)"
assert_eq "$live_before" "$(tree_sum "$live")" \
    "dir->file equal: C changed"
assert_eq "b" "$(cat "$live/t")" "dir->file equal: C stays a file"
assert_eq "b" "$(cat "$state/etc-conflicts/t")" \
    "dir->file equal: B saved"
assert_log conflict t
case_done

# 13. C absent: only an A-absent path is copied from B; otherwise keep or
# conflict and leave C absent.
case_start "13. C absent"
reset_tree
printf 'same\n' > "$old/f"
cp "$old/f" "$new/f"
merge_here
assert_status 0 "$test_status" "C absent same file status ($test_err)"
assert_not_exists "$live/f" "C absent same file: recreated"
assert_log keep f
assert_not_exists "$state/etc-conflicts" \
    "C absent same file: conflicts created"

reset_tree
printf 'old\n' > "$old/f"
printf 'new\n' > "$new/f"
merge_here
assert_status 0 "$test_status" "C absent changed file status ($test_err)"
assert_not_exists "$live/f" "C absent changed file: recreated"
assert_eq "new" "$(cat "$state/etc-conflicts/f")" \
    "C absent changed file: B saved"
assert_log conflict f

reset_tree
mkdir -p "$old/dir" "$new/dir"
printf 'same\n' > "$old/dir/f"
cp "$old/dir/f" "$new/dir/f"
merge_here
assert_status 0 "$test_status" "C absent same dir status ($test_err)"
assert_not_exists "$live/dir" "C absent same dir: recreated"
assert_log keep dir
assert_not_exists "$state/etc-conflicts" \
    "C absent same dir: conflicts created"

reset_tree
mkdir -p "$old/dir" "$new/dir"
printf 'old\n' > "$old/dir/f"
printf 'new\n' > "$new/dir/f"
merge_here
assert_status 0 "$test_status" "C absent changed dir status ($test_err)"
assert_not_exists "$live/dir" "C absent changed dir: recreated"
assert_eq "new" "$(cat "$state/etc-conflicts/dir/f")" \
    "C absent changed dir: B tree saved"
assert_log conflict dir
case_done

test_finish test-etc-merge
