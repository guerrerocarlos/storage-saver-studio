# Storage Saver Studio Web

Build a single file that includes the interface, processing workers, sample photos, WebAssembly image engine, codecs and third-party notices. Once built, you can copy the HTML file to another computer, open it directly in Chrome, or serve it unchanged on a static site. No API, server, account, local helper or network connection is required to edit and export.

## Build and verify

Use Node.js 22, npm, Bash, Git, Python 3, CMake, Make and Google Chrome. The first build needs internet access to fetch the pinned Emscripten SDK and codec sources into the ignored `.deps/` directory. Start at the repository root.

```sh
cd web
npm ci
npm test
open -a "Google Chrome" dist/index.html
```

`npm run build` builds without running tests. The source `index.html` is a template. Distribute **dist/index.html**. The generated content security policy hashes the inline script, so HTML minification or script injection after building can break the application.

The test runs Chrome offline with Playwright, exercises the sample gallery, generates a Bayer DNG and an EXIF-oriented JPEG, and checks downloaded images, ZIP entries, settings, metadata and selection behavior. It checks for unexpected network requests and page errors. The tests also restore and clear an IndexedDB session, exercise the origin-private file system (OPFS) on an intercepted localhost page, inspect the AVIF transfer tags and re-export a generated Ultra HDR JPEG. On WebGPU machines they simulate an HDR-capable display to check float16 texture uploads and the H shortcut. This cannot verify a physical monitor's highlight brightness. Use `SSS_CPU_ONLY=1 npm test` to test the WebAssembly fallback. Current Chrome is the tested target. Support for OffscreenCanvas, WebAssembly, workers, browser decoders and available memory varies on other browsers and phones.

## W7S deployment

[Open the hosted editor](https://carlosguerrero.com/app/storage-saver-studio). The app uses the existing W7S deployment for `carlosguerrero.com`. The build compresses the worker and its WebAssembly codecs together. The browser uses `DecompressionStream` once at startup and reuses the worker script locally. The web tests check the 10 MB W7S file limit.

To publish an update, run `npm test` here. Copy the editor and its assets into the sibling [site repository](https://github.com/guerrerocarlos/carlosguerrero.com) and follow the [site runbook](https://github.com/guerrerocarlos/carlosguerrero.com/blob/main/docs/agent/RUNBOOK.md#storage-saver-studio) to verify and publish.

```sh
cp dist/index.html dist/manifest.webmanifest dist/studio-*.png ../carlosguerrero.com/public/app/storage-saver-studio/
cp dist/studio-sw.js ../carlosguerrero.com/public/app/
```

Keep the service worker at `/app/studio-sw.js` so its registration covers the original URL without a trailing slash. Its scope is limited to `/app/storage-saver-studio`. The cache contains the editor, manifest and two icons. Every build computes a revision from their contents and the worker source. Chrome fetches changes in the background and activates a complete update when all Studio tabs and windows close. User photos and edits stay in separate session storage. The local HTML file and Qt package still work without these assets.

## Desktop installation

- **Windows and Linux** — Open the hosted editor in Chrome or Edge, choose **Download app** next to Reference and confirm. If the browser prompt is unavailable, the button shows menu instructions. The install button disappears in standalone windows. In Help, check for offline readiness before disconnecting. Clearing site data can remove cached files and saved sessions.
- **File integration** — On supported browsers, choose Studio from **Open with** and grant access to the selected photos. Drag and drop and Ctrl+O also work. In the installed app, Ctrl+S opens a system save picker when available. Single exports use JPEG or AVIF and batches or settings use ZIP. Use a different filename from any open original or reference. Browser tabs keep their normal download behavior. Codec support and memory limits match the web editor.
- **Linux alternative** — The [Qt package](../linux-desktop/README.md) is still available from [GitHub Releases](https://github.com/guerrerocarlos/storage-saver-studio/releases/latest). Its remembered session is separate from Chrome.
- **macOS** — **Download for Apple Silicon** shows [setup, local signing and update instructions](../README.md#install-with-homebrew-macos-15). One command installs the shared tap formula and opens Studio. **Copy command** works in fish, zsh and Bash. Homebrew prompts for trust, verifies the Apple Silicon release, and signs it locally. Studio creates the shortcut in `/Applications` on first launch, falling back to `~/Applications` when needed. If the guide shows an update notice or older commands, save your work, close all Studio tabs and windows, then reopen Studio.

## Editor layout

The toolbar follows the macOS editor. Choose JPEG or AVIF, quality, resolution and crop on the left. Use the HDR display switch and **Curves / HDR / Edit** selector on the right. Click the active panel again to hide it and its scope. The JPEG **Opt.** and **Prog.** checkboxes use white checkmarks on gray, with system colors in forced-colors mode. The **Save** pill downloads the selection. Its chevron opens Save All, Output settings, Local session and Help. Use the settings icon beside Format for metadata, web recipes and precise quality settings.

- The default sidebar is 340 pixels wide. Drag its left edge, the divider below the scope or the handle above the filmstrip to resize. Double-click a divider to reset it. These layout preferences are stored independently of photo sessions. Narrow screens use a stacked layout with smaller controls.
- Select the filename below the image for a persistent original, **Adjustments Preview** for the processed image or the output format for a compressed preview. Hold Space or Eye for a temporary comparison. A red status dot indicates work in progress and green means idle. After two seconds of preview processing, reference loading or export, a small spinner appears next to the red dot until processing finishes. The filmstrip orders photos from oldest on the left to newest on the right. It uses the file modification date until JPEG or RAW metadata supplies a capture time. Virtual copies stay with their source. The filmstrip shows filenames, review marks and thumbnail status. Hover to see the source thumbnail.
- **Curves** opens the luminance and RGB graphs. Click empty space to add a luminance point, drag it immediately, or double-click an interior point to remove it. The curve bends smoothly through the points in both Linear and Shadow detail. Moving one point leaves the others fixed. The graph, preview and export use the same interpolation. Older sessions and recipes retain straight segments until you edit the luminance curve. RGB offers 13 fixed coefficients per channel with channel and range selectors. Select a handle and use ↑/↓ for small changes, or hold Shift for larger steps. The header switch bypasses both graphs without discarding edits.
- JPEG and AVIF remember their own quality and HDR settings. SDR JPEG uses libjpeg-turbo with chroma sampling, optimized Huffman tables and progressive scans. Choose 0.7K (720 px on the long edge), 1K (960 px), 2K, 4K, 8K or Native, or type a custom fit box on desktop. Output preserves aspect ratio and never enlarges the source.
- Command-X enters image-only mode and Escape exits. Command-1 fits the photo, Command-0 shows the preview at 1×, Command-2 through Command-8 set magnification, and Command-Plus or Command-Minus step zoom when the browser passes the shortcuts through. Use the bottom controls if the browser reserves a shortcut.

## Working with photos

- Import files or drop them onto the page. Your first import replaces the seven sample photos. Later imports append to the strip. Try JPEG, PNG, WebP, DNG and camera RAW files supported by the bundled LibRaw build. Rendered imports use your browser’s image decoder, including AVIF, HEIC/HEIF, TIFF, BMP and GIF where available. HEIC support varies by browser. No HEVC codec is bundled.
- For RAW files, open **Edit → RAW development** to choose white balance, demosaicing and highlight recovery. RAW EV, highlight preservation, auto brightness, denoise, median passes and FBDD are independent of creative edits. Bypass development to return to the default decode while retaining your values.
- Drag a slider, scroll horizontally over it, use Shift with the mouse wheel or enter a number. With natural scrolling, swipe right to increase the value and left to decrease it. Vertical scrolling moves the panel. Each wheel gesture creates one undo step for photo adjustments. Double-click a slider to reset it. Bypass all adjustments or individual groups. Adjust the luminance curve and 12 OKLab color ranges independently. The scope menu includes a histogram, luma waveform, RGB parade and vectorscope.
- Drag the crop handles, choose a ratio or rotate in quarter turns. Hold Shift to resize freely. Press Return to apply or Escape to cancel. Command-click Crop (Ctrl-click on Windows and Linux) to reset crop and rotation for the selection. Scroll to zoom and drag to pan.
- Hold Space for the original or press B to compare side by side. Attach a display-only reference in Edit or Option-drop one image on the left half of the viewer. Hold Control-Space to see that reference. Copies inherit the link. Attaching a reference does not change export pixels.
- Shift-click a range, Command-click individual photos, or press Command-A for all. Shift-Left and Shift-Right extend or shorten a range one photo at a time. Use P or Z to pick, X to reject and U to unmark. Repeating a key keeps the mark in place. Use Command-D for virtual copies, Command-C/V for internal edit transfer and Command-Z to undo. Use Control for Command on Windows or Linux. Delete removes photos from this session only.
- Choose **Save → Output settings** for compression preview, RAW and JPEG metadata and settings. A single export downloads an image. Multiple exports or settings download as one ZIP. Download location and completion belong to the browser. Export before closing unless you enable session storage.
- To reuse a recipe, enable **Include web settings in ZIP**, extract the archive, select photos and drop one JSON file on the page. It restores edits, crop, format, quality and size. Local metadata and ZIP choices stay unchanged. Web JSON is separate from the desktop sidecar format.

## Saving a session

Photos stay on the device. By default the session lives in memory. Choose **Session → Remember session** and wait for **Saved in this browser** before closing. Reopen the same address in the same browser profile to resume. The saved session includes source and reference copies, virtual copies, edits, review marks, selection and output settings. Undo history lasts only until the page closes.

The editor saves a small manifest in IndexedDB and stores each distinct imported file once in OPFS when available, with an IndexedDB fallback for local HTML files. Turning the switch off removes stored copies and keeps the open photos editable. Browser quotas, clearing site data or private browsing can prevent persistence. Keep your originals and export finished work separately.

## HDR and AVIF

Choose JPEG or AVIF in the toolbar, open the **HDR** panel and use the **HDR** switch to turn HDR output on or off for the current format. **Ultra HDR JPEG** includes an SDR base and an embedded gain map. Odd dimensions round down to even pixels. **AVIF · 10-bit** encodes SDR and **HDR AVIF · PQ** encodes 10-bit AV1 with the ST 2084 transfer function, BT.709 primaries and 203-nit SDR white. AVIF export works independently of the browser's ability to open AVIF. The adjustments preview skips expensive AVIF and Ultra HDR encoding. Select the file preview to request an encode at preview resolution and an estimated size. If the browser cannot decode that file the editor returns to adjustments and shows a notice.

Use **HDR mapping** for highlight boost, headroom, scene scale, threshold and transition. For Ultra HDR JPEG, configure gain map downsampling, quality, gamma, preset and RGB encoding separately. Supported upright Ultra HDR JPEGs use the decoded linear rendition to recover the source gain. When the editor detects a JPEG gain map it cannot calibrate or orient, it refuses HDR processing. Choose an SDR output or keep the original. For ordinary SDR and developed RAW photos the editor generates highlight expansion from the available tones. Clipped source detail cannot be recovered that way.

On a compatible high-dynamic-range display, WebGPU presents linear half-float pixels. Hold **H** to compare SDR or turn off **HDR display**. The fallback preview, file comparison and scopes use the SDR rendering. Display preferences never change the exported file.

## Processing and limits

The preview worker keeps one developed sample and one pending update. Separate workers prepare thumbnails and full exports from source files. The 1440-pixel preview does not limit final resolution. Defaults are JPEG at quality 40, a 3840-pixel long edge, original aspect and no enlargement.

The browser and macOS CPU renderer share `shared/Pixel.h` for light, OKLab color and generated HDR gain. Live adjustments use WebGPU when available. Final color processing runs in WebAssembly. RAW development and the base editing surface use 8-bit sRGB, with linear float16 for the HDR rendition. Resampling, curves, detail processing and codec choices differ from macOS, so results can vary. Use the native app for lossless AVIF, fine-angle straightening and desktop profiles.

Transparency flattens onto white. RAW and JPEG inputs can pass selected EXIF fields including timestamps, camera and lens information, exposure, serial numbers and GPS to JPEG and AVIF outputs. Disable **Keep RAW and JPEG EXIF and GPS** to omit those fields. The browser uses the fields available from LibRaw for RAW photos. It omits private maker notes, source XMP and unsupported tags.

Large RAW files and HDR buffers must fit in browser memory. Output rasters are capped at 64 megapixels and 16384 pixels on either edge. Batches render sequentially and hold compressed results in memory until the ZIP downloads. Split large batches if memory is limited.

## Sources and credits

The build uses [LibRaw 0.22.1](https://github.com/LibRaw/LibRaw/tree/0.22.1) under CDDL 1.0 via [libraw-wasm-nothread](https://github.com/garbarok/libraw-wasm-nothread), Lucide icons, piexifjs and fflate. See Help → Credits and licenses in the generated file.

[build-codecs.sh](build-codecs.sh) pins libavif, libaom, libjpeg-turbo and libultrahdr. The offline worker builds libaom as a single-threaded AV1 encoder with high-bit-depth support. [compile.sh](compile.sh) links the static libraries with [engine.cpp](engine.cpp). The HTML includes the dependency notices.

Old HEIC selections reopen as AVIF. Saved PNG or WebP export selections reopen as JPEG. Original photos and existing downloads remain unchanged.

The bundled sample JPEGs come from [Unsplash](https://unsplash.com/license). Each filename in `samples/` is the photo ID in its source URL.

- [1464822759023-fed622ff2c3b](https://images.unsplash.com/photo-1464822759023-fed622ff2c3b?w=1920&q=85&fm=jpg)
- [1470071459604-3b5ec3a7fe05](https://images.unsplash.com/photo-1470071459604-3b5ec3a7fe05?w=1920&q=85&fm=jpg)
- [1470770841072-f978cf4d019e](https://images.unsplash.com/photo-1470770841072-f978cf4d019e?w=1920&q=85&fm=jpg)
- [1470770903676-69b98201ea1c](https://images.unsplash.com/photo-1470770903676-69b98201ea1c?w=1920&q=85&fm=jpg)
- [1500534623283-312aade485b7](https://images.unsplash.com/photo-1500534623283-312aade485b7?w=1920&q=85&fm=jpg)
- [1501785888041-af3ef285b470](https://images.unsplash.com/photo-1501785888041-af3ef285b470?w=1920&q=85&fm=jpg)
- [1519681393784-d120267933ba](https://images.unsplash.com/photo-1519681393784-d120267933ba?w=1920&q=85&fm=jpg)

During an export, the Save button shows a spinner until all files finish. A notice at the top of the live view confirms completion or reports any failed saves.
The Save spinner includes a processed/total image count. Failed images count as processed and are reported in the completion notice.
