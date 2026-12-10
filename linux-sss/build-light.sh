#!/usr/bin/env bash
set -euo pipefail
[[ $# == 1 ]] || { echo "Usage: $0 OUTPUT_BINARY" >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
if [[ "$(uname -s)" == Darwin ]]; then
  raw="$(brew --prefix libraw)"; jpeg="$(brew --prefix jpeg-turbo)"; lcms="$(brew --prefix lcms2)"; omp="$(brew --prefix libomp)"; json="$(brew --prefix nlohmann-json)"
  clang++ -std=c++17 -O3 -DSSS_LIGHT -Xpreprocessor -fopenmp -I"$raw/include" -I"$jpeg/include" -I"$lcms/include" -I"$omp/include" -I"$json/include" "$here/sss_cli.cpp" -L"$raw/lib" -L"$jpeg/lib" -L"$lcms/lib" -L"$omp/lib" -lraw_r -ljpeg -llcms2 -lomp -o "$1"
else
  c++ -std=c++17 -O3 -DSSS_LIGHT -fopenmp -march=native "$here/sss_cli.cpp" -ljpeg -lraw_r -llcms2 -o "$1"
fi
