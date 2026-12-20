#!/bin/bash
set -euo pipefail
app="${1:?Usage: verify-macos-bundle.sh APP}"
frameworks="$app/Contents/Frameworks"
macos="$app/Contents/MacOS"
gui="$macos/StorageSaverStudio"
cli="$macos/storage-saver-studio-cli"
[[ -x "$gui" && -x "$cli" ]] || { echo "Missing app executables" >&2; exit 1; }
codesign --verify --deep --strict "$app"
[[ -f "$frameworks/libimobiledevice-1.0.dylib" ]] || { echo "Missing AFC library" >&2; exit 1; }
# Detect stale builds of libultrahdr that still pull in an HEVC stack.
for library in "$frameworks"/*.dylib; do
    case "$(basename "$library")" in
        libheif*|libx265*|libde265*|libkvazaar*) echo "Unexpected codec dependency: $library" >&2; exit 1 ;;
    esac
done
for binary in "$gui" "$cli" "$frameworks"/*.dylib; do
    [[ -f "$binary" ]] || { echo "Missing bundled library: $binary" >&2; exit 1; }
    dependencies="$(otool -L "$binary")"
    while IFS= read -r dependency; do
        case "$dependency" in
            /usr/lib/*|/System/Library/*) ;;
            @rpath/*)
                # otool includes each dylib's own install ID as its first entry.
                [[ "$binary" == "$frameworks/"* && "$dependency" == "@rpath/${binary##*/}" ]] ||
                    { echo "Unresolved rpath: $binary -> $dependency" >&2; exit 1; }
                ;;
            @loader_path/*)
                [[ -f "$(dirname "$binary")/${dependency#@loader_path/}" ]] ||
                    { echo "Missing dependency: $binary -> $dependency" >&2; exit 1; }
                ;;
            @executable_path/*)
                [[ -f "$macos/${dependency#@executable_path/}" ]] ||
                    { echo "Missing dependency: $binary -> $dependency" >&2; exit 1; }
                ;;
            *) echo "External dependency: $binary -> $dependency" >&2; exit 1 ;;
        esac
    done < <(printf '%s\n' "$dependencies" | tail -n +2 | sed -E 's/^[[:space:]]+//; s/ \(compatibility version.*$//')
done
"$cli" --help | grep -F 'Usage: storage-saver-studio-cli'
echo "Signed bundle and self-contained dynamic-library dependencies verified."
