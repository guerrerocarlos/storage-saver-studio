# Pending features

## Future experiment — H.264 B-frame denoising

Explore whether [weird-silicon's silicon-bframe experiment](https://github.com/alesha-pro/weird-silicon/tree/main/01-silicon-bframe) can serve as an optional denoising path for rendered SDR photos. It encodes a fixed, small denoising network in H.264 B-frames so a hardware video decoder performs the inference. This is an experiment only; do not integrate it into the default image pipeline without a separate quality and performance evaluation on supported Macs.

The current project is specialized for 8-bit RGB noise, small image tiles and video-decoder output. It is not a drop-in RAW/HDR denoiser or a general accelerator for SSS processing. A prototype would need to measure tile stitching, image quality, full-resolution throughput and behavior on real SSS photos against the existing denoise options. The upstream project is MIT-licensed; preserve attribution if any code or artifacts are adapted. No implementation is planned yet.

## Version 2.0 — Film simulation and custom LUTs

**Planned for 2.0.** Choose a film look in **Edit**, preview it on the current photo and adjust its strength. The finished looks should work offline with RAW files and rendered images from any camera. A Fujifilm camera is only needed to make the calibration references.

### Editing experience

- Add a **Film Simulation** card with its own enable switch, a look picker with live thumbnail previews, a **0–100%** strength slider and **Import .cube**.
- Start with the effect off, including when reopening existing edits. Bypass retains the look and strength. At 0% the result matches bypass. At 100% apply the complete transform.
- Allow independent control of grain amount and size. A color lookup table maps input colors to output colors. Grain, sharpening, noise reduction and detail-dependent contrast need separate processing.
- Keep edits non-destructive. Support undo, virtual copies, multi-photo edits, copy/paste, saved settings and sidecar round trips. Keep source files unchanged. Explain that a rendered JPEG may already contain a film simulation.

### 1. Build the photo LUT engine

1. Load user-supplied 3D `.cube` files locally. Validate grid size, domain, sample count and numeric values. Reject invalid or unsupported transforms with a useful message.
2. Define the input and output color spaces, transfer functions and domain of each transform. Develop RAW first, then apply the look in the expected color space with consistent exposure and white balance. Interpolate smoothly and blend by strength. Preserve HDR headroom and verify highlights and saturated colors.
3. Use Metal with a matching CPU fallback. Cache parsed LUTs and preview thumbnails, invalidate affected renders on changes and keep expensive work off the UI thread.
4. Store a stable look identifier, version, strength, bypass and grain settings with the edit. Keep imported LUTs in the app library and report missing files on another machine. Share the same processing order across the editor, carousel, full-resolution export and batch processing.

### 2. Create Fujifilm-inspired photo looks

Target **Classic Chrome**, **Classic Negative**, **Nostalgic Negative**, **REALA ACE**, **PROVIA**, **Velvia**, **ASTIA**, **ETERNA** and **ACROS**. Label these as independently calibrated approximations. The camera also performs scene-dependent processing that a single 3D LUT cannot reproduce exactly.

- Collect X100VI RAFs covering different exposures, daylight, shade, indoor and mixed lighting, skin tones, foliage, skies, saturated colors, neutrals, deep shadows and bright highlights. Reserve a separate set of scenes for validation.
- Use [FUJIFILM X RAW Studio](https://www.fujifilm-x.com/global/support/download/software/x-raw-studio/) with the X100VI connected to render each RAF through the camera processor once per simulation. Hold white balance, exposure, dynamic range, highlight and shadow tone, color and detail settings fixed per scene. Disable grain and other optional effects.
- Render the same files through Studio with a fixed neutral development recipe. Disable automatic brightness changes for calibration. Align and color-manage each pair, exclude clipped or misaligned samples and fit a smooth 3D transform per simulation. Check gray balance and tone response separately, especially for ACROS.
- Keep calibration photos private. Distribute only original or appropriately licensed transforms.

The [Fujifilm X100VI video LUTs](https://www.fujifilm-x.com/global/support/download/lut/) for ETERNA and ETERNA Bleach Bypass expect F-Log or F-Log2 with F-Gamut and convert to BT.709. Applying them directly to ordinary photo RGB would use the wrong input encoding. Only offer such LUTs with an explicit compatible color conversion.

### 3. Validate before release

- Compare held-out scenes against the camera references side by side and measure color and luminance differences. Inspect skin tones, hue transitions, shadow detail, highlight roll-off and gradients for clipping or banding.
- Test identity and known LUTs, strength endpoints, bypass, malformed files, missing LUTs and reopening old sidecars. Compare CPU and Metal results and check preview, thumbnail and exported color consistency for RAW and JPEG, in SDR and HDR.
- Benchmark live strength adjustments and batch exports. Confirm that built-in looks work with the X100VI disconnected.
