# Storage Saver Studio

Edit RAW photos and compress images locally on macOS, Windows, Linux or in your browser. Export JPEG, Ultra HDR JPEG, AVIF or 10-bit PQ HDR AVIF.

[Open the web editor](https://carlosguerrero.com/app/storage-saver-studio) · [Download a release](https://github.com/guerrerocarlos/storage-saver-studio/releases/latest) · [Install with Homebrew](#install-with-homebrew-macos-15)

[![Editing a mountain lake photo with the live histogram, light and color adjustments, and a seven-photo carousel](docs/screenshots/editing.webp)](docs/screenshots/editing.webp)

| HDR | Grid |
|:---:|:---:|
| [![HDR mapping and gain map controls for a sunlit landscape](docs/screenshots/hdr.webp)](docs/screenshots/hdr.webp) | [![Selecting landscape photos from a folder for the editing carousel](docs/screenshots/grid.webp)](docs/screenshots/grid.webp) |

*Studio for macOS with [sample photos from Unsplash](web/README.md#sources-and-credits). Click any screenshot to enlarge it.*

## Editing on macOS

Import camera RAW files and rendered photos, including JPEG, AVIF, HEIC/HEIF, PNG, TIFF and WebP where ImageIO supports them. No Luminar required. Studio remembers your window size and position after the first maximized launch. The toolbar includes the native window buttons.

Choose Histogram, Luma Waveform, RGB Parade or Rec.709 Vectorscope to monitor edits. In the carousel, press **P** or **Z** to pick, **X** to reject and **U** to unmark the selected photos. Crop and straighten non-destructively with the Tools controls beside Resolution. Hold the Eye button or Space to compare with the original RAW.

**Sharing and metering:** Cmd+C / Cmd+V transfer photo settings as complete native clipboard data and compact JSON containing only changes from neutral defaults; Shift+Cmd+V merges only those changes; `sss-cli --meter RAW [target_fraction] [highlight_ceiling]` reports RAW exposure statistics without exporting. See [RAW brightness and CLI metering](macos-photo-lab/README.md#raw-brightness-and-cli-metering). A pipeline preset containing `"auto_exposure":{"raw":false,"creative":true,"target":0.2,"highlightCeiling":1.5}` meters the already-developed RAW once and applies per-photo creative EV; RAW development options (including Auto brightness) are independent and the receipt records the measured EV. For a mixed RAW/JPEG batch with an SDR output preset, `--preserve-jpeg-sdr` retains JPEG base appearance without generating or preserving HDR gain maps; RAW inputs use the supplied preset.

On macOS, [use the Sources sidebar](macos-photo-lab/README.md#sources-and-folder-selection) to browse folders in place and choose which photos appear in the carousel. Select an unlocked iPhone or USB camera such as the Fujifilm X100VI or Canon EOS R to cache previews and import only the photos you select. For device libraries over 128 photos, Studio loads previews on demand for the carousel and visible grid. The carousel runs from oldest to newest by capture time, with the newest photos on the right. It shows cached previews while imports finish. Right-click a device and choose **Remove Device…** to clear its previews and keep imported photos. **All Photos** combines folders and local imports. Studio remembers the scroll position of each grid during the session. **File → Import from Camera…** (⌘I) also lets you choose a destination.

On Mac, Studio prefers [Apple File Conduit (AFC)](macos-photo-lab/README.md#apple-file-conduit) for photo transfers from trusted USB iPhones and iPads. It falls back to Image Capture for photos it cannot safely match or read.

On Mac, select a camera, iPhone, SD card or external drive under **Devices**
and choose **Copy To…** to save all supported original photos to another
folder or drive. The header shows the verified count and percentage. A
brighter frame marks each verified photo in the grid. Studio skips stalled
transfers, retries failures once and keeps the originals on the device.
[See how device copying works](macos-photo-lab/README.md#copy-all-device-photos).

JPEG and AVIF exports retain available RAW capture details, including camera
and lens information, exposure and GPS. The native Mac app and CLI also
retain precise EXIF values, ratings, keywords, captions and usage rights
from RAW, JPEG and AVIF sources when available.

New native JPEG and AVIF exports also carry their Studio edits, original
filename, byte count, creation and modification timestamps, archive date
and SHA-256 fingerprint in XMP. Drop a moved export onto Studio to reconnect
it to the original. Studio can search pinned folders for the date folders
used by `organize-backups`, including `YYMMDD_FORMAT` and
`YYYY/YYMMDD_FORMAT` with optional camera suffixes. You can also choose the
backup root when asked to locate the original. Choose **File → Load Settings…**
to reuse edits on another photo. The full source path stays in the local
`.sss.json` sidecar. Review the filename, dates, settings, location and serial
numbers before sharing.

On the Mac, click **ⓘ** beside **Edit** to inspect the selected photo. Search
metadata by name or value, expand a section, or right-click a value to copy
it. If a saved export is linked, switch between **Saved export** and
**Original** to compare the embedded Studio edits and capture details.
Under **Studio edits**, you can see which SSS release exported the photo,
the recipe format version and the processing engine version. A missing
version on an older export appears as **Unknown**.
Open **Full Studio recipe** to inspect the saved tone curve. Hover over the
graph or step through the input and output pairs with the arrows. **Copy tone
curve** copies every pair at full precision.

To read a summary of the edits in macOS Preview, open a new Studio JPEG or
AVIF export, press **⌘I**, select the **ⓘ** tab and expand **Exif → User Comment**.
The summary shows the source filename, output size and quality, exposure,
HDR settings when applicable, and other adjustments as space permits.
The full Studio recipe remains available in XMP.

## Browser edition

[Storage Saver Studio Web](https://carlosguerrero.com/app/storage-saver-studio) runs offline in one HTML file. Develop RAW photos, compare edits and export JPEG, Ultra HDR JPEG, 10-bit SDR AVIF or PQ HDR AVIF. Choose **Session → Remember session** to keep local copies and edits between visits. The web and native apps share C++ color and highlight processing. Each has its own settings format.

The Mac, Linux and web editors open with **Histogram** as the default scope. The Mac app remembers your selection, and Linux and web restore the scope from a saved session. All three share the **Curves / HDR / Edit** toolbar and a resizable filmstrip. In **Curves → Luminance**, click to add a point, drag immediately to adjust it, or double-click an added point to remove it. The curve bends smoothly through each point, and moving a point leaves the others in place. The Mac app starts with a clean curve and shows only the handles you add. Scroll horizontally over a slider or use Shift with a mouse wheel to adjust its value. Click the active panel again to hide the sidebar. In the browser, the **Save** chevron also opens output settings, local sessions and help.

See the [build prerequisites](web/README.md#build-and-verify), run `cd web && npm ci && npm run build` from the repository root and open `web/dist/index.html` in Chrome.

## Windows and Linux desktop

Open [Studio](https://carlosguerrero.com/app/storage-saver-studio) in desktop Chrome or Edge and click **Download app** beside Reference. Once Help reports offline readiness, you can reopen the editor without a connection. Close all Studio tabs and windows to apply downloaded updates. On supported systems use **Open with** for photos and **Save** to choose a destination. The installed web app uses the same local WebAssembly engine and browser storage as the website. See [desktop installation](web/README.md#desktop-installation) for details.

## Linux desktop

The [optional Linux desktop app](linux-desktop/README.md) remains available from [GitHub Releases](https://github.com/guerrerocarlos/storage-saver-studio/releases/latest). The Debian/Ubuntu package uses Qt WebEngine and runs the full browser editor locally. It adds native Open and Save dialogs, file manager integration and window restoration. No browser or local server needs to be running. The separate Linux CLI below is intended for batch processing.

## SSS Light CLI (SDR RAW batch renderer)

SSS Light converts CR2, CR3 and DNG files to SDR JPEG in batches. It uses bounded in-memory RAW input, fused linear/OKLab processing for the neutral baseline, reusable ExifTool workers and per-stage timings. Build it with `./linux-sss/build-light.sh /path/to/sss-light-cli`. See the [LibRaw audit and benchmarks](docs/SSS_LIGHT.md). Pin and verify the Light build separately before using it in production.

**GPU acceleration.** SSS Light automatically uses Metal on macOS or CUDA on Linux and WSL when built with `nvcc`. Both accelerate supported RAW development, exposure sampling, resizing, color, sharpening and smoothing. Eligible NVIDIA builds also encode baseline JPEGs with nvJPEG. Mac uses Metal to prepare pixels for libjpeg-turbo. Use `--backend cpu` for a reference run. See [GPU setup and measurements](docs/SSS_LIGHT.md#gpu-acceleration).

## RAW brightness and CLI metering

On Mac, **Auto brightness** defaults to on for new RAW photos. You can turn it off in RAW Development. Creative Exposure and RAW exposure remain independently adjustable. The former experimental metering controls are no longer part of the UI; existing CLI metering and export presets remain supported.

## Open a RAW/JPEG review pair from a browser

Storage Saver Studio registers the local `sss://review?raw=…&processed=…` URL scheme. The two query values are percent-encoded absolute paths to an existing local RAW and a processed JPEG. Clicking a link from a private gallery opens the RAW and attaches the processed JPEG as its unmodified comparison reference without opening the pane automatically. Use the reference toggle or hold Control-Space when hidden to compare. Existing filmstrip adjustments are retained. The link cannot export, change settings, request remote files or run commands; invalid or missing local paths are refused. The browser may ask permission to open the app.

## Install from a release (macOS 15+)

Download the latest installer from [GitHub Releases](https://github.com/guerrerocarlos/storage-saver-studio/releases).
Download the `arm64` DMG for Apple Silicon Macs, open it,
and drag **Storage Saver Studio.app** into Applications. The releases contain
the native libraries, so no Homebrew or Python installation is required.
Mac installers are Apple Silicon-only; the source formula remains available.
Each release includes a changelog and SHA-256 checksums. Installer builds are
ad-hoc signed and are not Apple-notarized. Public downloads do not require a GitHub account.

### In-app updates

Click the installed version beside **HDR display** to check the latest stable
GitHub release. This manual check works without the GitHub CLI. If a newer
version is available, choose **View changelog on GitHub** to open its release
page or **Copy Command** to copy the Homebrew upgrade command for Terminal.
Studio also confirms when you are up to date and lets you retry a failed check.

Standalone, writable app installations check GitHub Releases at launch
and hourly, using the authenticated GitHub CLI (`brew install gh`, then
`gh auth login` with an account that has repository access). When a newer stable
release for the current CPU architecture exists, **⬇️ vX.Y.Z** appears as a blue pill in the
toolbar. Click once to download; the button shows progress while the installer
downloads. After SHA-256, bundle identity, version and code signature verification,
click **Restart** to apply the update and reopen the app in place. Active exports
and crop editing must finish first. Photos, editing settings and filmstrip
preferences are not replaced. Read-only and translocated installations cannot
self-update.

Homebrew installations check the published formula at launch and hourly without
GitHub CLI authentication. When the formula offers a newer version, click
**Update to vX.Y.Z** in the toolbar to view or copy the upgrade command. Run the
command in Terminal, then reopen the app.

## Install with Homebrew (macOS 15+)

On an Apple Silicon Mac with macOS 15 or later, choose **Download for Apple Silicon** on the [web editor](https://carlosguerrero.com/app/storage-saver-studio). Install [Homebrew](https://brew.sh) first. Paste this command into Terminal and press Return. Homebrew adds the [shared tap](https://github.com/guerrerocarlos/homebrew-tap) automatically. If Homebrew asks for trust, review the [formula](https://github.com/guerrerocarlos/homebrew-tap/blob/main/Formula/storage-saver-studio.rb) before approving.

```sh
brew install guerrerocarlos/tap/storage-saver-studio && storage-saver-studio
```

If you used the previous app-specific tap, follow the [one-time migration instructions](https://github.com/guerrerocarlos/homebrew-tap#moving-from-an-older-tap) before upgrading.

The command opens Storage Saver Studio. On first launch, the Homebrew app adds a shortcut to `/Applications`, falling back to `~/Applications` if the shared folder isn’t writable. The shortcut follows upgrades. Existing apps and shortcuts stay in place. To restore the icon, choose **Storage Saver Studio → Add to Applications**. If you already use the shortcut cask, keep it to manage your existing shortcut.

The formula verifies the prebuilt Apple Silicon release from GitHub Releases. It uses a Homebrew bottle when available and the same bundled app in a compressed archive otherwise. No source build, GitHub account or SSH key is needed. Homebrew applies and verifies a local ad hoc signature after installation. This is not Apple Developer ID signing or notarization. Keep Gatekeeper enabled. If macOS asks for approval, follow [Apple’s instructions](https://support.apple.com/en-us/102445) only after verifying that you trust the release.

For an existing formula-only install, including the old HEAD-only package, quit Studio, run the update commands and launch it with `storage-saver-studio`. For development, `brew install --HEAD guerrerocarlos/tap/storage-saver-studio` builds the latest source with the Xcode Command Line Tools.

### Update

```sh
brew update
brew upgrade guerrerocarlos/tap/storage-saver-studio
```

### Uninstall

Move the app-created shortcut to the Trash. If you used the legacy cask, remove it first with `brew uninstall --cask guerrerocarlos/tap/storage-saver-studio-app`. If the formula remains installed, run

```sh
brew uninstall guerrerocarlos/tap/storage-saver-studio
```

Uninstalling does not delete your photos or saved settings. Quit any existing
Storage Saver Studio or Photo Lab instance before launching the Homebrew copy. The command-line exporter
is available as `sss-cli --help` (also `storage-saver-studio-cli --help`).

If you previously installed the `photo-lab` formula, the new package can be
installed alongside it using the commands above. Your editing session and
`.photolab.json` sidecars remain compatible. Use the new launcher going forward;
the old package and manually installed app are not automatically deleted.

## Build from source (development)

Install Xcode Command Line Tools and [Homebrew](https://brew.sh), then:

```sh
git clone https://github.com/guerrerocarlos/storage-saver-studio.git
cd storage-saver-studio
./setup.sh
open "$HOME/Applications/Storage Saver Studio.app"
```

Run `./setup.sh` when upgrading from a build with HEIC export. It installs libavif and rebuilds the JPEG HDR library with HEIF disabled. HEIC import uses the platform decoder. Older HEIC output selections migrate to AVIF SDR or PQ HDR.

Rebuild after changing source: `./macos-photo-lab/build.sh`. Quit and reopen the app.
Setup installs LibRaw, libjpeg-turbo and libavif (AV1), builds pinned libultrahdr v2.0.2 with dual ISO/XMP gain-map metadata, then compiles and signs the Swift/C++ app. The app bundles its native libraries and learned profile; no interpreter, virtual environment, helper subprocess, or repository checkout is needed at runtime. Build on the intended macOS version (Homebrew bottles can target newer macOS releases).
No original photos or private reference images are included.

Storage Saver Studio was formerly Photo Lab (and SS Photo Lab). The bundle identifier remains
`com.ssphoto.lab`, and preferences and saved settings retain their existing
locations for compatibility (including the legacy `SS Photo Lab` Application
Support directory). If upgrading, quit the old app and open `Storage Saver Studio.app`;
the build does not remove the old app bundle.

- [App documentation and controls](macos-photo-lab/README.md)
- [Pending features and version 2.0 film simulation plan](docs/PENDING_FEATURES.md)
- [Discovery and benchmark log](docs/PHOTO_BENCHMARK_2023.md)
- [Learned profiles](profiles/)
- [Development handoff](AGENTS.md)

Save (⌘S) writes a photo into the chosen folder and its format-specific settings sidecar (e.g. `IMG_1234.jpg.sss.json`) into the hidden `.sss/` subfolder; subsequent saves reuse the folder and replace that session’s exported pair. A floating top-of-image notice confirms the actual saved destination without resizing the preview. Use ⌘⇧S (Save As) to choose a destination again and save selected photos. The Save dropdown offers Set Save Path (choose a folder without writing files) and Save All (save every carousel photo without changing the selection). Choose **Save all except rejected (X)** to save picked and unmarked photos in the current carousel. Drop the sidecar onto the viewer to reuse the settings, or drop an exported JPEG/AVIF to reopen the original source photo and restore its edits. Studio uses the matching sidecar first and embedded settings when the sidecar is missing. New sidecars include the original local source path.

### Folder defaults

Choose **File → Save Folder Defaults…** to write the current editor settings to
`.sss/default.sss.json` in the selected photo's source folder. Newly imported
photos in that exact folder start with those settings instead of inheriting
the last active photo. Existing per-photo edits and exported-image sidecars
take precedence; subfolders do not inherit a parent folder's defaults.
Ordinary JPEGs still start in SDR unless the input contains calibrated HDR.
The defaults file may also contain compact clipboard settings or a full
editor snapshot. Existing `.photolab/` folders and `.photolab.json`
sidecars remain readable and are not modified.

A batch-generated output folder can contain a single immutable
`.sss/default.sss.json` with `sss_folder_defaults_version: 1`,
`original_folder` (the absolute Default Origin directory), and
`pipeline_preset` (the shared compiled recipe). Open or drop `AAA.jpg`
to find a unique compatible `AAA.*` directly in that origin directory,
case-insensitively. A RAW recipe selects RAWs rather than paired JPEGs.
Missing or ambiguous matches are explicit errors; no recursive search.
The existing output becomes the comparison reference and creative auto
exposure is measured again from the original using the shared recipe.
No per-image entry or update to the default is required. Specific sidecars
still take precedence, and legacy folder defaults with an explicit
`originals` mapping remain readable. The CLI accepts the same recipe via
`--preset`; native and Light engines can differ in pixels or metadata.

The CLI uses each source folder's default when `--preset` is omitted:

```sh
sss-cli --source /path/to/folder/a.CR3 /path/to/folder/b.CR3 --out NEW_DIRECTORY
```

An explicit `--preset` overrides folder defaults. The Linux/Light CLI
requires a compiled pipeline recipe (included in files saved by the app);
the macOS CLI also accepts compact/editor snapshots.

The macOS CLI defaults to adaptive CPU/RAM-bounded parallel exports. For controlled benchmarks, `sss-cli --preset settings.json --source a.CR3 b.CR3 --out NEW_DIRECTORY --jobs 2 --threads 3` overrides the number of concurrent exports and per-export CPU threads; at most four jobs and the product may not exceed available logical CPUs. Explicit overrides can increase memory use.

Apply portable sidecars or legacy pipeline presets with `storage-saver-studio-cli --help`
(Homebrew) or `"$HOME/Applications/Storage Saver Studio.app/Contents/MacOS/storage-saver-studio-cli" --help`
(source build).

### HDR sources and auxiliary images

Calibrated gain-map images and recognized PQ HDR images start in HDR mode. Ordinary rendered photos start with neutral SDR edits. The auxiliary-map button beside Eye shows embedded gain, depth/disparity and portrait/semantic mattes when present. It provides brightness, contrast, invert, separate lossless AVIF export and an exact original JPEG or AVIF copy. For calibrated HDR, the HDR strength control adjusts the rendered export. Non-HDR map edits are standalone; the original portrait container is not modified or reconstructed in compressed exports.

```sh
sss-cli --preset settings.json --source photo.jpg --out new-folder --preserve-jpeg
```

This opt-in batch policy keeps JPEGs neutral, uses existing calibrated HDR through ImageIO/Core Image (then re-encodes it with native JPEG/AVIF output), and never synthesizes HDR for ordinary SDR JPEGs. If an embedded map exists but cannot be calibrated, the original JPEG container is copied unchanged with receipt `hdr_source: uncalibrated_original_preserved`, even if it exceeds the requested resolution. RAW presets remain unchanged. No originals are deleted or modified.

## Experimental native Linux CLI

The [Linux SSS pilot](linux-sss/README.md) ports the RAW-to-JPEG CPU path to C++17/OpenMP for x86-64 Linux/WSL, using the same native image equations and codec APIs. It accepts CR2/CR3, identity crop and SDR/Ultra HDR JPEG output only. Supports bounded concurrent native rendering with `--jobs` and a portable independent `sss-verify` validator. It is a separately benchmarked experimental engine, not a drop-in replacement for the macOS app or Apple ImageIO auxiliary-map path.

## Resume the last editing session on another Mac

The optional snapshot in `profiles/handoff/` contains the last saved adjustment values, custom curves, and both output configurations (no RAW/reference paths or images). Install it before opening the app, or quit/reopen after copying:

```sh
mkdir -p "$HOME/Library/Application Support/SS Photo Lab/Saved Settings"
cp -Rn profiles/handoff/* "$HOME/Library/Application Support/SS Photo Lab/Saved Settings/"
```

Open your RAW and choose **File → Load Settings…**, then select the Last Mac Editing Session folder or its settings.json. The two built-in profiles are created automatically; the snapshot also includes a compiled portable pipeline preset. Original/reference photos must be supplied separately.

Run all native Swift and C++ checks (from an interactive macOS session): `./test.sh`.

## Versioning and releases

`VERSION` is the single source of truth for the app bundle and release tag.
To publish a new version:

```sh
./scripts/bump-version.sh 1.0.1
# Review and optionally refine CHANGELOG.md, then:
git add VERSION CHANGELOG.md
git commit -m "Release 1.0.1"
git push origin main
```

The [release workflow](.github/workflows/release.yml) runs when `VERSION`
increases on `main`. It packages and tests the installed Linux editor on Ubuntu, builds and tests Apple Silicon (arm64), creates
a verified DMG (including standalone dylib linkage and CLI launch checks), generates release notes (using the version's changelog entry,
or commit subjects if none exists), and publishes a `vMAJOR.MINOR.PATCH`
GitHub release with both installers, the prebuilt macOS archive, changelog and checksums. The Homebrew job verifies the archive, builds and tests an Apple Silicon bottle, checks installation and removal of the Finder shortcut, then uploads the bottle to the release.

As soon as the bottle is available, start the shared tap update.

```sh
gh workflow run releases.yml --repo guerrerocarlos/homebrew-tap -f project=storage-saver-studio
```

Wait for the [tap workflow](https://github.com/guerrerocarlos/homebrew-tap/actions/workflows/releases.yml) to succeed. Before marking any release complete, confirm the version in [Formula/storage-saver-studio.rb](https://github.com/guerrerocarlos/homebrew-tap/blob/main/Formula/storage-saver-studio.rb) and [Casks/storage-saver-studio-app.rb](https://github.com/guerrerocarlos/homebrew-tap/blob/main/Casks/storage-saver-studio-app.rb) matches the latest stable GitHub release. If the update fails, fix the cause and rerun it.

Routine commits
without a version bump do not trigger releases, except for workflow, packaging or native test fixes
when the current version has no tag. Manual workflow dispatch can also retry
an unpublished version from the corrected main branch without overwriting an
already published release. Hosted headless CI tests CPU fallback and independently decodes Ultra HDR JPEG with libultrahdr to verify the gain map and reconstructed HDR pixels. It may skip
window-server tests; run `./test.sh` locally
for the full GPU and interactive test suite.

Save All and filtered batch saves are available while browsing the grid. The grid shows white hearts for picks and X marks for rejections. Carousel photos with a successful export show a white diskette at the top right.
