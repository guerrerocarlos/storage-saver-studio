#!/bin/bash
set -eo pipefail
cd "$(dirname "$0")/.."
mkdir -p .deps
cd .deps
checkout(){
  if [[ ! -d $1/.git ]]; then
    git init -q "$1"
    git -C "$1" fetch --depth 1 "https://github.com/$2.git" "$3"
    git -C "$1" checkout -q --detach FETCH_HEAD
  fi
  [[ $(git -C "$1" rev-parse HEAD) = "$3" ]] || { echo "Expected $1 at $3"; exit 1; }
}
checkout emsdk emscripten-core/emsdk c0bb220cb6e6f4e0fabb6f6db9efd53390ef5e56
if [[ ! -x emsdk/upstream/emscripten/emcc ]]; then
  (cd emsdk && ./emsdk install 4.0.23 && ./emsdk activate 4.0.23)
fi
source emsdk/emsdk_env.sh
checkout kvazaar ultravideo/kvazaar 6040962bed5cc68c5ad01234c38c08b8b2822068
checkout libheif strukturag/libheif 35dad50a9145332a7bfdf1ff6aef6801fb613d68
checkout webjpeg libjpeg-turbo/libjpeg-turbo 4e151a4ad91001b3aa8c2ece2205c15f487ce320
checkout libultrahdr google/libultrahdr e5f5a022fe96fc4dc2ee35c19f733a50df807abe
base="$PWD/wasm"
build(){
  local src=$1 target=$2
  shift 2
  emcmake cmake -S "$src" -B "$base/$src" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DCMAKE_POLICY_VERSION_MINIMUM=3.5 "$@"
  cmake --build "$base/$src" --target "$target" --parallel 5
}
build kvazaar kvazaar -DCMAKE_C_FLAGS=-DKVZ_BIT_DEPTH=10 -DGIT_SUBMODULE=OFF -DBUILD_TESTS=OFF -DBUILD_KVAZAAR_BINARY=OFF
# Use the C API without upstream Embind wrappers. Pad in 10-bit samples,
# not bytes, and use a fast intra preset on the serial worker.
mkdir -p "$base"
if [[ ! -d heif-web ]]; then
  mkdir heif-web
  git -C libheif archive HEAD | tar -x -C heif-web
fi
sed -e 's/memset(out_p + y .*bpp);/std::fill_n(out_p + y * out_stride + w, padded_width - w, out_p[y * out_stride + w - 1]);/' \
    -e '/api->config_init(config);/a\
  api->config_parse(config, "preset", "ultrafast"); config->input_bitdepth = 10;
' libheif/libheif/plugins/encoder_kvazaar.cc > "$base/plugin.cc"
plugin=heif-web/libheif/plugins/encoder_kvazaar.cc
cmp -s "$base/plugin.cc" "$plugin" || cp "$base/plugin.cc" "$plugin"
build heif-web heif -DCMAKE_CXX_FLAGS="-D__EMSCRIPTEN_STANDALONE_WASM__ -DKVZ_BIT_DEPTH=10" -DENABLE_MULTITHREADING_SUPPORT=OFF -DENABLE_PARALLEL_TILE_DECODING=OFF -DENABLE_PLUGIN_LOADING=OFF -DWITH_KVAZAAR=ON -DKVAZAAR_INCLUDE_DIR="$PWD/kvazaar/src" -DKVAZAAR_LIBRARY="$base/kvazaar/libkvazaar.a" -DWITH_LIBDE265=OFF -DWITH_X265=OFF -DWITH_OpenH264_DECODER=OFF -DWITH_AOM_DECODER=OFF -DWITH_AOM_ENCODER=OFF -DWITH_LIBSHARPYUV=OFF -DWITH_EXAMPLES=OFF -DWITH_GDK_PIXBUF=OFF -DBUILD_TESTING=OFF
build webjpeg jpeg-static -DENABLE_SHARED=OFF -DWITH_SIMD=OFF
build libultrahdr uhdr -DUHDR_BUILD_DEPS=OFF -DUHDR_BUILD_TESTS=OFF -DUHDR_BUILD_EXAMPLES=OFF -DUHDR_ENABLE_HEIF=OFF -DUHDR_WRITE_ISO=ON -DUHDR_WRITE_XMP=ON -DJPEG_LIBRARY="$base/webjpeg/libjpeg.a" -DJPEG_INCLUDE_DIR="$PWD/webjpeg/src" -DCMAKE_CXX_FLAGS="-I$base/webjpeg"
