# Photo Lab

Native macOS RAW editor and JPEG / HEIC HDR experimentation lab. No Luminar required.

## Quick start (macOS 15+)

Install Xcode Command Line Tools and [Homebrew](https://brew.sh), then:

```sh
git clone git@github.com:guerrerocarlos/photo-lab.git
cd photo-lab
./setup.sh
open "$HOME/Applications/Photo Lab.app"
```

Rebuild after changing source: `./macos-photo-lab/build.sh`. Quit and reopen the app.
Setup installs the pinned Python packages and libultrahdr v2.0.2 with dual ISO/XMP gain-map metadata, builds the native Apple HDR HEIC helper, and builds/signs the app.
Dependencies are local to the checkout (except Homebrew tools); rebuild after moving it.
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

Apply portable saved presets with `.venv/bin/python macos-photo-lab/apply_saved_profile.py --help`.
Run worker tests with `.venv/bin/python macos-photo-lab/test_worker.py`.

## Resume the last editing session on another Mac

The optional snapshot in `profiles/handoff/` contains the last saved adjustment values, custom curves, and both output configurations (no RAW/reference paths or images). Install it before opening the app, or quit/reopen after copying:

```sh
mkdir -p "$HOME/Library/Application Support/SS Photo Lab/Saved Settings"
cp -Rn profiles/handoff/* "$HOME/Library/Application Support/SS Photo Lab/Saved Settings/"
```

Open your RAW and choose **Last Mac Editing Session** in Saved Settings. The two built-in profiles are created automatically; the snapshot also includes a compiled portable pipeline preset. Original/reference photos must be supplied separately.

Run all Swift and Python checks (from an interactive macOS session): `./test.sh`.
