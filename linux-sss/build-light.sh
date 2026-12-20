#!/usr/bin/env bash
set -euo pipefail
cuda=false
if [[ ${1:-} == --cuda ]]; then cuda=true; shift; fi
[[ $# == 1 ]] || { echo "Usage: $0 [--cuda] OUTPUT_BINARY" >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
if $cuda; then
  [[ "$(uname -s)" == Linux ]] && command -v nvcc >/dev/null || {
    echo "CUDA builds require Linux or WSL and nvcc on PATH" >&2; exit 2;
  }
  tmp="$(mktemp -d)"
  trap 'rm -rf -- "$tmp"' EXIT
  c++ -std=c++17 -O3 -DSSS_LIGHT -DSSS_CUDA -fopenmp -march=native -c "$here/sss_cli.cpp" -o "$tmp/cli.o"
  # Include forward-compatible PTX for RTX cards from Turing onward.
  nvcc -std=c++17 -O3 --fmad=false -arch="${SSS_CUDA_ARCH:-sm_75}" -Xcompiler -fopenmp \
    "$here/light_cuda.cu" "$tmp/cli.o" -ljpeg -lraw_r -llcms2 -o "$1"
elif [[ "$(uname -s)" == Darwin ]]; then
  raw="$(brew --prefix libraw)"; jpeg="$(brew --prefix jpeg-turbo)"; lcms="$(brew --prefix lcms2)"; omp="$(brew --prefix libomp)"; json="$(brew --prefix nlohmann-json)"
  clang++ -std=c++17 -O3 -DSSS_LIGHT -Xpreprocessor -fopenmp -I"$raw/include" -I"$jpeg/include" -I"$lcms/include" -I"$omp/include" -I"$json/include" "$here/sss_cli.cpp" -L"$raw/lib" -L"$jpeg/lib" -L"$lcms/lib" -L"$omp/lib" -lraw_r -ljpeg -llcms2 -lomp -o "$1"
else
  c++ -std=c++17 -O3 -DSSS_LIGHT -fopenmp -march=native "$here/sss_cli.cpp" -ljpeg -lraw_r -llcms2 -o "$1"
fi
