# Photo Lab

Native macOS RAW editor and JPEG / HEIC HDR experimentation lab. No Luminar required.

## Install with Homebrew (macOS 15+)

With [Homebrew](https://brew.sh) and Xcode Command Line Tools installed, run:

```sh
brew tap guerrerocarlos/photo-lab git@github.com:guerrerocarlos/storage-saver-studio.git
brew install --HEAD guerrerocarlos/photo-lab/photo-lab
photo-lab
```

The repository is private, so your GitHub account needs SSH access. Homebrew
builds the latest main branch and installs the native dependencies automatically;
no Python installation is required. The app is installed in the Homebrew Cellar
and `photo-lab` launches it. You can also open
`$(brew --prefix photo-lab)/Photo Lab.app` in Finder.

To update or uninstall:

```sh
brew update
brew upgrade --fetch-HEAD guerrerocarlos/photo-lab/photo-lab
brew uninstall guerrerocarlos/photo-lab/photo-lab
```

Uninstalling does not delete your photos or saved settings. Quit any existing
Photo Lab instance before launching the Homebrew copy. The command-line exporter
is available as `photolab-cli --help`.

## Build from source (development)

Install Xcode Command Line Tools and [Homebrew](https://brew.sh), then:

```sh
git clone git@github.com:guerrerocarlos/storage-saver-studio.git
cd storage-saver-studio
./setup.sh
open "$HOME/Applications/Photo Lab.app"
```

Rebuild after changing source: `./macos-photo-lab/build.sh`. Quit and reopen the app.
Setup installs LibRaw, libjpeg-turbo and libheif, builds pinned libultrahdr v2.0.2 with dual ISO/XMP gain-map metadata, then compiles and signs the Swift/C++ app. The app bundles its native libraries and learned profile; no interpreter, virtual environment, helper subprocess, or repository checkout is needed at runtime. Build on the intended macOS version (Homebrew bottles can target newer macOS releases).
No original photos or private reference images are included.

Photo Lab was formerly SS Photo Lab. The bundle identifier remains
`com.ssphoto.lab`, and preferences and saved settings retain their existing
locations for compatibility (including the legacy `SS Photo Lab` Application
Support directory). If upgrading, quit the old app and open `Photo Lab.app`;
the build does not remove the old app bundle.

- [App documentation and controls](macos-photo-lab/README.md)
- [Discovery and benchmark log](docs/PHOTO_BENCHMARK_2023.md)
- [Learned profiles](profiles/)
- [Development handoff](AGENTS.md)

Export (⌘S) writes a photo and its .photolab.json settings sidecar directly into the chosen folder; subsequent saves reuse the folder and replace that session’s exported pair. Use ⌘⇧S to choose a destination again. Drop the sidecar onto the viewer to reuse the settings, or drop an exported JPEG/HEIC with its matching sidecar to reopen the original RAW and restore its edits. New sidecars include the original local RAW path.

Apply portable sidecars or legacy pipeline presets with `photolab-cli --help`
(Homebrew) or `"$HOME/Applications/Photo Lab.app/Contents/MacOS/photolab-cli" --help`
(source build).

## Resume the last editing session on another Mac

The optional snapshot in `profiles/handoff/` contains the last saved adjustment values, custom curves, and both output configurations (no RAW/reference paths or images). Install it before opening the app, or quit/reopen after copying:

```sh
mkdir -p "$HOME/Library/Application Support/SS Photo Lab/Saved Settings"
cp -Rn profiles/handoff/* "$HOME/Library/Application Support/SS Photo Lab/Saved Settings/"
```

Open your RAW and choose **File → Load Settings…**, then select the Last Mac Editing Session folder or its settings.json. The two built-in profiles are created automatically; the snapshot also includes a compiled portable pipeline preset. Original/reference photos must be supplied separately.

Run all native Swift and C++ checks (from an interactive macOS session): `./test.sh`.
