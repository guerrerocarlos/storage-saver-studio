#!/usr/bin/env bash
set -euo pipefail
cli="$(realpath "$1")"
here="$(cd "$(dirname "$0")" && pwd)"
"$here/test.sh" "$cli"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
printf '{"output_selection":"jpeg_hdr"}\n' > "$tmp/hdr.json"
touch "$tmp/input.CR3"
if "$cli" --preset "$tmp/hdr.json" --source "$tmp/input.CR3" --out "$tmp/hdr" --threads 1 >"$tmp/stdout" 2>"$tmp/stderr"; then
  echo "HDR unexpectedly accepted" >&2; exit 1
fi
grep -q 'only SDR JPEG' "$tmp/stderr"
echo "Light SDR format guard passed"
