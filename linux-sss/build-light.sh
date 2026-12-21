#!/usr/bin/env bash
set -euo pipefail
backend=auto
case ${1:-} in
  --cuda|--metal|--cpu) backend=${1#--}; shift ;;
esac
[[ $# == 1 && "$1" != --* ]] || { echo "Usage: $0 [--cuda|--metal|--cpu] OUTPUT_BINARY" >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../scripts/version.sh"
studio_version="$(read_version "$here/../VERSION")"
version_flag="-DSSS_VERSION=\"$studio_version\""
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
if [[ $backend == auto ]]; then
  if [[ $(uname -s) == Darwin ]]; then backend=metal
  elif command -v nvcc >/dev/null; then backend=cuda
  else backend=cpu; fi
fi
echo "Building SSS Light ($backend)" >&2
if [[ $backend == cuda ]]; then
  [[ $(uname -s) == Linux ]] && command -v nvcc >/dev/null || { echo "CUDA builds require Linux or WSL and nvcc on PATH" >&2; exit 2; }
  flags=(-DSSS_CUDA)
  libs=(-ljpeg -lraw_r -llcms2)
  # Static linking keeps CPU fallback usable without an installed CUDA toolkit.
  root="$(dirname "$(dirname "$(realpath "$(command -v nvcc)")")")"
  for lib in "$root/lib64" "$root/lib" "$root/targets/$(uname -m)-linux/lib" "$root/lib/$(uname -m)-linux-gnu"; do
    if [[ -f "$lib/libnvjpeg_static.a" && -f "$lib/libculibos.a" ]]; then
      echo "Enabling nvJPEG" >&2
      flags+=(-DSSS_NVJPEG)
      libs+=("-L$lib" -lnvjpeg_static -lculibos -lpthread -ldl)
      break
    fi
  done
  c++ -std=c++17 -O3 -DSSS_LIGHT "${flags[@]}" -fopenmp -march=native -c "$version_flag" "$here/sss_cli.cpp" -o "$tmp/cli.o"
  nvcc -std=c++17 -O3 --fmad=false -arch="${SSS_CUDA_ARCH:-sm_75}" -Xcompiler -fopenmp \
    "${flags[@]}" "$here/light_cuda.cu" "$tmp/cli.o" "${libs[@]}" -o "$1"
elif [[ "$(uname -s)" == Darwin ]]; then
  raw="$(brew --prefix libraw)"; jpeg="$(brew --prefix jpeg-turbo)"; lcms="$(brew --prefix lcms2)"; omp="$(brew --prefix libomp)"; json="$(brew --prefix nlohmann-json)"
  args=(-DSSS_LIGHT)
  if [[ $backend == metal ]]; then
    # Embed the shared pixel math and Metal kernels in the standalone executable.
    { echo 'R"SSSMETAL('; cat "$here/light_pixels.h" "$here/light_metal.metal"; echo ')SSSMETAL"'; } > "$tmp/shader.inc"
    clang++ -std=c++17 -fobjc-arc -O3 -DSSS_METAL -I"$tmp" -c "$here/light_metal.mm" -o "$tmp/metal.o"
    args+=(-DSSS_METAL "$tmp/metal.o" -framework Metal -framework Foundation)
  fi
  clang++ -std=c++17 -O3 "${args[@]}" -Xpreprocessor -fopenmp -I"$raw/include" -I"$jpeg/include" -I"$lcms/include" -I"$omp/include" -I"$json/include" "$version_flag" "$here/sss_cli.cpp" -L"$raw/lib" -L"$jpeg/lib" -L"$lcms/lib" -L"$omp/lib" -lraw_r -ljpeg -llcms2 -lomp -o "$1"
elif [[ $backend == metal ]]; then
  echo "Metal builds require macOS" >&2; exit 2
else
  c++ -std=c++17 -O3 -DSSS_LIGHT -fopenmp -march=native "$version_flag" "$here/sss_cli.cpp" -ljpeg -lraw_r -llcms2 -o "$1"
fi
