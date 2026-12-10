#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$HOME/Applications/Storage Saver Studio.app}"
source "$root/scripts/version.sh"
version="$(read_version "$root/VERSION")"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$root/profiles/manual-look-v1-experimental.json" "$app/Contents/Resources/"
[[ ! -f "$app/Contents/Resources/repo-path.txt" ]] || unlink "$app/Contents/Resources/repo-path.txt"

source "$root/macos-photo-lab/native/build-native.sh"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>StorageSaverStudio</string>
<key>CFBundleIdentifier</key><string>com.ssphoto.lab</string>
<key>CFBundleName</key><string>Storage Saver Studio</string>
<key>CFBundleDisplayName</key><string>Storage Saver Studio</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>com.ssphoto.lab.review</string><key>CFBundleURLSchemes</key><array><string>sss</string></array></dict></array>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>com.ssphoto.lab.settings</string>
<key>UTTypeDescription</key><string>Storage Saver Studio Settings Folder</string>
<key>UTTypeConformsTo</key><array><string>public.directory</string></array>
<key>UTTypeTagSpecification</key><dict>
<key>public.filename-extension</key><array><string>photolab</string></array>
</dict>
</dict></array>
</dict></plist>
PLIST
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $version" "$app/Contents/Info.plist"

swiftc -parse-as-library -swift-version 5 -O -target "$(uname -m)-apple-macosx15.0" -framework SwiftUI -framework AppKit "$root/macos-photo-lab/PhotoLab.swift" "$root/macos-photo-lab/BrowserReviewLink.swift" "$root/macos-photo-lab/ComparisonShortcut.swift" "$root/macos-photo-lab/PreviewZoom.swift" "$root/macos-photo-lab/ReferencePhoto.swift" "$root/macos-photo-lab/PreviewCache.swift" "$root/macos-photo-lab/Vectorscope.swift" "$root/macos-photo-lab/PhotoScopes.swift" "$root/macos-photo-lab/LaunchMaximized.swift" "$root/macos-photo-lab/PhotoSettings.swift" "$root/macos-photo-lab/CropGeometry.swift" "$root/macos-photo-lab/CropEditor.swift" "$root/macos-photo-lab/CurveMath.swift" "$root/macos-photo-lab/EditHistory.swift" "$root/macos-photo-lab/FilmstripSession.swift" "$root/macos-photo-lab/NativeFilmstrip.swift" "$root/macos-photo-lab/ExportSession.swift" "$root/macos-photo-lab/ExportedPhotoImport.swift" "$root/macos-photo-lab/PreviewDebouncer.swift" "$root/macos-photo-lab/SliderHitRegions.swift" "$root/macos-photo-lab/SelectableSlider.swift" "$root/macos-photo-lab/EncoderCheckbox.swift" "$root/macos-photo-lab/SettingsWriter.swift" "$root/macos-photo-lab/VirtualPhotoCopy.swift" "$root/macos-photo-lab/NativeWorker.swift" "$root/macos-photo-lab/AuxiliaryImage.swift" "$root/macos-photo-lab/AuxiliaryMapInspector.swift" "${native_flags[@]}" -o "$app/Contents/MacOS/StorageSaverStudio"
swiftc -parse-as-library -swift-version 5 -O -target "$(uname -m)-apple-macosx15.0" "$root/macos-photo-lab/VirtualPhotoCopy.swift" "$root/macos-photo-lab/NativeWorker.swift" "$root/macos-photo-lab/AuxiliaryImage.swift" "$root/macos-photo-lab/CropGeometry.swift" "$root/macos-photo-lab/PhotoLabCLI.swift" "${native_flags[@]}" -o "$app/Contents/MacOS/storage-saver-studio-cli"
ln -sf storage-saver-studio-cli "$app/Contents/MacOS/sss-cli"
"$root/macos-photo-lab/native/bundle-libraries.sh" "$app" "$root/.deps/build"
codesign --force --sign - "$app"
echo "$app"
