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
for option in "--kernel" "--metadata-process"; do
  if "$cli" "$option" invalid --preset "$tmp/hdr.json" --source "$tmp/input.CR3" --out "$tmp/options" --threads 1 >"$tmp/stdout" 2>"$tmp/stderr"; then
    echo "Invalid option unexpectedly accepted" >&2; exit 1
  fi
  test ! -e "$tmp/options"
done
echo "Light SDR format and option guards passed"
