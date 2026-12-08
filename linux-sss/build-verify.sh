#!/usr/bin/env bash
set -euo pipefail
# Usage: build-verify.sh LIBULTRAHDR_SOURCE BUILD_DIR OUTPUT_BINARY
if [[ $# != 3 ]]; then echo "Usage: $0 LIBULTRAHDR_SOURCE LIBULTRAHDR_BUILD OUTPUT_BINARY" >&2; exit 2; fi
here="$(cd "$(dirname "$0")" && pwd)"
if [[ "$(uname)" == Darwin ]]; then
  raw="$(brew --prefix libraw)"; jpeg="$(brew --prefix jpeg-turbo)"
  clang++ -std=c++17 -O3 -I"$raw/include" -I"$jpeg/include" -I"$1" "$here/sss_verify.cpp" \
    -L"$raw/lib" -L"$jpeg/lib" -L"$2" -lraw -ljpeg -luhdr -Wl,-rpath,"$2" -o "$3"
else
  c++ -std=c++17 -O3 -I"$1" "$here/sss_verify.cpp" "$2/libcore.a" -ljpeg "$2/libimage_io.a" -lraw -o "$3"
fi
