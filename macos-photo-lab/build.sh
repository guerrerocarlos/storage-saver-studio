#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$HOME/Applications/Photo Lab.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
printf '%s\n' "$root" > "$app/Contents/Resources/repo-path.txt"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PhotoLab</string>
<key>CFBundleIdentifier</key><string>com.ssphoto.lab</string>
<key>CFBundleName</key><string>Photo Lab</string>
<key>CFBundleDisplayName</key><string>Photo Lab</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
swiftc -parse-as-library -swift-version 5 -O -target "$(uname -m)-apple-macosx15.0" -framework SwiftUI -framework AppKit "$root/macos-photo-lab/PhotoLab.swift" "$root/macos-photo-lab/PhotoSettings.swift" "$root/macos-photo-lab/CurveMath.swift" "$root/macos-photo-lab/EditHistory.swift" "$root/macos-photo-lab/PreviewDebouncer.swift" "$root/macos-photo-lab/SliderHitRegions.swift" "$root/macos-photo-lab/SelectableSlider.swift" "$root/macos-photo-lab/SettingsWriter.swift" -o "$app/Contents/MacOS/PhotoLab"
# Keep the selected-variant Apple HDR HEIC helper in sync with the worker.
helper="$root/.deps/benchmark_hdr_heic"
if [[ ! -x "$helper" || "$root/scripts/benchmark_hdr_heic.swift" -nt "$helper" ]]; then
    mkdir -p "$(dirname "$helper")"
    xcrun swiftc -O "$root/scripts/benchmark_hdr_heic.swift" -o "$helper"
fi
codesign --force --sign - "$app"
echo "$app"
