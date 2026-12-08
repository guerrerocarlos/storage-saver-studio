#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
source scripts/version.sh
if [[ "$#" != 1 ]]; then
    echo "Usage: $0 MAJOR.MINOR.PATCH" >&2
    exit 2
fi
new="$1"
old="$(read_version VERSION)"
if ! version_is_newer "$new" "$old"; then
    echo "Version must increase from $old (MAJOR.MINOR.PATCH)." >&2
    exit 1
fi
if git rev-parse -q --verify "refs/tags/v$new" >/dev/null; then
    echo "Tag v$new already exists." >&2
    exit 1
fi
base="$(git log -1 --format=%H -- VERSION)"
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
{
    printf '# Changelog\n\n## [%s] - %s\n\n' "$new" "$(date -u +%F)"
    if [[ -n "$base" ]]; then
        git log --no-merges --reverse --format='- %s (%h)' "$base..HEAD"
    else
        git log --no-merges --reverse --format='- %s (%h)' HEAD
    fi
    printf '\n'
    # Keep older entries intact.
    sed '1d' CHANGELOG.md | sed '1{/^$/d;}'
} > "$tmp"
mv "$tmp" CHANGELOG.md
printf '%s\n' "$new" > VERSION
echo "Bumped $old to $new and updated CHANGELOG.md."
echo "Review the changelog, then commit and push to main to publish the release."
