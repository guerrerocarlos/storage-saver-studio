#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -parse-as-library -O macos-photo-lab/{FilmstripSession,VirtualPhotoCopy,EditHistory}.swift \
  scripts/benchmark_filmstrip.swift -o "$tmp/benchmark"
"$tmp/benchmark"
