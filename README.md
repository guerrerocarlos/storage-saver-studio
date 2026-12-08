# SS Photo Lab

Native macOS RAW editor and JPEG / HEIC HDR experimentation lab. No Luminar required.

## Quick start (macOS 15+)

Install Xcode Command Line Tools and [Homebrew](https://brew.sh), then:

```sh
git clone git@github.com:guerrerocarlos/photo-lab.git
cd photo-lab
./setup.sh
open "$HOME/Applications/SS Photo Lab.app"
```

Rebuild after changing source: `./macos-photo-lab/build.sh`. Quit and reopen the app.
Setup installs the pinned Python packages and libultrahdr v2.0.2 with dual ISO/XMP gain-map metadata, builds the native Apple HDR HEIC helper, and builds/signs the app.
Dependencies are local to the checkout (except Homebrew tools); rebuild after moving it.
No original photos or private reference images are included.

- [App documentation and controls](macos-photo-lab/README.md)
- [Discovery and benchmark log](docs/PHOTO_BENCHMARK_2023.md)
- [Learned profiles](profiles/)
- [Development handoff](AGENTS.md)

Apply portable saved presets with `.venv/bin/python macos-photo-lab/apply_saved_profile.py --help`.
Run worker tests with `.venv/bin/python macos-photo-lab/test_worker.py`.
