#!/usr/bin/env bash
set -euo pipefail
cli="$(realpath "$1")"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
"$cli" --help | grep -q 'Linux pilot'
printf '{"crop":{"angle":12}}\n' > "$tmp/crop.json"
printf '{"output_selection":"heic_adaptive"}\n' > "$tmp/heic.json"
printf '{}\n' > "$tmp/preset.json"
touch "$tmp/input.CR3" "$tmp/input.JPG"
mkdir "$tmp/existing"
fail() {
  if "$@" > "$tmp/stdout" 2> "$tmp/stderr"; then echo "Unexpected success" >&2; exit 1; fi
}
fail "$cli" --preset "$tmp/preset.json" --source "$tmp/input.CR3" --out "$tmp/existing"
grep -q 'already exists' "$tmp/stderr"
fail "$cli" --preset "$tmp/preset.json" --source "$tmp/input.CR3" "$tmp/input.CR3" --out "$tmp/duplicate"
grep -q 'duplicate source stem' "$tmp/stderr"
test ! -e "$tmp/duplicate"
fail "$cli" --preset "$tmp/preset.json" --source "$tmp/input.CR3" --out "$tmp/jobs" --jobs 13 --threads 1
test ! -e "$tmp/jobs"
fail "$cli" --preset "$tmp/crop.json" --source "$tmp/input.CR3" --out "$tmp/cropped"
grep -q 'identity crop' "$tmp/stderr"
fail "$cli" --preset "$tmp/heic.json" --source "$tmp/input.CR3" --out "$tmp/heic"
grep -q 'JPEG SDR/Ultra HDR only' "$tmp/stderr"
fail "$cli" --preset "$tmp/preset.json" --source "$tmp/input.JPG" --out "$tmp/jpeg"
grep -Eq 'CR2/CR3(/DNG)? only' "$tmp/stderr"
printf '{"processing_engine_version":2,"pipeline_preset":{}}\n' > "$tmp/future.json"
fail "$cli" --preset "$tmp/future.json" --source "$tmp/input.CR3" --out "$tmp/future"
grep -q 'Unsupported Studio processing engine version' "$tmp/stderr"
test ! -s "$tmp/input.CR3"
echo "Linux CLI guard and unsupported-input tests passed"
