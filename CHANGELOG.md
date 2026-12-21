# Changelog

## [1.5.0] - 2026-12-21

- SSS Light now selects Metal on macOS or CUDA on Linux and WSL when available. Supported RAW processing, exposure sampling, resizing, tone, color, sharpening and smoothing run on the GPU, with automatic CPU fallback.
- Compatible RAW files skip an intermediate bitmap copy. NVIDIA builds with nvJPEG can keep the image on the GPU through baseline JPEG encoding. Use `--jpeg-encoder cpu` to retain libjpeg-turbo while accelerating image processing.
- Export reports and sidecars show which GPU, RAW stages and JPEG encoder ran. The [GPU guide](https://github.com/guerrerocarlos/storage-saver-studio/blob/v1.5.0/docs/SSS_LIGHT.md#gpu-acceleration) includes setup instructions and measurements on Apple M2 and GeForce RTX 5070.
- The [README](https://github.com/guerrerocarlos/storage-saver-studio/blob/v1.5.0/README.md) now shows Studio’s Editing, HDR and Grid views.

**SSS Light CLI** is a separate build. Download the [v1.5.0 source](https://github.com/guerrerocarlos/storage-saver-studio/archive/refs/tags/v1.5.0.tar.gz), install the [build dependencies](https://github.com/guerrerocarlos/storage-saver-studio/blob/v1.5.0/docs/SSS_LIGHT.md#build-and-run) and run `./linux-sss/build-light.sh ./sss-light-cli` from the extracted directory. The desktop installers and Homebrew package contain Studio and do not install SSS Light.

## [1.4.0] - 2026-12-20

- On macOS, Studio now prefers Apple File Conduit (AFC) for importing selected photos and using **Copy To…** with trusted USB iPhones and iPads. The device header shows the last transfer method. Studio falls back to Image Capture if it cannot safely match or read a photo.
- Browse external drives one folder at a time, edit photos in place, drag folders into the sidebar and eject drives from Studio. Added folders include their subfolders.
- See progress while a phone or camera library loads. Large grids request visible thumbnails first and give the carousel priority.
- Copy all supported device photos to a folder with progress, verification, retries and a Stop button. Originals stay on the device.
- JPEG and AVIF exports retain more capture metadata and embed Studio edits, the original filename and source timestamps to help locate originals.
- Choose **1K** (960 px) or **0.7K** (720 px) on the longest edge. Both preserve the aspect ratio and avoid enlarging smaller photos.
- The macOS grid clears and disables the editing panel selector. Opening a photo restores the previous panel. The HDR switch now reads **HDR**.

## [1.3.0] - 2026-12-17

- Browse local folders and connected USB cameras, including the Fujifilm X100VI and Canon EOS R. Camera previews are cached for offline browsing, while selected originals import in the background with the active photo prioritized. Locally copied CR3 files use their embedded RAW thumbnail if ImageIO cannot provide one.
- Zoom photo grids with keyboard shortcuts or a trackpad pinch. Drag-select ranges, extend selections with Shift-arrow, double-click to edit, and return to each grid's remembered scroll position.
- Browse combined **All Photos** and per-device grids. Remove devices with their cached previews, see offline status inline, and reuse camera previews in the carousel.
- Set Picked or Rejected marks with P/Z and X, then clear them with U. Review marks appear in the grid and carousel. The carousel sorts oldest to newest, with the newest photo on the right.
- Save batches from the grid, including **Save all except rejected**. The Save control shows export progress and a processed count, reports the finished destination and opens it in Finder. The displayed file-size estimate uses the export encoder.
- Reset crop with Command-click. Crop frames adapt to image orientation and show directional resize cursors.
- See JPEG quality and AVIF quantizer values in encoder-native units, sorted by increasing output quality. The toolbar shows the installed version and available Homebrew updates.

## [1.2.2] - 2026-12-14

- The macOS Luminance curve starts with larger endpoint dots and Bézier handles aligned to the curve. Click to select a point and drag each handle in either direction.
- Delete removes the focused luminance point. Removing photos from the carousel asks for confirmation and keeps the original files.
- macOS ignores videos and other non-photo files in drag-and-drop imports, including mixed drops with photos.

## [1.2.1] - 2026-12-13

- The Homebrew app now adds a Finder shortcut on first launch. Restore it from Storage Saver Studio → Add to Applications.

- Use default image orientation for Qt 6.4 and bound Linux installer smoke tests (4ae23a1)
- Default to Histogram on macOS, Linux and web and preserve saved scopes (e785195)
- Label desktop downloads by platform and place them beside Reference (ec59fc7)
- Match web slider scroll direction to macOS (0ca94ea)
- Install Studio as an offline PWA on Windows and Linux and guide Mac users through Homebrew (f805d38)
- Use Studio's cached app icon in browser tabs (6b291cc)
- Label the Mac install button Install for Apple Silicon (4a8e4fa)
- Install prebuilt Studio through Homebrew with a managed user Applications shortcut (2ad661a)
- Update Homebrew bottle and Finder shortcut for v1.2.0 (4833c57)
- Guide Mac users through the prebuilt Homebrew install and Finder shortcut (a558840)
- Make Studio's Homebrew commands work in fish, zsh and Bash (6eafb70)
- Simplify the Mac install to tap, install and launch with interactive trust (9a2cdc2)
- Keep Studio's three Homebrew commands on separate lines and flag pending updates (eed94ba)
- Handle existing SSH taps in the three-line Studio installer (00d6ddd)
- Install the Homebrew shortcut in Finder’s Applications folder by default (99dce77)
- Move Homebrew distribution to guerrerocarlos/tap and publish migration mappings (20b8331)
- Keep quit instructions specific to Studio upgrades (bb28628)
- Use Download on Studio desktop buttons and Homebrew guidance (959ed2a)

## [1.2.0] - 2026-12-12

- Install the Linux desktop editor on Debian and Ubuntu. Open files from your file manager and save JPEG, Ultra HDR JPEG, AVIF and PQ HDR AVIF through a native Save dialog.
- Edit photos offline in the browser with RAW development, batch export and optional local sessions. Download the matching Linux or Apple silicon installer from the toolbar.
- Click to add smooth luminance curve points. Scroll horizontally to adjust sliders.
- Import additional image formats where the platform supports them. Export JPEG or AVIF in SDR or HDR. The Mac toolbar now includes AVIF speed and lossless settings.

## [1.1.0] - 2026-12-12

### Editing and comparison

- Open and recompress JPEGs directly, inspect embedded gain maps, and preserve calibrated HDR. JPEG and HEIC exports retain more capture metadata and report the encoded dimensions.
- Crop, rotate and straighten photos non-destructively. Hold Space to compare the same region with the unedited original.
- Switch between original, adjusted and encoded previews. Pin a histogram, luma waveform, RGB parade or vectorscope above the editing panels.
- Attach a reference photo with Option-drop, compare it with Control-Space, or use synchronized zoom and pan for compatible side-by-side images.
- Bypass Curves, all adjustments or individual adjustment groups without losing edits. Type precise slider values, expand ranges and select individual OKLab hue sectors.

### Photo management and saving

- Drop photos anywhere in the window. Select multiple thumbnails with Command or Shift, mark picks and rejects, create independent virtual copies with Command-D, and undo carousel removals.
- Copy settings as compact JSON and merge changed values with Shift-Command-V. Save folder defaults for new imports and batch processing.
- Find new settings sidecars in the hidden `.sss` folder. Older sidecars remain readable. A checkmark identifies saved photos, and Shift-double-click reveals the latest export in Finder.

### Performance and desktop integration

- Switch photos faster with immediate cached or embedded previews, reusable developed samples and more efficient large carousels.
- Reduce preview latency by sharing original and crop bitmaps, reusing display pixels for encoding changes and drawing scopes in the background.
- Restore window placement and sidebar width, zoom with Command-Plus and Command-Minus, and edit the live UI palette with Command-Comma.
- Check for updates from standalone installations using an authenticated GitHub CLI. This Apple Silicon installer is ad-hoc signed and is not notarized by Apple.

### Command-line tools

- Add RAW metering, per-photo creative exposure and JPEG preservation options. The repository also includes experimental Linux and lightweight SDR batch renderers.

## [1.0.0] - 2026-12-08

- Renamed Photo Lab to Storage Saver Studio while retaining existing settings, RAW references, and portable sidecar compatibility.
- Introduced the native Swift/C++ pipeline, LibRaw, JPEG and HEIC encoding, and genuine Ultra HDR JPEG and HDR HEIC output.
- Added Metal-accelerated image processing, adaptive CPU budgets, parallel batch exports, and reusable GPU resources.
- Added the persistent multi-photo carousel, per-photo preview caching, keyboard navigation, zoom, full-screen image viewing, and selection-aware editing.
- Made Neighbor influence exclusive to the luminance curves editor.
- Added Homebrew installation and automated version-driven macOS installer releases.
- Styled Export and panel selection as pills, removed transient rendering text, and added hold-H SDR display comparison.
- Restricted automated installers to Apple Silicon.
