#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if ! command -v brew >/dev/null; then
  echo "Install Homebrew (https://brew.sh) and Xcode Command Line Tools (xcode-select --install), then rerun." >&2
  exit 1
fi
xcode-select -p >/dev/null
for package in cmake libraw jpeg-turbo libavif libimobiledevice pkgconf; do
  if ! brew list --versions "$package" >/dev/null 2>&1; then brew install "$package"; fi
done
mkdir -p .deps
if [[ ! -d .deps/libultrahdr/.git ]]; then
  git clone https://github.com/google/libultrahdr.git .deps/libultrahdr
fi
git -C .deps/libultrahdr fetch --tags
git -C .deps/libultrahdr checkout --detach e5f5a022fe96fc4dc2ee35c19f733a50df807abe
cmake -S .deps/libultrahdr -B .deps/build -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$(brew --prefix jpeg-turbo);$(brew --prefix libavif)" -DUHDR_BUILD_DEPS=OFF -DUHDR_BUILD_EXAMPLES=ON -DUHDR_BUILD_TESTS=OFF -DUHDR_ENABLE_GLES=OFF -DUHDR_ENABLE_HEIF=OFF -DUHDR_WRITE_ISO=ON -DUHDR_WRITE_XMP=ON
cmake --build .deps/build --parallel 4
./macos-photo-lab/build.sh "${1:-$HOME/Applications/Storage Saver Studio.app}"
echo "Ready: ${1:-$HOME/Applications/Storage Saver Studio.app}"
