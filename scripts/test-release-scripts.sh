#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/scripts/version.sh"
valid_version 1.0.0
version_is_newer 1.1.0 1.0.99
version_is_newer 2.0.0 1.99.99
! valid_version 1.01.0
! valid_version 1.0
! version_is_newer 1.0.0 1.0.0
! version_is_newer 1.0.0 1.0.1

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/scripts"
cp "$root/scripts/"{version,bump-version,release-notes}.sh "$tmp/scripts/"
cd "$tmp"
git init -q
git config user.name 'Release test'
git config user.email 'release-test@example.invalid'
printf '1.0.0\n' > VERSION
printf '# Changelog\n\n## [1.0.0] - 2026-01-01\n\n- Initial version\n' > CHANGELOG.md
git add . && git commit -qm 'Initial version'
touch example.txt
git add example.txt && git commit -qm 'Improve preview rendering'
./scripts/bump-version.sh 1.1.0
[[ "$(cat VERSION)" == 1.1.0 ]]
grep -F '## [1.1.0]' CHANGELOG.md
grep -F 'Improve preview rendering' CHANGELOG.md
grep -F '## [1.0.0]' CHANGELOG.md
./scripts/release-notes.sh > notes.md
grep -F 'Storage Saver Studio 1.1.0' notes.md
grep -F 'Improve preview rendering' notes.md
! ./scripts/bump-version.sh 1.0.0
! ./scripts/bump-version.sh 1.1.0
echo 'Version bump, changelog and generated release notes verified'
