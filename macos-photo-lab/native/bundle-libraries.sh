#!/bin/bash
set -euo pipefail
app="$1"; uhdr="$2"
frameworks="$app/Contents/Frameworks"
homebrew_prefix="${PHOTO_LAB_HOMEBREW_PREFIX:-$(brew --prefix)}"
mkdir -p "$frameworks"
bundle_one() {
  local binary="$1" dependency source name dest
  while IFS= read -r dependency; do
    case "$dependency" in
      "$homebrew_prefix"/*|/opt/homebrew/*|/usr/local/*) source="$dependency" ;;
      @rpath/libuhdr*) source="$uhdr/${dependency##*/}" ;;
      *) continue ;;
    esac
    name="${dependency##*/}"
    dest="$frameworks/$name"
    if [[ ! -f "$dest" ]]; then
      cp -L "$source" "$dest"
      chmod u+w "$dest"
      codesign --remove-signature "$dest" 2>/dev/null || true
      install_name_tool -id "@rpath/$name" "$dest"
      bundle_one "$dest"
      codesign --force --sign - "$dest"
    fi
    if [[ "$binary" == "$frameworks/"* ]]; then
      install_name_tool -change "$dependency" "@loader_path/$name" "$binary"
    else
      install_name_tool -change "$dependency" "@executable_path/../Frameworks/$name" "$binary"
    fi
  done < <(otool -L "$binary" | tail -n +2 | awk '{print $1}')
}
# Start with a fresh dependency set so an update cannot reuse old libraries.
for dylib in "$frameworks"/*.dylib; do [[ ! -e "$dylib" ]] || unlink "$dylib"; done
bundle_one "$app/Contents/MacOS/StorageSaverStudio"
if [[ -f "$app/Contents/MacOS/storage-saver-studio-cli" ]]; then bundle_one "$app/Contents/MacOS/storage-saver-studio-cli"; fi
# Remove build-time search path; all dylibs now use self-contained paths.
for binary in "$app/Contents/MacOS/StorageSaverStudio" "$app/Contents/MacOS/storage-saver-studio-cli"; do
  [[ -f "$binary" ]] || continue
  install_name_tool -delete_rpath "$uhdr" "$binary" 2>/dev/null || true
  codesign --force --sign - "$binary"
done
