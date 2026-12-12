#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(cat VERSION)
out="${1:-linux-desktop/dist}"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir -p "$out" "$root/DEBIAN"
chmod 755 "$root"
install -Dm755 linux-desktop/studio.py "$root/usr/bin/storage-saver-studio"
install -Dm644 web/dist/index.html "$root/usr/share/storage-saver-studio/index.html"
install -Dm644 macos-photo-lab/assets/AppIcon.png "$root/usr/share/pixmaps/storage-saver-studio.png"
desktop="$root/usr/share/applications/storage-saver-studio.desktop"
install -Dm644 linux-desktop/storage-saver-studio.desktop "$desktop"
desktop-file-validate "$desktop"
cat >"$root/DEBIAN/control" <<CONTROL
Package: storage-saver-studio
Version: $version
Architecture: all
Section: graphics
Priority: optional
Maintainer: Carlos Guerrero <carlos@carlosguerrero.com>
Depends: python3 (>= 3.10), python3-pyqt6, python3-pyqt6.qtwebengine, libqt6webenginecore6 (>= 6.4)
Installed-Size: $(du -sk "$root/usr" | cut -f1)
Homepage: https://carlosguerrero.com/app/storage-saver-studio
Description: Offline photo editing and compression
 Develop RAW photos, adjust curves, compare images and export JPEG, AVIF,
 Ultra HDR JPEG and PQ HDR AVIF with a Qt desktop interface.
CONTROL
dpkg-deb --root-owner-group -Zxz -z6 --build "$root" "$out/StorageSaverStudio-$version-linux-all.deb"
