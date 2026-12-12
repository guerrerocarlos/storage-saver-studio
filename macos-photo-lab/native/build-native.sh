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
native_flags=(-import-objc-header "$native_dir/NativeImage.h" "$build_dir/NativeImage.o" -L"$raw/lib" -L"$jpeg/lib" -L"$avif/lib" -L"$uhdr" -lraw -ljpeg -lavif -luhdr -lc++ -Xlinker -rpath -Xlinker "$uhdr")
