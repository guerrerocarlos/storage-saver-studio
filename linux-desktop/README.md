# Storage Saver Studio for Linux

The Linux app uses a native Qt 6 window and file dialogs. Qt WebEngine hosts the bundled [offline editor](../web/README.md), including its local WebAssembly codecs, seven sample photos, curves, scopes, crop, batch export and optional session storage. It does not connect to a server. The Linux version shares browser editing features and limitations. It does not use Apple's Metal, ImageIO or native Mac profiles.

## Install

On Debian 13 or Ubuntu 24.04 and newer, download the Linux `.deb` from [GitHub Releases](https://github.com/guerrerocarlos/storage-saver-studio/releases/latest). From the download directory, run the following command with your downloaded version.

```sh
sudo apt install ./StorageSaverStudio-1.2.0-linux-all.deb
storage-saver-studio
```

The architecture-independent package uses your distribution's Python 3, PyQt6 and Qt WebEngine packages. The first installation needs access to those packages. You can also launch from the desktop application menu or use **Open With** on one or more photos. Use Ctrl+O to import, Ctrl+S to choose a save location, F11 for full screen and Ctrl+Q to quit. Keep original photos and exports in separate locations. **Remember session** stores copies in the app's local Qt profile.

## Build and test

Start in the repository root. Follow the [web build prerequisites](../web/README.md#build-and-verify) and run

```sh
(cd web && npm ci && npm run build)
sudo apt install desktop-file-utils xvfb xauth
./linux-desktop/package.sh
sudo apt install "./linux-desktop/dist/StorageSaverStudio-$(cat VERSION)-linux-all.deb"
xvfb-run -a -s "-screen 0 1600x1000x24" /usr/bin/python3 linux-desktop/test.py
```

The desktop test uses a temporary profile and a bundled sample. It opens the file through the installed app, exercises the export dialog with temporary destinations, checks JPEG and AVIF signatures and HDR tags, checks the original bytes and closes the window. The release workflow builds the Linux package and Mac DMG from the same commit and publishes both with SHA-256 checksums.
