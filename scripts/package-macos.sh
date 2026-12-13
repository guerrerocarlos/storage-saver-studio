#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/scripts/version.sh"
version="$(read_version "$root/VERSION")"
if [[ "$#" != 2 ]]; then
    echo "Usage: $0 PATH_TO_APP OUTPUT_DIRECTORY" >&2
    exit 2
fi
app="$1"
out="$2"
name="Storage Saver Studio"
executable="$app/Contents/MacOS/StorageSaverStudio"
[[ -d "$app" && -x "$executable" ]] || { echo "Missing built application: $app" >&2; exit 1; }
actual="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
[[ "$actual" == "$version" ]] || { echo "Bundle version $actual does not match VERSION $version" >&2; exit 1; }
arch="$(lipo -archs "$executable")"
[[ "$arch" == arm64 || "$arch" == x86_64 ]] || { echo "Unexpected architecture: $arch" >&2; exit 1; }
"$root/scripts/verify-macos-bundle.sh" "$app"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
dmg="$out/StorageSaverStudio-$version-macos-$arch.dmg"
[[ ! -e "$dmg" ]] || { echo "Installer already exists: $dmg" >&2; exit 1; }
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/$name.app"
# Homebrew can unpack this archive without mounting a DMG in its sandbox.
archive="$out/StorageSaverStudio-$version-macos-$arch.tar.gz"
[[ ! -e "$archive" ]] || { echo "Archive already exists: $archive" >&2; exit 1; }
COPYFILE_DISABLE=1 tar --no-mac-metadata --uid 0 --gid 0 --uname root --gname wheel \
  -czf "$archive" -C "$stage" "$name.app"
ln -s /Applications "$stage/Applications"
# Keep the payload self-contained and verify the compressed image.
hdiutil create -volname "$name $version" -srcfolder "$stage" -format UDZO -ov "$dmg"
hdiutil verify "$dmg"
echo "$dmg"
