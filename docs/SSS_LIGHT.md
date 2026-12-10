# SSS Light: LibRaw audit and SDR-only CPU pilot

The production Mac and Beelink renderers call exactly the same high-level LibRaw C++ API. On Mac the rest of the pipeline uses native Swift/Objective-C++ and Metal; Beelink uses portable C++/OpenMP. The production adaptive Q80 recipe develops RAW only once:

1. `LibRaw::open_file`: container recognition, camera and sensor metadata, geometry/crop/orientation, color matrices and black/white calibration.
2. Configure camera WB, output color 1 (linear sRGB working primaries), gamma 1/1, 16-bit output, auto brightness enabled, highlight mode 2, default demosaic (-1), maximum adjustment threshold 0.75. No RAW EV correction, chromatic aberration multiplier 1/1, no FBDD/median/wavelet denoise. LibRaw internally selects camera-specific decoding and demosaic path; default is not a universal fixed demosaic algorithm.
3. `unpack`: decompress and unpack the sensor samples (CR2/CR3), still before normal developed RGB.
4. `dcraw_process`: sensor conversion, black correction/scaling, WB, demosaic, highlight handling, camera-to-output color conversion and auto brightness processing as applicable to the file. LibRaw is not just a container parser. See [C++ API](https://www.libraw.org/docs/API-CXX.html) and [output parameters](https://www.libraw.org/docs/API-datastruct.html).
5. `dcraw_make_mem_image`: generate oriented RGB16 through LibRaw's output path; free with `dcraw_clear_mem`. SSS checks bitmap type, bit depth and three channels, applies valid inset crop in unrotated geometry, converts to float RGB.
6. Outside LibRaw: Lanczos-3 768px exposure sample from that same raster, median linear luminance target 20%, P99 brightest channel ceiling 150%, absolute ±2 EV. Fit to 3840 longest edge, no upscale; identity learned curves and zero learned RGB coefficients, then standard creative exposure/contrast/highlight/shadow/warmth, OKLab saturation/vibrance, Q80 optimized SDR JPEG 4:2:0, ICC and capture metadata. No HDR/gain-map generation for this recipe.

Thumbnail unpacking is used only in the app's thumbnail path, not in production RAW export. JPEG/HEIC/HDR support, UI, learned profile features and Metal are not needed in a restricted pipeline executable; the CPU-only Light target removes the HDR dependency at link time and skips the no-op learned matrix/curve computation on valid identity profiles. It shares the existing CPU implementation rather than rewriting the CR3 decoder. Nonidentity profiles retain the original baseline stage. Metadata still uses ExifTool, and the full LibRaw library is still linked: deleting unused library functions does not inherently speed up active code. No production engine replaced.

## Build and run

On Linux/WSL install C++17/OpenMP, LibRaw, libjpeg-turbo, LittleCMS, nlohmann/json development headers and ExifTool. On macOS Homebrew provides libraw, jpeg-turbo, lcms2, libomp, nlohmann-json and exiftool.

```sh
./linux-sss/build-light.sh /path/to/sss-light-cli
./linux-sss/test-light.sh /path/to/sss-light-cli
/path/to/sss-light-cli --preset ADAPTIVE_SDR_PRESET.json --source PHOTO.CR3 --out NEW_DIRECTORY --jobs 1 --threads 2
```

CR2/CR3 and SDR JPEG only, identity crop; no HDR, HEIC, JPEG input, arbitrary crop or rotation. Same output tree and sidecar format as CPU SSS. New directory required. Stage timings are recorded in stdout and sidecar: RAW open, unpack, processing, RGB16 bitmap + float conversion, resize, baseline, creative, JPEG, metadata; creative auto-exposure receipt separately records meter time. Times exclude independent coordinator verification, transport and publication. `SSS_LIGHT_REFERENCE_BASELINE=1` is a benchmark-only control restoring the original baseline loop.

## First Pro13 benchmark, 2026-12-10

Two 30MP Canon CR3 files; same installed LibRaw 0.22.3, CPU CLI two threads, one image at a time, production preset. Other production jobs were running, no controlled cold/warm repetitions, so timings are exploratory, not throughput claims.

| Mean stage (ms/photo) | CPU reference baseline | Light, same RAW settings |
|---|---:|---:|
| RAW open | 4.5 | 0 |
| RAW unpack | 218.5 | 156 |
| LibRaw processing | 1468.5 | 1600 |
| RGB16 bitmap/float copy | 301 | 467.5 |
| Resize | 119 | 138 |
| Baseline | 456.5 | 92.5 |
| Creative | 1312.5 | 1284 |
| JPEG | 57.5 | 58.5 |
| Metadata | 354.5 | 326.5 |
| Total export (two photos) | 8763 | 8449 |

Both outputs decode to byte-identical RGB pixels versus the unoptimized CPU baseline, same dimensions (2562×3840), metering and JPEG sizes. Against existing Mac native SSS, decoded YUV PSNR 80.20–80.24 dB and matching exposure meters, not byte-identical files. Mac native CLI took 5584ms total on these same two files; Metal remains faster than portable CPU here. Light executable is ~319 KiB excluding linked libraries. No HDR or HEIC linkage. CLI guard tests for both full and Light targets passed.

Exploratory bilinear demosaic (`raw_options.demosaic=0`) reduced LibRaw processing to 460ms mean from 1600ms, total 6027ms from 8449ms (same Light executable); JPEG PSNR versus default 47.32–47.67 dB. Meter offsets stayed equal on these two photos; image pixels differ and potential fine-detail/moire artifacts need visual review on diverse cameras. Not enabled in production. Half-size RAW is not a safe default because it can fall below the 3840px target. For follow-up benchmark larger stratified CR2/CR3 sample on Beelink; prioritize adaptive thread budgets, SIMD/LUT creative stage and eliminating full-resolution intermediate copies while preserving exact orientation, crops, white balance, highlight and color fidelity. A Rust port would still call LibRaw or need to reimplement camera-specific decoding/calibration; evidence currently favors optimizing the C++ stages, not a language rewrite.

## Beelink first optimization pass (2026-12-10)

Owner approved bilinear in annual production (separate pipeline repository); existing verified derivatives remain intact. Light stays experimental. Added an opt-in 16,384-interval linearly interpolated sRGB transfer lookup table (`SSS_LIGHT_FAST_TRANSFER=1`) and releases the resized RAW intermediate after baseline processing in the SDR build. Exact transfer equations remain the default. Full CPU/HDR target is unchanged in rendering behavior.

Built and ran on Beelink x86-64/WSL with four hash-verified Canon CR3 inputs using the new bilinear preset, two concurrent jobs × two threads, at nice 15 while production was active. Stage means:

| Variant | Export ms/photo | Baseline ms | Creative ms |
|---|---:|---:|---:|
| Reference baseline, exact transfer | 7631 | 455 | 1740 |
| Light, exact transfer | 7754 | 272 | 1989 |
| Light, LUT transfer | 4504 | 91 | 1021 |
| LUT repeat | 8774 | 129 | 1355 |
| Exact repeat | 5910 | 184 | 1587 |

Reverse-order repeat wall times 17.63 s LUT / 11.85 s exact. Concurrent load and storage/metadata timing varied greatly; no reliable total throughput gain yet. Creative stage was faster in both LUT comparisons. Default exact Light pixels matched the reference on all four inputs; interpolated LUT YUV PSNR 82.17–84.61 dB versus exact Light, not identical. No LUT deployment to production. Mac and Beelink CLI guard tests passed. Next controlled benchmark should use quiet hardware, a stratified set of RAWs including CR2/CR3, batch throughput and peak RAM, compare EXIF and source integrity, and test SIMD/vectorized color transfer, native capture metadata and reduced intermediate buffers. Do not infer throughput from noisy per-photo stage times.
