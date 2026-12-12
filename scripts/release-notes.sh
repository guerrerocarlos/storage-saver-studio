#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
source scripts/version.sh
version="$(read_version VERSION)"
base="${1:-}"
printf '# Storage Saver Studio %s\n\n' "$version"
section="$(awk -v v="$version" '
    /^## \[/ {
        if (found) exit
        if (index($0, "## [" v "]") == 1) { found=1; next }
    }
    found {print}
' CHANGELOG.md)"
if [[ -n "$section" ]]; then
    printf '%s\n' "$section"
else
    echo '## Changes'
    if [[ -n "$base" ]]; then
        git log --no-merges --reverse --format='- %s (%h)' "$base..HEAD"
    else
        git log --no-merges --reverse --format='- %s (%h)' HEAD
    fi
fi
printf '\n## Installation\n\n'
printf '%s\n' 'Download the macOS arm64 DMG for Apple Silicon. Open it and drag Storage Saver Studio into Applications. macOS 15 or later is required. These builds use local ad-hoc signing and are not Apple-notarized.'
printf '\nOn Debian or Ubuntu, install the Linux package with `sudo apt install ./StorageSaverStudio-%s-linux-all.deb` to include the Qt WebEngine dependencies. Launch Storage Saver Studio from the applications menu.\n' "$version"
printf '\nExisting settings, carousel entries, and .photolab.json sidecars remain compatible.\n'
