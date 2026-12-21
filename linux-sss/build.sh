#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 3 ]]; then echo "Usage: $0 LIBULTRAHDR_SOURCE LIBULTRAHDR_STATIC_BUILD OUTPUT_BINARY" >&2; exit 2; fi
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../scripts/version.sh"
studio_version="$(read_version "$here/../VERSION")"
version_flag="-DSSS_VERSION=\"$studio_version\""
c++ -std=c++17 -O3 -fopenmp -march=native -I"$1" "$version_flag" "$here/sss_cli.cpp" \
  "$2/libcore.a" -ljpeg "$2/libimage_io.a" -lraw -llcms2 -o "$3"
