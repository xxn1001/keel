#!/bin/sh
# Check that relative links in Markdown files resolve.
#
# Only relative links are checked. Absolute URLs, mail links and pure anchors
# are skipped. Fragments (#section) are stripped before resolving, because a
# heading rename is not a broken file.
set -eu

roots=${1:-docs}
if [ ! -d "$roots" ]; then
    echo "check-links: no such directory: $roots" >&2
    exit 2
fi

broken=0
checked=0

find "$roots" -name '*.md' -type f | sort | while IFS= read -r file; do
    dir=$(dirname "$file")
    # Print one link target per line.
    grep -o '](\([^)[:space:]]*\))' "$file" 2>/dev/null |
        sed 's/^](//; s/)$//' |
        while IFS= read -r target; do
            case "$target" in
                http://*|https://*|mailto:*|'#'*|'') continue ;;
            esac
            path=${target%%#*}
            [ -n "$path" ] || continue
            if [ ! -e "$dir/$path" ]; then
                printf 'broken: %s -> %s\n' "$file" "$target"
                echo x >> "${TMPDIR:-/tmp}/keel-links.$$"
            fi
        done
done

if [ -f "${TMPDIR:-/tmp}/keel-links.$$" ]; then
    broken=$(wc -l < "${TMPDIR:-/tmp}/keel-links.$$")
    rm -f "${TMPDIR:-/tmp}/keel-links.$$"
    echo "check-links: $broken broken link(s)" >&2
    exit 1
fi

echo "check-links: ok"
