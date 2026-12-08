#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if ! command -v brew >/dev/null; then
  echo "Install Homebrew (https://brew.sh) and Xcode Command Line Tools (xcode-select --install), then rerun." >&2
  exit 1
fi
xcode-select -p >/dev/null
for package in python@3.12 cmake jpeg-turbo libheif pkgconf imagemagick exiftool; do
  if ! brew list --versions "$package" >/dev/null 2>&1; then brew install "$package"; fi
done
"$(brew --prefix python@3.12)/bin/python3.12" -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
mkdir -p .deps
if [[ ! -d .deps/libultrahdr/.git ]]; then
  git clone https://github.com/google/libultrahdr.git .deps/libultrahdr
fi
git -C .deps/libultrahdr fetch --tags
git -C .deps/libultrahdr checkout --detach e5f5a022fe96fc4dc2ee35c19f733a50df807abe
cmake -S .deps/libultrahdr -B .deps/build -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$(brew --prefix jpeg-turbo);$(brew --prefix libheif)" -DUHDR_BUILD_DEPS=OFF -DUHDR_BUILD_EXAMPLES=ON -DUHDR_BUILD_TESTS=OFF -DUHDR_ENABLE_GLES=OFF -DUHDR_ENABLE_HEIF=ON -DUHDR_WRITE_ISO=ON -DUHDR_WRITE_XMP=ON
cmake --build .deps/build --parallel 4
./macos-photo-lab/build.sh
echo 'Ready. Run: open "$HOME/Applications/SS Photo Lab.app"'
