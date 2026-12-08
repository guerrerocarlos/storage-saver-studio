# Photo Lab — experimental macOS client

Build and install the native SwiftUI/AppKit app on macOS 15+:

```sh
./macos-photo-lab/build.sh
open "$HOME/Applications/Photo Lab.app"
```

The optional first build argument specifies a different app bundle path.
The bundle records the local repository path; rebuild if moving the repository.
It is locally ad-hoc signed and does not need Luminar. Run
`./setup.sh` from the repository root first to install the project-local
Python environment and Ultra HDR codec plus Homebrew dependencies.
See the [photo benchmark record](../docs/PHOTO_BENCHMARK_2023.md) for
the underlying pipeline. No network requests are made by the app.

## Use

1. Open a RAW photo. **References → Choose Reference A/B** loads independent
   comparison images; switch A/B in the image pane. **Single** shows the
   live result; hold Space to show reference and release to return. **Split**
   shows both. Reference files load asynchronously, so slow removable
   drives do not block the main window. References and last RAW are remembered.
2. **Saved Settings** is a local library. Learned Manual Look is first
   (the V1 learned transform with calibrated V3 color boosts). **Default Settings**
   is the second built-in preset: identity curve, zero RGB regression and
   neutral adjustments, with standard output defaults. Save current
   settings under a new name, or load a saved item. **Reset All** at the top of the unified adjustments panel restores the unlearned identity tone/zero RGB baseline,
   every adjustment, per-format output configurations, 4K/Q40 and zero
   neighbor influence, without deleting saved profiles or references.
   Every slider's individual reset restores its true default only; resets
   do not propagate to neighbors. The last selected slider stays outlined;
   the first click on a different slider selects it without changing its value;
   dragging during that initial click adjusts it normally.
   Horizontal two-finger scrolling selects and adjusts the slider under the
   pointer, or the last selected slider when not hovering one. It uses the same 300 ms idle delay as every other adjustment. Up/Down
   navigates sliders.
   The interface, including Export, remains grayscale while rendering.
   Sliders keep their grayscale appearance. A white line below the live
   preview grows to full width over ten seconds, jumps to full on successful
   render completion, holds for 100 ms, then disappears; the reduction percentage beside the right-aligned output bar is replaced by neutral "Rendering..."; the last known file size stays beside Export. **Undo / Redo** (⌘Z / ⇧⌘Z)
   restores the previous/next complete editing state, including Basic and
   Advanced settings, graph edits, per-format output configurations and preset selections.
   Continuous drags and scroll adjustments are grouped; a new edit discards
   the redo branch. History is session-local and does not undo file exports
   or saved-preset creation.
   Light controls precede Color, then all advanced sections in the same
   scrollable sidebar. A segmented Curves / HDR / Edit / None selector chooses
   the right panel; None hides it. Curves opens a resizable split with the
   editor initially using half the view. A dot beside HDR indicates HDR output is enabled; Curves and Edit also
   acquire a dot after their first actual modification. Marks persist across
   restarts and reset when loading/saving a preset or resetting settings. The grayscale chrome does not alter
   preview pixels; RGB graphs use neutral solid/dashed/dotted lines.
3. Open the inline luminance graph to adjust **Neighbor influence**; the
   control is visible only there, never in the RGB graph/sidebar. Movement
   affects nearby sliders within their logical section by relative range
   and falloff, and the graph spreads luminance output changes across
   adjacent points. Zero is independent; at higher settings the radius and
   weight increase. RGB coefficients remain independent. The graph uses
   direct values only; previous Bézier edits are baked to direct samples
   on migration. Editing resets do not propagate.
4. A dedicated user-initiated preview process caches RAW development at up to
   1440 pixels and reuses styled pixels for encoder-only changes. Full export
   and preset compilation use independent lower-priority worker processes
   and queues, so they do not block subsequent previews. Preference writes
   coalesce on a utility queue; unchanged preview images are not reassigned
   to AppKit on each slider update. All slider
   changes start a render only after 300 uninterrupted milliseconds without another
   change, including during native slider tracking. The white progress line and
   Rendering label start only when processing begins;
   the previous preview stays visible during the debounce. Changing a RAW option redevelops the original.
   **Format** remembers independent JPEG and HEIC configurations: resolution,
   quality, HDR variant, mapping and encoding settings. Choose JPEG (SDR or Ultra HDR) or HEIC
   (8-bit or 10-bit SDR, adaptive HDR or PQ HDR). Quality (Q10–Q100 in tens) and chroma are dropdowns beside the format.
   The top-right HDR segment swaps the sidebar to HDR settings; its internal
   Enable HDR switch controls HDR output independently of panel visibility.
   The toolbar is ordered Format, Resolution, Output, Export. The codec row
   exposes actual encoder controls: SDR HEIC (x265) supports all ten
   speed presets, psnr/ssim/grain/fastdecode tuning, optional TU intra depth
   and complexity, 4:2:0/4:2:2/4:4:4 and codec lossless mode; JPEG supports
   optimized Huffman tables and progressive scans. Ultra HDR uses
   Realtime/Best quality, and Apple HDR HEIC uses its automatic encoder
   (not x265). These settings are saved per output format. Lossless HEVC
   coding does not guarantee lossless RGB if chroma subsampling or
   color conversion occurs. The SDR HEIC bit-depth selector controls both
   encoded preview and export. Switching formats, HDR variants, and undo/redo follow the same 300 ms trailing-edge render delay. Legacy A/B output favorites migrate by their actual JPEG/HEIC family, retaining the active settings.
   The displayed proxy is now the actual selected encoded format at that
   quality, not a separate high-quality JPEG. For smaller export dimensions
   it shrinks to fit. Display HDR depends on the display and macOS.
5. Original bytes are shown beside the RAW name. Choose resolution
   2K/4K/8K/Native or manually edit width/height (Custom fit box, no upscale,
   aspect preserved, even dimensions). Output size estimates scale the
   selected encoded proxy's bytes by pixel area; exact bytes replace the
   estimate following an export with matching settings. If an HDR HEIC
   cannot be generated at the selected settings, the interface labels
   the SDR fallback and does not fabricate an HDR estimate.
   The labeled timing pair below the live preview shows total preview / included encode milliseconds for the
   selected proxy; the ≈ size marker indicates estimated bytes before export. Actual end-to-end export milliseconds appear after an
   export of the exact settings. Changing settings clears the displayed
   matching export measurement until that configuration has been exported;
   switching back restores the matching session measurement.
6. **Export** writes only the currently selected derivative, its preset,
   and a result receipt in a timestamped unique new folder; other encoder
   intermediates are private temporary files. Export encodes only the
   selected output and its required intermediates; it does not generate
   unrelated formats. The receipt records export milliseconds and RAW
   development seconds, plus Apple HEIC encoder timing when applicable. The full RAW is developed
   independently at the selected output resolution. Actual dimensions,
   decode checks and capture metadata are verified by the benchmark.
   Finder and Preview open the completed output. Existing files are not
   overwritten; MASTER and production plans remain untouched.

### Apply saved settings to a RAW file

The app stores each profile under
`~/Library/Application Support/SS Photo Lab/Saved Settings/<name-id>/`,
using the legacy directory name for compatibility with SS Photo Lab. The
bundle identifier remains `com.ssphoto.lab`, so existing preferences are
retained as well. Each profile contains
`settings.json` (editor settings including both format configurations) and
`PIPELINE_PRESET.json` (the active format and all rendering parameters).
Choose **Open saved settings folder** from the menu to find it. Apply that
portable preset without the editor:

```sh
.venv/bin/python macos-photo-lab/apply_saved_profile.py \
  --preset "/path/to/PIPELINE_PRESET.json" --source "/path/to/photo.CR3" \
  --out "/path/to/new-output-folder"
```

You can pass multiple distinct source filenames after `--source`; results
are contained in per-photo subfolders. The destination must not exist.
No saved preset is automatically assigned to SS-PHOTO production.

## Advanced pipeline controls

The unified **Edit** panel exposes the actual learned V1 baseline and distinct
processing stages; values are not Luminar's proprietary internal settings.

- **Baseline:** Learned Manual Look starts with 56 input/output luminance
  knots and 39 RGB coefficients. Default (Reset All) is the identity curve
  and zero RGB coefficients. Inline direct-edit graphs render after idle;
  drag a point or hover with Up/Down (Shift for coarse steps). Neighbor
  influence spreads adjacent luminance output values but not RGB.
  Restore original resets the active curve/matrix independently.
  Linear (default)/Shadow Detail scales and RGB channel/range filters remain.
  Input knots must increase and stay 0–1, output values 0–1, coefficients
  within ±10. Tone/RGB strengths and residual clamp remain separate.
- **RAW development:** camera/auto/daylight WB, demosaic method, highlight
  recovery, FBDD noise reduction, wavelet threshold, median passes,
  exposure/preserve highlights, maximum adjustment threshold, automatic
  brightness, and red/blue chromatic aberration scaling. RAW settings
  re-develop the original, so allow several seconds. Some algorithms depend
  on the installed LibRaw build and may report unsupported options.
- **Color ranges:** 12 OKLab hue sectors with interpolated saturation,
  luminance and rotation; **Detail:** sharpening and smoothing, defaults off.
- **HDR:** brightness strength, headroom cap, RAW scene scale, highlight
  threshold and transition, alongside gain-map controls in the HDR settings group.
- **Output encoding:** per-format HDR variant, resolution,
  quality, SDR HEIC bit depth, JPEG/SDR HEIC chroma, and for HDR the peak display brightness,
  gain-map scale/quality/gamma/channel count, optional min/max content boost recommendations and encoding preset.
  Adaptive/PQ HEIC uses the configured source Ultra HDR JPEG then Apple's
  HEIC encoder; its Apple encoder sampling is not independently configurable.

Internal numerical/color-space invariants (linear 16-bit sRGB RAW pipeline,
linear half-float HDR, standard sRGB color transforms, metadata preservation,
aspect ratio and decode checks) remain fixed. This is not a UI for every
third-party library flag. The app is independent of production SS-PHOTO.

## Verification

On Apple M1 Pro, loaded the calibration RAW once, generated two distinct
1440 × 960 HDR proxies in 390 and 395 ms (UI reported 460 ms), and verified
3840 × 2560 Q40 HDR JPEG plus adaptive and PQ HEIC export. The installed
client was opened with the manual reference and live render, and the
native window and slider controls were inspected. The advanced build was
verified with a live non-default transform and a 1920 × 1280 export at JPEG
Q45/HEIC Q50; the tone/hue/detail/gain-map adjustments changed the preview,
and both HEIC HDR variants decoded with positive HDR headroom. The editable
luminance graph was opened in the native app. The current build verifies
inline direct editing, neighbor falloff and migration of old Bézier settings,
actual encoded proxies for all five format variants, and selected-output
export. Saved profile JSON and exact file bytes verified. The app disables macOS window restoration
(most settings and last RAW are already saved independently).

Run math checks:

```sh
.venv/bin/python macos-photo-lab/test_worker.py
swift macos-photo-lab/test_debounce.swift
swiftc -parse-as-library macos-photo-lab/CurveMath.swift macos-photo-lab/test_curve.swift -o /tmp/ss-photo-curve-test
/tmp/ss-photo-curve-test
```

Slider numeric fields accept typed values in their displayed units; Return or leaving the field applies the value. Left/right adjusts the selected slider by ten displayed increments, Shift+left/right by one (0.01 for fractional units). The Curves segment opens the curve and RGB editor.
