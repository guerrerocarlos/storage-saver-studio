#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
.venv/bin/python macos-photo-lab/test_worker.py
cd macos-photo-lab
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
run() {
  local name="$1"; shift
  swiftc -parse-as-library "$@" "test_${name}.swift" -o "$tmp/$name"
  "$tmp/$name"
}
run curve CurveMath.swift
run history EditHistory.swift
run debounce PreviewDebouncer.swift
run format_settings PhotoSettings.swift CurveMath.swift
run settings_writer SettingsWriter.swift PhotoSettings.swift CurveMath.swift
run selectable_slider SelectableSlider.swift
run slider_hit_regions SliderHitRegions.swift
