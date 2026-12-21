#!/bin/bash
# Source from build.sh/test.sh; exposes native_flags for swiftc.
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
native_dir="$root/macos-photo-lab/native"
build_dir="${PHOTO_LAB_NATIVE_BUILD_DIR:-$root/.deps/native}"
mkdir -p "$build_dir"
raw="${PHOTO_LAB_LIBRAW_PREFIX:-$(brew --prefix libraw)}"
jpeg="${PHOTO_LAB_JPEG_PREFIX:-$(brew --prefix jpeg-turbo)}"
avif="${PHOTO_LAB_AVIF_PREFIX:-$(brew --prefix libavif)}"
uhdr="$root/.deps/build"
if [[ ! -f "$uhdr/libuhdr.dylib" || ! -f "$raw/include/libraw/libraw.h" || ! -f "$avif/include/avif/avif.h" ]] ||
   otool -L "$uhdr/libuhdr.dylib" | grep -q 'libheif'; then
  echo "Native dependencies missing; run ./setup.sh first." >&2
  exit 1
fi
clang++ -std=c++17 -O3 -fobjc-arc -mmacosx-version-min=15.0 \
  -I"$raw/include" -I"$jpeg/include" -I"$avif/include" -I"$root/.deps/libultrahdr" \
  -c "$native_dir/NativeImage.mm" -o "$build_dir/NativeImage.o"
# Older source-only installs can still build with Image Capture. setup.sh
# installs the headers and the release check requires the bundled library.
afc_brew="${PHOTO_LAB_HOMEBREW_PREFIX:-$(brew --prefix)}"
afc_flags=(-I "$afc_brew/opt/libimobiledevice/include" -I "$afc_brew/opt/libplist/include")
if [[ -f "$afc_brew/opt/libimobiledevice/include/libimobiledevice/afc.h" && -f "$afc_brew/opt/libplist/include/plist/plist.h" ]]; then
  afc_flags+=(-I "$native_dir/afc")
fi
# Stamp the GUI, CLI and test worker from VERSION, including standalone CLI launches.
source "$root/scripts/version.sh"
studio_version="$(read_version "$root/VERSION")"
printf 'enum StudioBuild { static let version = "%s" }\n' "$studio_version" > "$build_dir/StudioBuild.swift"
native_flags=("$build_dir/StudioBuild.swift" -import-objc-header "$native_dir/NativeImage.h" "$build_dir/NativeImage.o" -L"$raw/lib" -L"$jpeg/lib" -L"$avif/lib" -L"$uhdr" -lraw -ljpeg -lavif -luhdr -lc++ -Xlinker -rpath -Xlinker "$uhdr")
