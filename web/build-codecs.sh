#!/bin/bash
set -eo pipefail
cd "$(dirname "$0")/.."
mkdir -p .deps
cd .deps
checkout(){
  local url="https://github.com/$2.git"
  if [[ "$2" == https://* ]]; then url="$2"; fi
  if [[ ! -d $1/.git ]]; then
    git init -q "$1"
    git -C "$1" fetch --depth 1 "$url" "$3"
    git -C "$1" checkout -q --detach FETCH_HEAD
  fi
  [[ $(git -C "$1" rev-parse HEAD) = "$3" ]] || { echo "Expected $1 at $3"; exit 1; }
}
checkout emsdk emscripten-core/emsdk c0bb220cb6e6f4e0fabb6f6db9efd53390ef5e56
if [[ ! -x emsdk/upstream/emscripten/emcc ]]; then
  (cd emsdk && ./emsdk install 4.0.23 && ./emsdk activate 4.0.23)
fi
source emsdk/emsdk_env.sh
checkout webaom https://aomedia.googlesource.com/aom b141d9c45db236335351c8a4b2a14b3ade27c937
checkout webavif AOMediaCodec/libavif c5240fc79fe5c2407e10afd35f5505ef6333ea49
checkout webjpeg libjpeg-turbo/libjpeg-turbo 4e151a4ad91001b3aa8c2ece2205c15f487ce320
checkout libultrahdr google/libultrahdr e5f5a022fe96fc4dc2ee35c19f733a50df807abe
base="$PWD/wasm"
build(){
  local src=$1 target=$2
  shift 2
  emcmake cmake -S "$src" -B "$base/$src" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DCMAKE_POLICY_VERSION_MINIMUM=3.5 "$@"
  cmake --build "$base/$src" --target "$target" --parallel 5
}
# Single-threaded AV1 encoder for the offline worker. Never link host codecs.
build webaom aom -DAOM_TARGET_CPU=generic -DCONFIG_MULTITHREAD=0 -DCONFIG_AV1_DECODER=0 -DCONFIG_AV1_HIGHBITDEPTH=1 -DCONFIG_WEBM_IO=0 -DENABLE_TESTS=OFF -DENABLE_EXAMPLES=OFF -DENABLE_TOOLS=OFF -DENABLE_DOCS=OFF
build webavif avif -DAVIF_CODEC_AOM=SYSTEM -DAVIF_CODEC_AOM_DECODE=OFF -DAOM_INCLUDE_DIR="$PWD/webaom" -DAOM_LIBRARY="$base/webaom/libaom.a" -DAVIF_LIBYUV=OFF -DAVIF_LIBSHARPYUV=OFF
build webjpeg jpeg-static -DENABLE_SHARED=OFF -DWITH_SIMD=OFF
build libultrahdr uhdr -DUHDR_BUILD_DEPS=OFF -DUHDR_BUILD_TESTS=OFF -DUHDR_BUILD_EXAMPLES=OFF -DUHDR_ENABLE_HEIF=OFF -DUHDR_WRITE_ISO=ON -DUHDR_WRITE_XMP=ON -DJPEG_LIBRARY="$base/webjpeg/libjpeg.a" -DJPEG_INCLUDE_DIR="$PWD/webjpeg/src" -DCMAKE_CXX_FLAGS="-I$base/webjpeg"
