#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./scripts/test-release-scripts.sh

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
PHOTO_LAB_NATIVE_BUILD_DIR="$tmp/native"
source macos-photo-lab/native/build-native.sh
cd macos-photo-lab
native_optimization=(-O)
if [[ "${SSS_HEADLESS_CI:-0}" == 1 ]]; then native_optimization=(-Onone -g); fi
swiftc -parse-as-library -swift-version 5 "${native_optimization[@]}" -target "$(uname -m)-apple-macosx15.0" VirtualPhotoCopy.swift ExportedPhotoImport.swift SettingsWriter.swift FilmstripSession.swift EditHistory.swift OriginalDates.swift EmbeddedRecipe.swift NativeWorker.swift AuxiliaryImage.swift PhotoSettings.swift CropGeometry.swift CurveMath.swift PhotoInfo.swift test_native_pipeline.swift "${native_flags[@]}" -o "$tmp/native_pipeline"
PHOTO_LAB_PROFILE="$root/profiles/manual-look-v1-experimental.json" "$tmp/native_pipeline"
run() {
  local name="$1"; shift
  swiftc -parse-as-library "$@" "test_${name}.swift" -o "$tmp/$name"
  "$tmp/$name"
}
run debounce PreviewDebouncer.swift
run latest_preview PreviewDebouncer.swift
run curve CurveMath.swift
run crop_geometry CropGeometry.swift
run history EditHistory.swift
run filmstrip VirtualPhotoCopy.swift FilmstripSession.swift EditHistory.swift
run export_session VirtualPhotoCopy.swift ExportSession.swift
run exported_photo_import OriginalDates.swift EmbeddedRecipe.swift VirtualPhotoCopy.swift ExportedPhotoImport.swift SettingsWriter.swift PhotoSettings.swift CropGeometry.swift CurveMath.swift FilmstripSession.swift EditHistory.swift
run comparison_shortcut ComparisonShortcut.swift
run browser_review_link BrowserReviewLink.swift
run camera_import CameraAFC.swift "${afc_flags[@]}" DeviceCopy.swift CameraImport.swift CameraSync.swift SourceCatalog.swift PhotoSettings.swift CropGeometry.swift CurveMath.swift VirtualPhotoCopy.swift AuxiliaryImage.swift OriginalDates.swift EmbeddedRecipe.swift NativeWorker.swift "${native_flags[@]}"
run source_catalog SourceCatalog.swift PhotoSettings.swift CropGeometry.swift CurveMath.swift FilmstripSession.swift VirtualPhotoCopy.swift EditHistory.swift
run ui_theme UITheme.swift
run app_updater UITheme.swift ApplicationsShortcut.swift AppUpdater.swift
run applications_shortcut ApplicationsShortcut.swift
run window_placement LaunchMaximized.swift
run preview_zoom PreviewZoom.swift ComparisonShortcut.swift
run reference_photo ReferencePhoto.swift FilmstripSession.swift EditHistory.swift VirtualPhotoCopy.swift
run preview_cache PreviewCache.swift
run vectorscope Vectorscope.swift
run photo_scopes UITheme.swift Vectorscope.swift PhotoScopes.swift
run format_settings PhotoSettings.swift CropGeometry.swift CurveMath.swift
run adaptive_slider_range AdaptiveSliderRange.swift
run settings_writer VirtualPhotoCopy.swift SettingsWriter.swift PhotoSettings.swift CropGeometry.swift CurveMath.swift FilmstripSession.swift EditHistory.swift
if [[ "${SSS_HEADLESS_CI:-0}" == 1 ]]; then
  echo 'Skipping window-server interaction tests on hosted headless CI (run locally with ./test.sh).'
else
  run crop_canvas UITheme.swift CropGeometry.swift CropEditor.swift
  run native_preview_view PreviewZoom.swift ComparisonShortcut.swift
  run selectable_slider UITheme.swift SelectableSlider.swift PreviewDebouncer.swift PreviewZoom.swift ComparisonShortcut.swift
  run flat_switch UITheme.swift FlatSwitch.swift
  run preview_notice UITheme.swift PreviewNotice.swift
  run photo_info_panel UITheme.swift PhotoInfo.swift PhotoInfoPanel.swift OriginalDates.swift EmbeddedRecipe.swift PhotoSettings.swift CropGeometry.swift CurveMath.swift
  run encoder_checkbox UITheme.swift EncoderCheckbox.swift PhotoSettings.swift CropGeometry.swift CurveMath.swift
  run slider_hit_regions SliderHitRegions.swift
  run window_file_drop WindowFileDrop.swift
  run native_filmstrip UITheme.swift NativeFilmstrip.swift FilmstripSession.swift EditHistory.swift VirtualPhotoCopy.swift PreviewDebouncer.swift SliderHitRegions.swift
fi
