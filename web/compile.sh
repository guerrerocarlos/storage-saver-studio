#!/bin/bash
set -eo pipefail
if [[ ! -f "$(dirname "$0")/../.deps/wasm/libultrahdr/libuhdr.a" || ! -f "$(dirname "$0")/../.deps/wasm/webavif/libavif_internal.a" ]]; then "$(dirname "$0")/build-codecs.sh"; fi
cd "$(dirname "$0")/../.deps"
source emsdk/emsdk_env.sh
em++ ../web/engine.cpp -std=c++17 -O3 --no-entry -Iwebjpeg/src -Iwasm/webjpeg -Ilibultrahdr -Ilibultrahdr/lib/include -Iwebavif/include \
 wasm/webavif/libavif_internal.a wasm/webaom/libaom.a wasm/libultrahdr/libuhdr.a wasm/webjpeg/libjpeg.a \
 -sMODULARIZE -sEXPORT_ES6 -sALLOW_MEMORY_GROWTH -sENVIRONMENT=worker -sSTACK_SIZE=2097152 \
 -sEXPORTED_FUNCTIONS=_malloc,_free -sEXPORTED_RUNTIME_METHODS=HEAPU8,UTF8ToString -o wasm/engine.js
