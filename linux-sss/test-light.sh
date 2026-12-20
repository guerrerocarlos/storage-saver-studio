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
for option in "--kernel" "--metadata-process" "--backend" "--jpeg-encoder"; do
  if "$cli" "$option" invalid --preset "$tmp/hdr.json" --source "$tmp/input.CR3" --out "$tmp/options" --threads 1 >"$tmp/stdout" 2>"$tmp/stderr"; then
    echo "Invalid option unexpectedly accepted" >&2; exit 1
  fi
  test ! -e "$tmp/options"
done
if "$cli" --backend cuda --kernel exact --preset "$tmp/hdr.json" --source "$tmp/input.CR3" --out "$tmp/conflict" --threads 1 >"$tmp/stdout" 2>"$tmp/stderr"; then
  echo "CUDA unexpectedly accepted the CPU-only exact kernel" >&2; exit 1
fi
grep -q 'CUDA requires --kernel fused' "$tmp/stderr"
test ! -e "$tmp/conflict"
# A malformed DNG must reach LibRaw, not be rejected by the extension allowlist.
printf '{"output_selection":"jpeg_sdr"}\n' > "$tmp/sdr.json"
touch "$tmp/input.DNG"
if "$cli" --preset "$tmp/sdr.json" --source "$tmp/input.DNG" --out "$tmp/dng" --threads 1 >"$tmp/stdout" 2>"$tmp/stderr"; then
  echo "Invalid DNG unexpectedly rendered" >&2; exit 1
fi
if grep -q 'accepts CR2/CR3' "$tmp/stderr"; then
  echo "DNG extension unexpectedly rejected" >&2; exit 1
fi
mkdir "$tmp/.sss"
cp "$tmp/hdr.json" "$tmp/.sss/default.sss.json"
if "$cli" --source "$tmp/input.CR3" --out "$tmp/folder-default" --threads 1 >"$tmp/stdout" 2>"$tmp/stderr"; then
  echo "Invalid default unexpectedly accepted" >&2; exit 1
fi
grep -q 'only SDR JPEG' "$tmp/stderr"
if "$cli" --preset "$tmp/sdr.json" --source "$tmp/input.CR3" --out "$tmp/explicit-default" --threads 1 >"$tmp/stdout" 2>"$tmp/stderr"; then
  echo "Invalid input unexpectedly rendered" >&2; exit 1
fi
if grep -q 'only SDR JPEG' "$tmp/stderr"; then
  echo "Explicit preset did not override folder default" >&2; exit 1
fi
echo "Light SDR format, DNG input, folder defaults and option guards passed"
