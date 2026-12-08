#!/bin/bash
set -euo pipefail
app="$1"; uhdr="$2"
homebrew_prefix="${PHOTO_LAB_HOMEBREW_PREFIX:-$(brew --prefix)}"
root="$(cd "$(dirname "$0")" && pwd)"
brew ruby "$root/bundle-libraries.rb" -- "$app" "$uhdr" "$homebrew_prefix"
