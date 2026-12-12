# Changelog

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
