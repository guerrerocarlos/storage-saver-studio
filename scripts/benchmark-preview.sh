#!/bin/bash
# Builds the same optimized native worker as the application.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
PHOTO_LAB_NATIVE_BUILD_DIR="$tmp/native"
source macos-photo-lab/native/build-native.sh
swiftc -parse-as-library -swift-version 5 -O -target "$(uname -m)-apple-macosx15.0" \
  macos-photo-lab/{VirtualPhotoCopy,NativeWorker,AuxiliaryImage,PhotoSettings,CropGeometry,CurveMath}.swift \
  scripts/benchmark_preview.swift "${native_flags[@]}" -o "$tmp/benchmark"
PHOTO_LAB_PROFILE="$root/profiles/manual-look-v1-experimental.json" "$tmp/benchmark" "$@"
