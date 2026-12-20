# SSS Light SDR renderer for CPU and NVIDIA CUDA

The Mac and Beelink renderers share the high-level LibRaw C++ API. SSS Light can also [accelerate RAW processing with CUDA](#raw-development). On Mac the rest of the pipeline uses native Swift/Objective-C++ and Metal; Beelink uses portable C++/OpenMP. The production adaptive Q80 recipe develops RAW only once (bilinear demosaicing after the owner's later approval; earlier tests used the default):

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

CR2/CR3/DNG and SDR JPEG only, identity crop; no HDR, HEIC, JPEG input, arbitrary crop or rotation. Same output tree and sidecar format as CPU SSS. New directory required. Stage timings are recorded in stdout and sidecar: RAW open, unpack, processing, RGB16 bitmap + float conversion, resize, baseline, creative, JPEG, metadata; creative auto-exposure receipt separately records meter time. Times exclude independent coordinator verification, transport and publication. `SSS_LIGHT_REFERENCE_BASELINE=1` is a benchmark-only control restoring the original baseline loop.

## NVIDIA CUDA on Linux and WSL

Use the same dependencies as the CPU build. With `nvcc` on PATH the standard Linux build includes CUDA automatically. Without it the build produces a CPU binary. Use `--cuda` **at build time** to require the toolkit or `--cpu` to omit CUDA. A CUDA-enabled binary needs a compatible NVIDIA driver at runtime. You can move it to a matching machine without installing the compiler there.

```sh
./linux-sss/build-light.sh ./sss-light-cli
./linux-sss/test-light.sh ./sss-light-cli
python3 linux-sss/test-light-backends.py ./sss-light-cli --cuda
./sss-light-cli --preset ADAPTIVE_SDR_PRESET.json --source PHOTO.CR3 --out NEW_DIRECTORY
```

The Python test generates two Bayer DNGs in a temporary folder. Its GPU checks use ImageMagick and require an accessible CUDA device. Omit `--cuda` from the test for CPU and fallback checks only. To target the RTX 5070 directly with CUDA 12.8, prefix the build command with `SSS_CUDA_ARCH=sm_120`.

| Runtime backend | Behavior |
| --- | --- |
| `auto` (default) | Prefer CUDA for every supported stage on the first visible device. Use CPU for unavailable stages or when the GPU fails. |
| `cpu` | Run on CPU without probing CUDA. |
| `cuda` | Require the fused CUDA renderer. Report an error for unavailable devices, incompatible presets or CUDA failures. Camera-specific operations still use LibRaw. |

Choose a device with `CUDA_VISIBLE_DEVICES`. GPU operations share a lock across `--jobs` workers to bound GPU memory. CPU work on other photos can overlap a GPU transfer.

### RAW development

LibRaw reads the sensor file, chooses calibration and white balance, and controls the processing order. Light overrides three of its processing loops on the GPU. The CUDA path keeps the selected demosaicing method, highlight handling, orientation and crop.

| Stage in `cuda_raw_stages` | What runs on the GPU |
| --- | --- |
| `scale` | Apply per-channel black offsets and white-balance multipliers. LibRaw handles repeating black-level maps. |
| `bilinear` | Interpolate the interior of a standard Bayer mosaic when LibRaw calls its linear interpolation loop. LibRaw handles borders, other sensor patterns and other algorithms such as AHD. |
| `camera_rgb` | Apply the three-channel camera matrix and build the histogram that LibRaw uses for auto brightness. |
| `rgb16_to_float` | Convert the oriented, cropped bitmap to linear floating-point RGB on the GPU. |

A RAW kernel publishes its result to LibRaw only after the GPU readback succeeds. Automatic mode can retry a failed loop on the CPU without unpacking the sensor file again. After development, Light keeps the RGB16 bitmap available for CPU fallback until CUDA finishes.

CUDA also resizes the exposure sample and output with Lanczos, samples luminance and brightest channel, and applies fused tone and OKLab adjustments to compatible presets. Custom curves, hue adjustments, sharpening, smoothing and `--kernel exact` use CPU styling while retaining GPU development, metering and resizing in automatic mode. The CPU selects the exposure percentiles and EV, encodes JPEG and writes metadata.

Each JSON report and sidecar receipt lists the completed GPU development stages in `cuda_raw_stages`. The `engine` field identifies the fused CUDA path (`sss-light-cuda`), a mix of CUDA and CPU styling or fallback (`sss-light-hybrid`), or CPU only (`sss-light-cpu`). Check `cuda_device` and `cpu_reason` when present. The `raw_process_ms` timing includes LibRaw's CUDA loops and transfers. The GPU's `cuda_upload_ms` includes RGB16 conversion.

### RTX 5070 RAW comparison, 2026-12-20

The test used Ubuntu 24.04 under WSL, LibRaw 0.21.2 and CUDA 12.8 on Beelink. Each run exported four copies of the same synthetic 6000 × 4000 Bayer DNG using one job and four threads. The input came from `chart` in [test-light-backends.py](../linux-sss/test-light-backends.py) with its default pattern. The preset used `recipe(3840)` with JPEG quality set to 80. Both CUDA builds used the default architecture setting.

| Renderer | First batch | Second batch | Mean |
| --- | ---: | ---: | ---: |
| CPU | 18.01 s | 18.46 s | 18.24 s |
| Previous CUDA build ([47d2adc](https://github.com/guerrerocarlos/storage-saver-studio/commit/47d2adc)) | 12.91 s | 13.15 s | 13.03 s |
| Automatic CUDA with RAW development | 9.68 s | 8.77 s | 9.22 s |

The second round ran in reverse order. Wall time includes startup, development, JPEG encoding and metadata. Moving the four RAW stages to CUDA reduced elapsed time by 29% over the previous GPU build and 49% over CPU on this chart. The first output of each GPU build decoded to identical pixels. CPU versus automatic CUDA measured 77.8 dB PSNR. All paths chose −0.70 EV. These are synthetic results on a shared machine. Camera files, other presets and concurrent batches may perform differently.

### Earlier RTX 5070 comparison before CUDA RAW development, 2026-12-20

Four exports per run of the same synthetic 6000 × 4000 Bayer DNG on Beelink under WSL. The test used one job, four CPU threads, the test script’s adaptive recipe with bilinear demosaicing, a 3840 px long edge and JPEG Q80. Both paths used the same CUDA-enabled binary with `SSS_CUDA_ARCH=sm_120`. Run order was CPU, CUDA, CUDA, CPU. Wall time includes process startup, RAW development, JPEG encoding and metadata.

| Backend | First batch | Second batch | Mean |
| --- | ---: | ---: | ---: |
| CPU | 19.91 s | 20.85 s | 20.38 s |
| RTX 5070 | 13.51 s | 13.61 s | 13.56 s |

CUDA reduced elapsed time by 33.5% on this chart. Both paths chose −0.70 EV, produced 3840 × 2560 sRGB JPEGs and retained camera make and model. The decoded JPEGs differed slightly (77.8 dB PSNR). This small test used a shared machine. Performance on real camera files, other presets and larger concurrent batches remains unmeasured.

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

## Completed SDR Light CLI: buffered RAW, fused color and persistent metadata

The dedicated Light target is now built and installed on macOS and Linux/WSL. It retains full-resolution LibRaw sensor decode and the approved bilinear profile; fit geometry, exposure metering, source signature and selected capture metadata are not weakened. No image upscaling, HDR, HEIC or JPEG input; generic nonidentity tone/hue/detail recipes remain supported using the exact path. Defaults:

- Bounded RAW preload into memory (up to 256 MiB per input) and `LibRaw::open_buffer`, avoiding expensive random reads over WSL NTFS; `--input-file` restores direct file I/O. Larger files use the direct path. Linux memory guard adds the buffer allowance to each active job.
- `--kernel fused`: validate identity tone/zero matrix, then combine the two gamma/linear round trips, creative exposure and OKLab in place. Use a bounded 32,768-interval luminance gain table, exact low-light calculation, and 16,384-interval sRGB output transfer. Fall back to exact when the recipe is not eligible. `--kernel exact` selects the original mathematical path. This is not a bit-exact approximation to the old creative kernel.
- Release LibRaw before allocating the floating raster; release the input buffer as soon as decoding finishes. Avoid the intermediate tone raster when fused.
- `--metadata-process persistent`: independent long-lived ExifTool per C++ worker thread; exact same capture-tag list and explicit per-execute status check. No stale maker notes or source geometry. Timeout and per-file error handling; `--metadata-process per-file` restores individual process startup. No redundant JPEG read and write after metadata; rename the private encoded scratch only after successful metadata and source verification. Preserve independent publication/verification in the coordinator.

```sh
sss-light-cli --preset ADAPTIVE_SDR_PRESET.json --source PHOTO.CR3 --out NEW_DIRECTORY --jobs 2 --threads 3
sss-light-cli --preset ADAPTIVE_SDR_PRESET.json --source PHOTO.CR3 --out REFERENCE_DIR --kernel exact --metadata-process per-file --input-file
```

Receipt records actual kernel, metadata mode, input-buffer use, exposure measurement and stage durations. The preload stage is a subset of RAW open time. Normal output is a Q80 SDR JPEG and sidecar for the owner-approved profile; unapproved HDR/HEIC requests fail.

### Benchmarks, 2026-12-10

12 hash-verified RAW inputs (4 CR2, 8 CR3, varied capture folders/bytes/brightness), same production bilinear preset, 6 jobs × 2 threads on i9-13900HK WSL. First controlled ABBA comparison temporarily drained photo workers; final NVMe hash verification still occupied the NTFS SSD. Existing pinned full CPU took 20.69 / 21.26 s; fused Light with persistent metadata **without buffering** 18.62 / 18.92 s. Mean wall 20.98→18.77 s (10.5% lower); peak process RSS 1.88–2.52 GiB vs 1.33–1.40 GiB. All 48 candidates independently decoded, verified geometry, ICC, source/candidate SHA-256 transport, Q80 SDR/no gain-map, exact exposure meters and capture metadata (zero tag repairs). Fused vs full RGB PSNR 68.96–84.83 dB; sparse maximum component difference 19/255 on one CR2, not bit-identical; repeats deterministic.

On Pro13, same four RAWs (two CR2 and two CR3) at 2×3, native Mac full 4.82 s vs fused nonbuffered CPU Light 2.80 s (42% lower wall time), same creative EV, independent validation, RGB PSNR 65.26–74.47 dB. Small sample, not an annual throughput guarantee.

A separate low-priority ABBA four-photo test with production and final verification active localized the NTFS bottleneck: direct input 15.54 and 19.82 s; buffered input 6.74 and 6.57 s, mean wall 17.68→6.66 s (2.66× throughput). RAW unpack average 4.66–5.97 s/photo fell to 0.284–0.287 s, with ~0.125 s preload. All four decoded images were byte-identical among both buffered and unbuffered repetitions and the independently verified fused candidates. Concurrent workload varies, so use the separate final 12-image head-to-head for production expectations.

### Final buffered head-to-head (after NVMe verification completed)

Same 12 RAWs, same pinned production reference and bilinear preset, 6 jobs × 2 threads, photo workers drained and subsequently resumed. Final default buffered/fused/persistent Light binary:

| Engine | Repeat 1 | Repeat 2 | Mean wall | Render throughput |
|---|---:|---:|---:|---:|
| Production full CPU SSS | 19.82 s | 20.60 s | 20.21 s | 0.594 photos/s |
| Final SSS Light | 8.07 s | 8.68 s | 8.375 s | 1.433 photos/s |

**2.41× render throughput, 58.6% lower batch time.** Peak process RSS 2.30–2.32 GiB reference versus 3.35–3.60 GiB Light, within 24 GiB WSL budget; faster decoding allows more simultaneous development, so do not claim lower peak RAM for the final buffered run. Mean Light stage times: RAW open including preload 153 ms, RAW unpack 305 ms, LibRaw process 703 ms, bitmap/float conversion 495 ms, resize 513 ms, creative 606 ms, JPEG 142 ms, metadata 787 ms (overlapping concurrent per-image durations, not wall-clock sum across workers). All 48 outputs again independently verified: exact creative exposure measurement, matching dimensions and ICC presence, SDR/no gain map, zero capture repairs, input/transport SHA-256, same 68.96–84.83 dB RGB PSNR and deterministic repeats. Buffered and direct fused images decoded exactly equal on the independent four-photo pilot. CLI guard tests and full CPU guard build passed. The final binaries are installed as `~/.local/bin/sss-light-cli` on both Pro13 and Beelink WSL; the existing production engines remain pinned/unmodified. These are renderer-only timings; network upload/download, independent publication validation and SSD write-back remain additional end-to-end costs.

### DNG extension support

Light now accepts DNG as well as CR2/CR3 through the same LibRaw buffered development and adaptive SDR pipeline. The full CPU CLI retains its original CR2/CR3-only guard. Two real DNG samples from distinct 2024 source groups on macOS rendered to 1728×3072 Q80 SDR JPEG, independently decoded, ICC profile present, creative meter matched the approved recipe, and capture metadata checked (300,451 and 639,204 bytes). No DNG-specific color adjustments, synthetic HDR or upscaling. Linux source supports the same extension path; this pilot was macOS only.
