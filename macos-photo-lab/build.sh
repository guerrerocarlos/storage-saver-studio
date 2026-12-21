#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$HOME/Applications/Storage Saver Studio.app}"
source "$root/scripts/version.sh"
version="$(read_version "$root/VERSION")"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$root/profiles/manual-look-v1-experimental.json" "$app/Contents/Resources/"
# Build a standard multiresolution macOS icon from the original artwork.
(
    icon_work="$(mktemp -d)"
    trap 'rm -rf "$icon_work"' EXIT
    iconset="$icon_work/AppIcon.iconset"
    mkdir "$iconset"
    for size in 16 32 128 256 512; do
        /usr/bin/sips -z "$size" "$size" "$root/macos-photo-lab/assets/AppIcon.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
        retina=$((size*2))
        /usr/bin/sips -z "$retina" "$retina" "$root/macos-photo-lab/assets/AppIcon.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
    done
    /usr/bin/iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
    # Xcode 26+ supports Icon Composer artwork, which avoids wrapping
    # the older .icns in a second system tile. Retain .icns for macOS 15
    # and for builds using only the older command-line developer tools.
    catalog="$app/Contents/Resources/Assets.car"
    [[ ! -f "$catalog" ]] || unlink "$catalog"
    if /usr/bin/xcrun --find actool >/dev/null 2>&1; then
        composer="$icon_work/AppIcon.icon"
        mkdir -p "$composer/Assets" "$icon_work/compiled"
        cp "$root/macos-photo-lab/assets/AppIcon.icon.json" "$composer/icon.json"
        cp "$iconset/icon_512x512@2x.png" "$composer/Assets/Projector.png"
        if /usr/bin/xcrun actool --compile "$icon_work/compiled" --platform macosx \
            --minimum-deployment-target 15.0 --app-icon AppIcon --target-device mac \
            --output-partial-info-plist "$icon_work/partial.plist" "$composer" >"$icon_work/actool.log" 2>&1 \
            && [[ -f "$icon_work/compiled/Assets.car" ]]; then
            cp "$icon_work/compiled/Assets.car" "$catalog"
        else
            echo "Icon Composer unavailable; using the legacy app icon." >&2
        fi
    fi
)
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
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>com.ssphoto.lab.review</string><key>CFBundleURLSchemes</key><array><string>sss</string></array></dict></array>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSRemovableVolumesUsageDescription</key><string>Browse photos on a connected USB camera and copy selected originals to your Mac.</string>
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
if [[ -f "$app/Contents/Resources/Assets.car" ]]; then
    /usr/libexec/PlistBuddy -c 'Add :CFBundleIconName string AppIcon' "$app/Contents/Info.plist"
fi

swiftc -parse-as-library -swift-version 5 -O -target "$(uname -m)-apple-macosx15.0" -framework SwiftUI -framework AppKit "$root/macos-photo-lab/PhotoLab.swift" "$root/macos-photo-lab/PhotoInfo.swift" "$root/macos-photo-lab/PhotoInfoPanel.swift" "$root/macos-photo-lab/DeviceCopy.swift" "$root/macos-photo-lab/CameraImport.swift" "$root/macos-photo-lab/CameraAFC.swift" "${afc_flags[@]}" "$root/macos-photo-lab/CameraSync.swift" "$root/macos-photo-lab/SourceCatalog.swift" "$root/macos-photo-lab/SourcePanel.swift" "$root/macos-photo-lab/ApplicationsShortcut.swift" "$root/macos-photo-lab/WindowFileDrop.swift" "$root/macos-photo-lab/UITheme.swift" "$root/macos-photo-lab/AdaptiveSliderRange.swift" "$root/macos-photo-lab/PreviewNotice.swift" "$root/macos-photo-lab/FlatSwitch.swift" "$root/macos-photo-lab/AppUpdater.swift" "$root/macos-photo-lab/BrowserReviewLink.swift" "$root/macos-photo-lab/ComparisonShortcut.swift" "$root/macos-photo-lab/PreviewZoom.swift" "$root/macos-photo-lab/ReferencePhoto.swift" "$root/macos-photo-lab/PreviewCache.swift" "$root/macos-photo-lab/Vectorscope.swift" "$root/macos-photo-lab/PhotoScopes.swift" "$root/macos-photo-lab/LaunchMaximized.swift" "$root/macos-photo-lab/PhotoSettings.swift" "$root/macos-photo-lab/CropGeometry.swift" "$root/macos-photo-lab/CropEditor.swift" "$root/macos-photo-lab/CurveMath.swift" "$root/macos-photo-lab/EditHistory.swift" "$root/macos-photo-lab/FilmstripSession.swift" "$root/macos-photo-lab/NativeFilmstrip.swift" "$root/macos-photo-lab/ExportSession.swift" "$root/macos-photo-lab/ExportedPhotoImport.swift" "$root/macos-photo-lab/PreviewDebouncer.swift" "$root/macos-photo-lab/SliderHitRegions.swift" "$root/macos-photo-lab/SelectableSlider.swift" "$root/macos-photo-lab/EncoderCheckbox.swift" "$root/macos-photo-lab/SettingsWriter.swift" "$root/macos-photo-lab/VirtualPhotoCopy.swift" "$root/macos-photo-lab/OriginalDates.swift" "$root/macos-photo-lab/EmbeddedRecipe.swift" "$root/macos-photo-lab/NativeWorker.swift" "$root/macos-photo-lab/AuxiliaryImage.swift" "$root/macos-photo-lab/AuxiliaryMapInspector.swift" "${native_flags[@]}" -o "$app/Contents/MacOS/StorageSaverStudio"
swiftc -parse-as-library -swift-version 5 -O -target "$(uname -m)-apple-macosx15.0" "$root/macos-photo-lab/VirtualPhotoCopy.swift" "$root/macos-photo-lab/OriginalDates.swift" "$root/macos-photo-lab/EmbeddedRecipe.swift" "$root/macos-photo-lab/NativeWorker.swift" "$root/macos-photo-lab/AuxiliaryImage.swift" "$root/macos-photo-lab/CropGeometry.swift" "$root/macos-photo-lab/PhotoSettings.swift" "$root/macos-photo-lab/CurveMath.swift" "$root/macos-photo-lab/SettingsWriter.swift" "$root/macos-photo-lab/FilmstripSession.swift" "$root/macos-photo-lab/EditHistory.swift" "$root/macos-photo-lab/PhotoLabCLI.swift" "${native_flags[@]}" -o "$app/Contents/MacOS/storage-saver-studio-cli"
ln -sf storage-saver-studio-cli "$app/Contents/MacOS/sss-cli"
"$root/macos-photo-lab/native/bundle-libraries.sh" "$app" "$root/.deps/build"
codesign --force --sign - "$app"
touch "$app"
echo "$app"
