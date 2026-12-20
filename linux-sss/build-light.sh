#!/usr/bin/env bash
set -euo pipefail
cuda=auto
case ${1:-} in
  --cuda) cuda=yes; shift ;;
  --cpu) cuda=no; shift ;;
esac
[[ $# == 1 && "$1" != --* ]] || { echo "Usage: $0 [--cuda|--cpu] OUTPUT_BINARY" >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
if [[ $cuda != no && "$(uname -s)" == Linux ]] && command -v nvcc >/dev/null; then
  echo "Building SSS Light with CUDA and CPU support" >&2
  tmp="$(mktemp -d)"
  trap 'rm -rf -- "$tmp"' EXIT
  c++ -std=c++17 -O3 -DSSS_LIGHT -DSSS_CUDA -fopenmp -march=native -c "$here/sss_cli.cpp" -o "$tmp/cli.o"
  # Include forward-compatible PTX for RTX cards from Turing onward.
  nvcc -std=c++17 -O3 --fmad=false -arch="${SSS_CUDA_ARCH:-sm_75}" -Xcompiler -fopenmp \
    "$here/light_cuda.cu" "$tmp/cli.o" -ljpeg -lraw_r -llcms2 -o "$1"
elif [[ $cuda == yes ]]; then
  echo "CUDA builds require Linux or WSL and nvcc on PATH" >&2; exit 2
elif [[ "$(uname -s)" == Darwin ]]; then
  raw="$(brew --prefix libraw)"; jpeg="$(brew --prefix jpeg-turbo)"; lcms="$(brew --prefix lcms2)"; omp="$(brew --prefix libomp)"; json="$(brew --prefix nlohmann-json)"
  clang++ -std=c++17 -O3 -DSSS_LIGHT -Xpreprocessor -fopenmp -I"$raw/include" -I"$jpeg/include" -I"$lcms/include" -I"$omp/include" -I"$json/include" "$here/sss_cli.cpp" -L"$raw/lib" -L"$jpeg/lib" -L"$lcms/lib" -L"$omp/lib" -lraw_r -ljpeg -llcms2 -lomp -o "$1"
else
  echo "Building CPU-only SSS Light" >&2
  c++ -std=c++17 -O3 -DSSS_LIGHT -fopenmp -march=native "$here/sss_cli.cpp" -ljpeg -lraw_r -llcms2 -o "$1"
fi
