# Storage Saver Studio Web

Build a single file that includes the interface, processing workers, sample photos, LibRaw WebAssembly decoder and third-party notices. Once built, you can copy the HTML file to another computer, open it directly in Chrome, or serve it unchanged on a static site. No API, server, account, local helper or network connection is required to edit and export.

## Build and verify

With Node.js 22, npm and Google Chrome installed, run these commands from the repository root.

```sh
cd web
npm ci
npm test
open -a "Google Chrome" dist/index.html
```

`npm run build` builds without running tests. The source `index.html` is a template. Distribute **dist/index.html**. The generated content security policy hashes the inline script, so HTML minification or script injection after building can break the application.

The test runs Chrome offline with Playwright, exercises the sample gallery, generates a Bayer DNG and an EXIF-oriented JPEG, and checks downloaded images, ZIP entries, settings, metadata and selection behavior. It checks for unexpected network requests and page errors. Current Chrome is the tested target. Support for OffscreenCanvas, WebAssembly, workers, browser decoders and available memory varies on other browsers and phones.

## Working with photos

- Import files or drop them onto the page. Your first import replaces the seven sample photos. Later imports append to the strip. Try JPEG, PNG, WebP, DNG and camera RAW files supported by the bundled LibRaw build. HEIC and AVIF input depend on the browser decoder.
- Drag a slider or enter a number. Double-click a slider to reset it. Bypass all adjustments or individual groups. Adjust the luminance curve and 12 OKLab color ranges independently. The scope menu includes a histogram, luma waveform, RGB parade and vectorscope.
- Drag the crop handles, choose a ratio or rotate in quarter turns. Hold Shift to resize freely. Press Return to apply or Escape to cancel. Scroll to zoom and drag to pan.
- Hold Space for the original or press B to compare side by side. Attach a display-only reference in Edit or Option-drop one image on the viewer. Hold Control-Space to see that reference. Copies inherit the link. Attaching a reference does not change export pixels.
- Shift-click a range, Command-click individual photos, or press Command-A for all. Use P and X to pick or reject, Command-D for virtual copies, Command-C/V for internal edit transfer and Command-Z to undo. Use Control for Command on Windows or Linux. Delete removes photos from this session only.
- Open Output for quality, size, compression preview, JPEG metadata and settings. A single export downloads an image. Multiple exports or settings download as one ZIP. Download location and completion belong to the browser. Export before reloading or closing. Photos, references and undo history are held in memory for this session.
- To reuse a recipe, enable **Include web settings in ZIP**, extract the archive, select photos and drop one JSON file on the page. It restores edits, crop, format, quality and size. Local metadata and ZIP choices stay unchanged. Web JSON is separate from the desktop sidecar format.

## Processing and limits

The editor sends file objects to local workers and never uploads them. A preview worker keeps one developed sample and one pending update. A separate worker resizes filmstrip images. Export uses its own worker and the source file, so the 1440-pixel preview does not limit final resolution. The default is JPEG at browser quality 0.40 with a 3840-pixel long edge, original aspect and no enlargement. Output sizes shown before export are estimates.

The web engine works in 8-bit sRGB. Output is SDR and discards HDR gain maps. It flattens transparency onto white. JPEG-to-JPEG exports can keep selected EXIF fields including timestamps, camera and lens information, serial numbers and GPS. Disable **Keep JPEG EXIF and GPS** to omit those fields. Other combinations omit source metadata. Use the native app for calibrated HDR, HEIC encoding, detailed RAW development controls, fine-angle straightening, desktop profiles and persistent sessions.

Large RAW files must fit in browser memory. Output rasters are capped at 64 megapixels and 16384 pixels on either edge. Batches render sequentially and hold compressed results in memory until the ZIP downloads. Split large batches if memory is limited.

## Sources and credits

The build uses [LibRaw 0.22.1](https://github.com/LibRaw/LibRaw/tree/0.22.1) under CDDL 1.0 via [libraw-wasm-nothread](https://github.com/garbarok/libraw-wasm-nothread), Lucide icons, piexifjs and fflate. See Help → Credits and licenses in the generated file. The native source for the OKLab coefficients and hue interpolation is `macos-photo-lab/native/NativeImage.mm`.

The bundled sample JPEGs come from [Unsplash](https://unsplash.com/license). Each filename in `samples/` is the photo ID in its source URL.

- [1464822759023-fed622ff2c3b](https://images.unsplash.com/photo-1464822759023-fed622ff2c3b?w=1920&q=85&fm=jpg)
- [1470071459604-3b5ec3a7fe05](https://images.unsplash.com/photo-1470071459604-3b5ec3a7fe05?w=1920&q=85&fm=jpg)
- [1470770841072-f978cf4d019e](https://images.unsplash.com/photo-1470770841072-f978cf4d019e?w=1920&q=85&fm=jpg)
- [1470770903676-69b98201ea1c](https://images.unsplash.com/photo-1470770903676-69b98201ea1c?w=1920&q=85&fm=jpg)
- [1500534623283-312aade485b7](https://images.unsplash.com/photo-1500534623283-312aade485b7?w=1920&q=85&fm=jpg)
- [1501785888041-af3ef285b470](https://images.unsplash.com/photo-1501785888041-af3ef285b470?w=1920&q=85&fm=jpg)
- [1519681393784-d120267933ba](https://images.unsplash.com/photo-1519681393784-d120267933ba?w=1920&q=85&fm=jpg)
