# Storage Saver Studio Web

Build a single file that includes the interface, processing workers, sample photos, WebAssembly image engine and codecs and third-party notices. Once built, you can copy the HTML file to another computer, open it directly in Chrome, or serve it unchanged on a static site. No API, server, account, local helper or network connection is required to edit and export.

## Build and verify

Use Node.js 22, npm, Bash, Git, Python 3, CMake, Make and Google Chrome. The first build needs internet access to fetch the pinned Emscripten SDK and codec sources into the ignored `.deps/` directory. Start at the repository root.

```sh
cd web
npm ci
npm test
open -a "Google Chrome" dist/index.html
```

`npm run build` builds without running tests. The source `index.html` is a template. Distribute **dist/index.html**. The generated content security policy hashes the inline script, so HTML minification or script injection after building can break the application.

The test runs Chrome offline with Playwright, exercises the sample gallery, generates a Bayer DNG and an EXIF-oriented JPEG, and checks downloaded images, ZIP entries, settings, metadata and selection behavior. It checks for unexpected network requests and page errors. The tests also restore and clear an IndexedDB session, exercise the origin-private file system (OPFS) on an intercepted localhost page, inspect the HEIC transfer tags and re-export a generated Ultra HDR JPEG. On WebGPU machines they simulate an HDR-capable display to check float16 texture uploads and the H shortcut. This cannot verify a physical monitor's highlight brightness. Use `SSS_CPU_ONLY=1 npm test` to test the WebAssembly fallback. Current Chrome is the tested target. Support for OffscreenCanvas, WebAssembly, workers, browser decoders and available memory varies on other browsers and phones.

## Working with photos

- Import files or drop them onto the page. Your first import replaces the seven sample photos. Later imports append to the strip. Try JPEG, PNG, WebP, DNG and camera RAW files supported by the bundled LibRaw build. HEIC and AVIF input depend on the browser decoder.
- For RAW files, open **Edit → RAW development** to choose white balance, demosaicing and highlight recovery. RAW EV, highlight preservation, auto brightness, denoise, median passes and FBDD are independent of creative edits. Bypass development to return to the default decode while retaining your values.
- Drag a slider or enter a number. Double-click a slider to reset it. Bypass all adjustments or individual groups. Adjust the luminance curve and 12 OKLab color ranges independently. The scope menu includes a histogram, luma waveform, RGB parade and vectorscope.
- Drag the crop handles, choose a ratio or rotate in quarter turns. Hold Shift to resize freely. Press Return to apply or Escape to cancel. Scroll to zoom and drag to pan.
- Hold Space for the original or press B to compare side by side. Attach a display-only reference in Edit or Option-drop one image on the viewer. Hold Control-Space to see that reference. Copies inherit the link. Attaching a reference does not change export pixels.
- Shift-click a range, Command-click individual photos, or press Command-A for all. Use P and X to pick or reject, Command-D for virtual copies, Command-C/V for internal edit transfer and Command-Z to undo. Use Control for Command on Windows or Linux. Delete removes photos from this session only.
- Open Output for quality, size, compression preview, JPEG metadata and settings. A single export downloads an image. Multiple exports or settings download as one ZIP. Download location and completion belong to the browser. Export before closing unless you enable session storage.
- To reuse a recipe, enable **Include web settings in ZIP**, extract the archive, select photos and drop one JSON file on the page. It restores edits, crop, format, quality and size. Local metadata and ZIP choices stay unchanged. Web JSON is separate from the desktop sidecar format.

## Saving a session

Photos stay on the device. By default the session lives in memory. Choose **Session → Remember session** and wait for **Saved in this browser** before closing. Reopen the same address in the same browser profile to resume. The saved session includes source and reference copies, virtual copies, edits, review marks, selection and output settings. Undo history lasts only until the page closes.

The editor saves a small manifest in IndexedDB and stores each distinct imported file once in OPFS when available, with an IndexedDB fallback for local HTML files. Turning the switch off removes stored copies and keeps the open photos editable. Browser quotas, clearing site data or private browsing can prevent persistence. Keep your originals and export finished work separately.

## HDR and HEIC

Choose a format under **Output**. **Ultra HDR JPEG** includes an SDR base and an embedded gain map. Odd dimensions round down to even pixels. **HEIC · 10-bit** encodes SDR and **HDR HEIC · PQ** encodes 10-bit HEVC with the ST 2084 transfer function, BT.709 primaries and 203-nit SDR white. HEIC export works independently of the browser's ability to open HEIC. These formats skip compression previews and size estimates to avoid running full encoders during edits.

For HDR output choose 2×, 4× or 8× headroom and adjust strength. Supported upright Ultra HDR JPEGs use the decoded linear rendition to recover the source gain. When the editor detects a JPEG gain map it cannot calibrate or orient, it refuses HDR processing. Choose an SDR output or keep the original. For ordinary SDR and developed RAW photos the editor generates highlight expansion from the available tones. Clipped source detail cannot be recovered that way.

On a compatible high-dynamic-range display, WebGPU presents linear half-float pixels. Hold **H** to compare SDR or turn off **HDR display**. The fallback preview and scopes are SDR. Display preferences never change the exported file.

## Processing and limits

The preview worker keeps one developed sample and one pending update. Separate workers prepare thumbnails and full exports from source files. The 1440-pixel preview does not limit final resolution. Defaults are JPEG at quality 40, a 3840-pixel long edge, original aspect and no enlargement.

The browser and macOS CPU renderer share `shared/Pixel.h` for light, OKLab color and generated HDR gain. Live adjustments use WebGPU when available. Final color processing runs in WebAssembly. RAW development and the base editing surface use 8-bit sRGB, with linear float16 for the HDR rendition. Resampling, curves, detail processing and codec choices differ from macOS, so results can vary. Use the native app for Apple adaptive HEIC, fine-angle straightening and desktop profiles.

Transparency flattens onto white. JPEG inputs can pass selected EXIF fields including timestamps, camera and lens information, serial numbers and GPS to JPEG and HEIC outputs. Disable **Keep JPEG EXIF and GPS** to omit those fields. Other input and output combinations omit source metadata.

Large RAW files and HDR buffers must fit in browser memory. Output rasters are capped at 64 megapixels and 16384 pixels on either edge. Batches render sequentially and hold compressed results in memory until the ZIP downloads. Split large batches if memory is limited.

## Sources and credits

The build uses [LibRaw 0.22.1](https://github.com/LibRaw/LibRaw/tree/0.22.1) under CDDL 1.0 via [libraw-wasm-nothread](https://github.com/garbarok/libraw-wasm-nothread), Lucide icons, piexifjs and fflate. See Help → Credits and licenses in the generated file.

[build-codecs.sh](build-codecs.sh) lists the upstream repositories, exact revisions and build flags for libheif, Kvazaar, libjpeg-turbo and libultrahdr. It applies the 10-bit padding and encoder configuration changes to a separate libheif source tree. To relink a modified libheif, run `bash build-codecs.sh` from `web/`, edit `../.deps/heif-web/`, then run `cmake --build ../.deps/wasm/heif-web --target heif` and `npm run build`. [compile.sh](compile.sh) links the static libraries with [engine.cpp](engine.cpp) before bundling.

The bundled sample JPEGs come from [Unsplash](https://unsplash.com/license). Each filename in `samples/` is the photo ID in its source URL.

- [1464822759023-fed622ff2c3b](https://images.unsplash.com/photo-1464822759023-fed622ff2c3b?w=1920&q=85&fm=jpg)
- [1470071459604-3b5ec3a7fe05](https://images.unsplash.com/photo-1470071459604-3b5ec3a7fe05?w=1920&q=85&fm=jpg)
- [1470770841072-f978cf4d019e](https://images.unsplash.com/photo-1470770841072-f978cf4d019e?w=1920&q=85&fm=jpg)
- [1470770903676-69b98201ea1c](https://images.unsplash.com/photo-1470770903676-69b98201ea1c?w=1920&q=85&fm=jpg)
- [1500534623283-312aade485b7](https://images.unsplash.com/photo-1500534623283-312aade485b7?w=1920&q=85&fm=jpg)
- [1501785888041-af3ef285b470](https://images.unsplash.com/photo-1501785888041-af3ef285b470?w=1920&q=85&fm=jpg)
- [1519681393784-d120267933ba](https://images.unsplash.com/photo-1519681393784-d120267933ba?w=1920&q=85&fm=jpg)
