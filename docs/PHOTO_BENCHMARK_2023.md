# 2023 RAW / JPEG benchmark

> Historical research record: the Python benchmark scripts and worker described here were replaced by the native Swift/C++ engine. Their original implementations remain in Git history; Photo Lab no longer uses or requires Python.


Completed 2026-12-07 on the MacBook, one photo worker while GoPro Player and the separate RTX job continued. 32 file candidates sampled by size quantiles and camera categories; 31 decoded and verified, one JPEG could not be identified (retained untouched in MASTER). Total elapsed 187.4 s, generated sample output ~2.16 GB. This small stratified sample deliberately includes extremes and is **not a population-weighted prediction**.

## JPEG output at native aspect ratio, capped to 8K

All variants use ordinary 8-bit JPEG, chroma subsampling 4:2:0, optimized compression, sRGB. RAW images are developed directly from the original with LibRaw/rawpy camera white balance and 16-bit RGB, then quantized to the 8-bit JPEG reference. For existing JPEG/HEIC inputs, comparison reference is the decoded, orientation-normalized and capped image. PSNR is approximate RGB PSNR on every fourth pixel relative to that same decoded reference; it is not an assessment of subjective image quality.

| Sample group | Count | Original mean MB | Q90 mean MB / PSNR | Q85 mean MB / PSNR | Q80 mean MB / PSNR |
|---|---:|---:|---:|---:|---:|
| RAW | 12 | 20.73 | 6.31 / 35.12 dB | 4.73 / 34.49 dB | 3.81 / 34.00 dB |
| Canon JPEG | 8 | 15.27 | 5.20 / 41.95 dB | 4.10 / 40.49 dB | 3.45 / 39.43 dB |
| Other JPEG | 7 | 2.54 | 1.34 / 44.49 dB | 1.09 / 42.70 dB | 0.94 / 41.08 dB |
| HEIC | 4 | 2.70 | 2.93 / 40.86 dB | 2.35 / 39.22 dB | 1.99 / 38.13 dB |

RAW camera-specific mean Q90/Q85/Q80 sizes: EOS R (8 samples) 5.14/3.78/3.01 MB, M50 (2) 10.34/8.00/6.57 MB, CR2 (2) 6.97/5.26/4.24 MB. Small samples vary substantially with texture/noise; do not extrapolate linearly without a larger weighted sample. Preserve acceptable existing JPEGs if recompression is not worthwhile and preserve multipicture containers rather than flattening additional frames.

## PHOTO-8K bit depth

| Direct RAW-derived frame | Mean bytes | Notes |
|---|---:|---|
| 8-bit lossless 7680×4320 RGB PNG | 39.34 MB | Derived from same resized 16-bit reference |
| 16-bit lossless 7680×4320 RGB PNG | 112.97 MB | True rawpy uint16 RGB, ImageMagick Q16-HDRI, IHDR verified |

16-bit PNG preparation averaged 7.15 s excluding RAW decode (1.36 s average). On the Mac's 16 GB memory and current free NVMe capacity, keep high-depth PHOTO-8K working batches bounded; do not generate tens of thousands simultaneously. A 40–60 GB scratch budget would accommodate roughly 350–530 typical sample-sized 16-bit PNGs, not the whole year. Prefer true 16-bit intermediates only for high-depth originals rather than claiming an 8-bit JPEG gains original color detail when expanded. The ordinary interoperable JPEG profile is 8 bits/channel; extended high-bit-depth JPEG variants are not a good archival interchange choice. Sources: [libjpeg-turbo JPEG documentation](https://github.com/libjpeg-turbo/libjpeg-turbo/blob/main/doc/libjpeg.txt), [JPEG precision standard summary](https://dicom.nema.org/dicom/supps/sup61_05.pdf).

## Recommendation for review

- Start with **quality 85** for RAW → SS-PHOTO and HEIC → JPEG, test Q90 where quality-sensitive.
- For existing large camera JPEGs, benchmark adaptive Q85/Q90 only when a meaningful saving results; leave already compact JPEG and multipicture originals unchanged when appropriate.
- Before the full photo pipeline, approve the profile and benchmark 10-bit SDR HEVC from the genuine 16-bit PHOTO-8K frames. GoPro currently occupies the Mac video engine, so do not launch competing full-resolution encoders without measuring contention.
- Samples are local at `/Volumes/NVMe_2TB/2023_PHOTO_BENCHMARK_20261207-143510/`; the raw per-file report and images are intentionally not committed. Script: `scripts/benchmark_photo_storage.py` (one worker, explicit source and fresh output folder). No source files changed, no production photo conversion started by this benchmark.

## Owner-selected Canon EOS R CR3 follow-up

One additional owner-selected original was benchmarked using the same method (16.04 s elapsed). Original 21.29 MB, native rendered dimensions 6742×4498; capped JPEG 6475×4320, no padding. The original remained unchanged.

| Variant | Bytes (MB) | Approximate PSNR |
|---|---:|---:|
| JPEG Q90 | 4.06 | 38.63 dB |
| JPEG Q85 | 2.93 | 38.13 dB |
| JPEG Q80 | 2.29 | 37.75 dB |
| PHOTO-8K 8-bit PNG | 41.94 | lossless frame, 8-bit |
| PHOTO-8K 16-bit PNG | 133.89 | lossless frame, 16-bit |

Q85 is ~86% smaller than the RAW original and ~28% smaller than Q90, with a 0.50 dB sampled PSNR difference. The 16-bit PNG was generated directly from RAW, not by expanding JPEG. Samples and private per-file result are in `/Volumes/NVMe_2TB/2023_PHOTO_BENCHMARK_CUSTOM_20261207-144150/`.

## Native PNG compression-level follow-up

The owner selected only PNG's native truecolor precision: **8 or 16 bits/channel**. The same RAW-derived 7680×4320 RGB reference was used at all levels. ImageMagick adaptive PNG filtering, zlib levels 0/1/3/6/9, one worker. Every output was decoded and its raw RGB hash compared with the intended pixel buffer; all ten native-depth variants passed. Compression does not change pixels at a fixed depth. Conversion to 8-bit changes precision; 16-bit retains the original rendered precision. Consult [PNG specification](https://www.w3.org/TR/png/) and [ImageMagick PNG defines](https://imagemagick.org/defines/).

| Zlib level | 8-bit MB | 8-bit encode s | 16-bit MB | 16-bit encode s |
|---:|---:|---:|---:|---:|
| 0 | 99.58 | 1.56 | 199.16 | 1.68 |
| 1 | 42.26 | 2.21 | 134.31 | 4.98 |
| 3 | 41.19 | 3.25 | 133.62 | 5.19 |
| 6 | 35.84 | 9.34 | 129.92 | 6.73 |
| 9 | 35.82 | 12.66 | 129.78 | 11.06 |

Levels 1–3 prioritize throughput for temporary PHOTO-8K frames; level 6 may be useful to reduce scratch space. Level 9 saves almost nothing over level 6 for this sample. Native benchmark result folder: `/Volumes/NVMe_2TB/2023_PNG_NATIVE_BENCHMARK_20261207-144745/`. The non-native precision trial was intentionally stopped and is excluded. Reproducible script: `scripts/benchmark_png_precision.py --source 16BIT_PHOTO_8K.png --out NEW_DIR`. No original changed.

### Same-canvas JPEG comparison

JPEG variants were encoded from the identical 8-bit 7680×4320 PNG pixel reference used in the native PNG test (including the padding required by PHOTO-CONCAT), so this is an apples-to-apples comparison of stored 8K frames, not the separate unpadded SS-PHOTO JPEGs above. All three decoded correctly.

| JPEG quality | Bits/channel | Size MB | Encode s | Approximate PSNR to the 8-bit PNG reference |
|---:|---:|---:|---:|---:|
| 90 | 8 | 4.14 | 0.21 | 39.41 dB |
| 85 | 8 | 3.00 | 0.15 | 38.91 dB |
| 80 | 8 | 2.35 | 0.14 | 38.53 dB |

JPEG is lossy; PNG compression levels are lossless at the selected depth. Same-canvas JPEGs are much smaller/faster but introduce an extra lossy step before PHOTO-CONCAT. The optional `--jpeg` benchmark flag generates these comparisons alongside native PNG results. Output samples are kept in the same native benchmark folder.

## 4K versus 8K native-aspect long-edge benchmark

Same owner-selected Canon RAW, developed directly to 16-bit RGB and separately resized from the original, without padding/crop. 8K longest edge 7680 produces 7680×5124 (upscaled from the 6742×4498 render; no extra captured detail), and 4K longest edge 3840 produces 3840×2562. These are native-aspect photo-size tests, not exact 16:9 PHOTO-CONCAT canvases. All PNG variants passed decoded pixel-hash validation within each native bit depth; all JPEGs decoded correctly. Times exclude original RAW development/resize and include compression only.

| Format | Setting | 4K MB | 4K encode s | 8K MB | 8K encode s |
|---|---|---:|---:|---:|---:|
| JPEG 8-bit | Q90 | 1.41 | 0.06 | 5.71 | 0.34 |
| JPEG 8-bit | Q85 | 1.04 | 0.06 | 4.15 | 0.28 |
| JPEG 8-bit | Q80 | 0.83 | 0.05 | 3.24 | 0.23 |
| PNG 8-bit | L0 | 29.53 | 0.46 | 118.12 | 1.74 |
| PNG 8-bit | L1 | 15.46 | 0.72 | 55.86 | 2.81 |
| PNG 8-bit | L3 | 15.11 | 1.10 | 54.06 | 5.39 |
| PNG 8-bit | L6 | 13.18 | 3.00 | 47.86 | 17.13 |
| PNG 8-bit | L9 | 13.18 | 3.32 | 47.81 | 23.22 |
| PNG 16-bit | L0 | 59.06 | 0.46 | 236.23 | 2.01 |
| PNG 16-bit | L1 | 47.26 | 1.70 | 185.12 | 6.96 |
| PNG 16-bit | L3 | 47.22 | 1.80 | 184.21 | 7.47 |
| PNG 16-bit | L6 | 46.20 | 2.36 | 179.82 | 10.15 |
| PNG 16-bit | L9 | 46.19 | 3.40 | 179.66 | 15.78 |

The 4K reference has one quarter of the 8K pixels and saves approximately 75% of compressed JPEG or 16-bit PNG size for this sample. The no-upscaling policy for production SS-PHOTO remains unchanged pending owner selection. Reproducible script: `scripts/benchmark_raw_resolution.py --source RAW --out NEW_DIR --long-edge 3840` (or 7680). Samples are in `/Volumes/NVMe_2TB/2023_PNG_4K_LONG_EDGE_BENCHMARK_20261207-150753/` and `/Volumes/NVMe_2TB/2023_PNG_8K_LONG_EDGE_BENCHMARK_20261207-150511/`. No original changed.

## Direct RAW-to-PHOTO-CONCAT experiment

FFmpeg recognizes the tested Canon CR3 container but has no decoder for its
full RAW stream. Instead, LibRaw/rawpy develops the original to 16-bit RGB
in memory and pipes it into FFmpeg. The scaled/padded 8K frame is encoded
with macOS hardware HEVC Main 10, SDR BT.709, 1 FPS, ten seconds per photo.
There is no PNG file or extra JPEG generation in this path.

| Measured single-photo test | Result |
|---|---:|
| RAW development | 1.54 s |
| Hardware encoding, including pipe transfer | 1.92 s |
| Output dimensions / depth | 7680×4320 / 10-bit |
| Output frames / duration | 10 / 10 s |
| Output size | 5.40 MB |
| Intermediate PNG storage | 0 bytes |

Source unchanged; output stream verified with ffprobe. This is a one-photo
proof of concept, not a full-year throughput estimate. Reproduce with
`python scripts/benchmark_direct_raw_photo_concat.py --source RAW --out NEW_DIR`
using the existing photo environment and FFmpeg with VideoToolbox. For a
batch, normalize frame sizes before feeding a common rawvideo stream or use
a framed image pipe; validate chronological ordering, segment compatibility,
color and resume behavior before production. Keep MASTER originals intact.

### Edited JPEG versus original RAW

A matching Canon EOS R CRAW and Lightroom-exported JPEG were compared:
15.69 MB versus 17.17 MB, both with a nominal 6720×4480 capture size.
The RAW sensor white level was 16383 (14-bit range); the JPEG is 8-bit
sRGB. Matching capture metadata and the JPEG's XMP raw filename confirmed
the relationship. The edited JPEG had materially brighter shadows,
different color, and stronger local contrast than a default LibRaw
development. Lightroom's XMP recorded highlight recovery, shadow lifting,
contrast, white balance, clarity, vibrance and other adjustments.
A matched edited JPEG must not be treated as an interchangeable duplicate
of its RAW: preserve both MASTER files, and consider the edited rendering
as the preferred slideshow source when explicitly approved. A generic
RAW development does not reproduce the photographer's Lightroom edits.

## HEIC candidate for RAW SS-PHOTO (same RAW reference)

The existing 4K and 8K native-aspect 16-bit references from the same Canon
CR3 were used, not a re-developed or padded source. HEIC was encoded with
libheif/x265 (software, Mac CPU, fast preset requested, 4:2:0 SDR sRGB).
Eight-, ten- and twelve-bit encoded depths were verified by libheif
decode; macOS ImageIO also recognized representative files at 10 and
12 bits. High bit depth does not imply HDR or lossless compression.
JPEG and HEIC quality scales are not equivalent.

For the comparison below, RGB PSNR was computed against the same 16-bit
reference using every eighth pixel, including the previously generated
JPEGs. Timings are only encode time from the developed reference and
exclude RAW development. PSNR is not a subjective quality score.

| Format | Quality | 4K MB | 4K PSNR dB | 8K MB | 8K PSNR dB |
|---|---:|---:|---:|---:|---:|
| JPEG 8-bit | 80 | 0.83 | 37.55 | 3.24 | 37.92 |
| JPEG 8-bit | 85 | 1.04 | 37.97 | 4.15 | 38.46 |
| JPEG 8-bit | 90 | 1.41 | 38.51 | 5.71 | 39.18 |
| HEIC 10-bit | 40 | 0.24 | 37.03 | 1.03 | 37.51 |
| HEIC 10-bit | 50 | 0.63 | 38.07 | 3.10 | 39.19 |
| HEIC 10-bit | 60 | 1.60 | 39.45 | 6.82 | 41.21 |
| PNG 16-bit | L6 | 46.20 | Lossless | 179.82 | Lossless |

HEIC 10-bit Q50 is a promising candidate: at 4K it uses about 40% less
space than JPEG Q85 with similar sampled fidelity; at 8K it uses about
46% less space than JPEG Q90 with similar sampled fidelity. Q50 software
encode took 3.89 s at 4K and 18.88 s at 8K (other pipeline work running).
Before selecting a production codec, test representative RAW content,
native-aspect no-upscale output, metadata/ICC preservation, image viewer
compatibility and hardware HEIC acceleration. Preserve MASTER; no full
production or irreversible selection has been made.

Reproduce with the existing photo Python environment:
`python scripts/benchmark_heic.py --source REFERENCE-16BIT.png --out NEW_DIR --bits 10 --qualities 40 50 60`.
Samples: `/Volumes/NVMe_2TB/2023_HEIC_BENCHMARK_20261207-154309/`.

### High-quality HEIC precision sweep

| Bits | Quality | 4K MB | 4K PSNR dB | 4K encode s | 8K MB | 8K PSNR dB | 8K encode s |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 8 | 80 | 4.82 | 41.08 | 8.01 | 19.17 | 43.47 | 33.26 |
| 8 | 85 | 5.68 | 41.29 | 8.47 | 22.59 | 43.81 | 34.43 |
| 8 | 90 | 6.05 | 41.36 | 9.18 | 23.93 | 43.89 | 32.66 |
| 10 | 80 | 4.59 | 41.42 | 7.46 | 17.81 | 43.99 | 31.50 |
| 10 | 85 | 5.51 | 41.60 | 7.64 | 21.44 | 44.29 | 30.24 |
| 10 | 90 | 5.91 | 41.66 | 7.68 | 22.94 | 44.38 | 32.32 |
| 12 | 80 | 4.57 | 41.45 | 7.43 | 17.69 | 44.05 | 29.58 |
| 12 | 85 | 5.48 | 41.65 | 7.71 | 21.27 | 44.36 | 31.36 |
| 12 | 90 | 5.88 | 41.70 | 8.57 | 22.76 | 44.46 | 30.25 |

At Q80–90, higher depth provided a small PSNR improvement at similar or slightly smaller sizes, but all these settings are much larger than the Q40–60 range. No final profile selected.

### Equal-size HEIC versus JPEG

Using the identical 7680×5124 reference, binary-search JPEG quality
(optimized 4:2:0, sRGB) to match the HEIC Q40 file size. JPEG Q39 was
1,028,546 bytes; 10-bit HEIC Q40 was 1,028,613 bytes (67-byte difference).
Sampled RGB PSNR against the same 8-bit reference was 35.99 dB for JPEG
versus 37.48 dB for HEIC. This supports the chosen HEIC profile for this
photo, but is not a collection-wide subjective-quality result. Both samples
are in the HEIC benchmark's `8K-lower-quality/` folder.

### Two further equal-size RAW comparisons

Selected the largest CR3 for each of two owner-requested camera basenames.
Both were rendered at their full native visible resolution (below the
7680-pixel cap), with the production 10-bit Q40 HEIC profile and
size-matched optimized 8-bit JPEG, 4:2:0. Compared sampled RGB PSNR against
the same 16-bit RAW development.

| Sample | RAW MB | HEIC MB | JPEG MB | JPEG Q | HEIC PSNR | JPEG PSNR |
|---|---:|---:|---:|---:|---:|---:|
| A, landscape | 22.99 | 0.656 | 0.656 | 25 | 39.71 | 35.75 |
| B, portrait | 28.33 | 4.318 | 4.368 | 74 | 29.65 | 28.95 |

Both HEICs achieved higher sampled fidelity at approximately equal size;
the large spread between the two examples also shows why annual storage
estimates must use a representative collection rather than one sample.
Originals unchanged; all four derivatives opened for visual review.

Re-tested the original benchmark RAW at native visible dimensions
6742×4498 (production no-upscale profile): 21.29 MB CR3 → 0.747 MB
10-bit HEIC Q40 / 0.753 MB 8-bit JPEG Q35. Against the 16-bit reference,
sampled RGB PSNR was 36.76 dB HEIC versus 35.36 dB JPEG. Both opened
in Preview; MASTER unchanged.

## Experimental Ultra HDR JPEG from the same RAW

Google's reference codec [libultrahdr v2.0.2](https://github.com/google/libultrahdr/tree/v2.0.2)
was built locally with Homebrew JPEG-Turbo and CMake options
`-DUHDR_WRITE_XMP=ON -DUHDR_WRITE_ISO=ON -DBUILD_SHARED_LIBS=OFF`.
This produces the backward-compatible SDR JPEG plus JPEG gain map described
in the [Android Ultra HDR specification](https://developer.android.com/media/platform/hdr-image-format)
and the [mpv gain-map issue](https://github.com/mpv-player/mpv/issues/18072).
Not a recreation of Google's proprietary Pixel capture/processing pipeline.

RAW was developed to linear 16-bit RGB with camera WB, no auto brightness
and highlight blend; the chosen HDR exposure uses nominal 4× headroom
(2 stops), RGB half-float input, reference codec's SDR tone map and
quarter-width/height multi-channel gain map at Q85. The resulting
6742×4498 JPEGs have both XMP hdrgm v1.0 and ISO 21496-1 metadata; the
reference codec identified them as Ultra HDR and decoded them to finite
linear half-float RGB. Legacy SDR JPEG/MPO decoding also succeeded.

| Sample | MB | Encode s | Decoded sampled peak (SDR white = 1) | Sampled pixels with any channel >1 |
|---|---:|---:|---:|---:|
| Ultra HDR base Q85 | 6.118 | 1.49 | 3.17 | 12.44% |
| Ultra HDR base Q40 | 1.848 | 0.69 | 3.39 | 12.46% |
| Approved SDR HEIC 10-bit Q40 | 0.747 | — | SDR | — |

RAW development 1.58 s, excluding encoding; gain map about 130 kB per
file. The HDR tone map/exposure differs from the approved SDR HEIC so
ordinary SDR PSNR is not a valid comparison of visual quality. These
test JPEGs omit capture metadata; preserving it without invalidating gain
maps would need validation before production. All original files unchanged.
Samples opened in Preview; actual HDR display behavior depends on viewer,
display and settings, and has not been visually independently verified.

Reproduce with `python scripts/benchmark_ultra_hdr.py --source RAW --out NEW_DIR
--codec /path/to/ultrahdr_app`. Samples are in
`/Volumes/NVMe_2TB/2023_ULTRA_HDR_DUAL_METADATA_20261207-163101/`.
The running SS-PHOTO Q40 HEIC production remains unchanged.

## Controlled Display P3 Ultra HDR versus HEIC (owner feedback)

Shared full-size 16-bit linear RAW development with LibRaw P3D65,
camera WB, gamma (1,1), auto-brightness disabled, highlight blend.
Exposure normalization explicitly uses the 95th-percentile scene luminance
as a diffuse-white *proxy*, not a measured white card. Input Float16 buffer
was read back before encoding: sampled luminance median 0.038, p95 1.000,
p99 1.153; max RGB 1.302, 5% sampled luminance above SDR white, zero sampled
pixels clipped to the nominal 4× headroom ceiling. Therefore the nominal
two-stop capacity is not two stops of actual highlight content in this scene.
A shared SDR tone map preserves luminance below 0.65 and smoothly rolls
highlights off above that point. Both pipelines use the same P3/sRGB-transfer
SDR appearance; ordinary SDR PSNR is measured against that shared 16-bit
render, not against the previous default RAW development.

Ultra HDR uses the explicitly generated SDR RGBA8 and Q85 JPEG, via
`-y` and `-i` (no automatic tone map), and `-C 1 -c 1 -q 85 -M 0 -s 4
-Q 85 -D 1 -L 812`. Capture metadata and normalized orientation were
inserted into the base JPEG before assembly, then verified on the final
gain-map JPEG. The encoder recognized it as Ultra HDR; ISO and XMP metadata
were retained. Actual decoded HDR sampled peak 1.323 relative to SDR white.
HEIC Q60/Q70 uses 10-bit P3 SDR and medium preset requested in x265,
4:2:0, full-range BT.709 matrix; FFprobe verified yuv420p10le, pc,
smpte432 primaries, iec61966-2-1 transfer and bt709 matrix. ICC Display P3
and capture EXIF were retained. No HDR claim for these HEICs.

| Output | MB | Encode seconds | SDR PSNR dB |
|---|---:|---:|---:|
| P3 Ultra HDR JPEG Q85 | 3.328 | 0.57 | 38.80 |
| P3 HEIC 10-bit Q60 medium | 5.927 | 19.88 | 41.03 |
| P3 HEIC 10-bit Q70 medium | 10.405 | 23.50 | 42.91 |

Shared RAW development and tone mapping: 3.70 s; separately encoded SDR
base JPEG 3.146 MB, gain-map/container overhead about 182 KB. Ultra HDR
encoding time excludes the separate base JPEG encode and EXIF copy;
HEIC encoding time excludes EXIF. All four samples opened in Preview.
Viewer/display rendering on the Pixel 9 Pro was not independently tested.
These are exploratory results, not a replacement for a calibrated raw
developer or a decision to change the existing Q40 SS-PHOTO production.

Reproduce with `python scripts/benchmark_p3_hdr_heic.py --source RAW
--out NEW_DIR --codec /path/to/ultrahdr_app`. Samples:
`/Volumes/NVMe_2TB/2023_P3_HDR_HEIC_COMPARISON_20261207-164609/`.

## Manual edit as the Ultra HDR SDR base

An owner-provided Luminar 4 export of the original benchmark RAW contained
baked edits but no recoverable adjustment slider recipe in its XMP.
The original RAW copy was byte-identical to MASTER. Used its active crop
(6720×4480) to match the edited export; phase correlation at 840×560
showed zero shift and edge correlation 0.864. The experiment retains
the manual SDR rendering, not an approximation of the original sliders.
Developed the RAW in linear sRGB with camera WB and no auto-brightness,
then used the earlier 4× exposure with a smooth RAW-luminance-driven
highlight lift applied to the edited base color (single-channel gain).
Shadow rendering stays unchanged in the constructed HDR intent. Sampled
HDR-intent peak luminance 2.682× reference white, 12.05% above white.
This is an experimental HDR rendering, not recovery of missing clipped
sensor or JPEG detail.

Google libultrahdr received the edited JPEG via `-i` without re-encoding
its base; gain map Q85, factor 4, single channel, best-quality preset,
812-nit nominal capacity, dual XMP/ISO metadata. Also generated a
separate Q40 recompressed base to test a storage-saving candidate.
Both outputs passed full SDR decoded pixel equality against their
respective JPEG bases and full reference-codec HDR decode; capture EXIF
and orientation verified. Original edit and MASTER unchanged.

| Output | Base MB | Total MB | Encode s | Decoded peak RGB |
|---|---:|---:|---:|---:|
| Original manual edit + gain map | 8.733 | 8.867 | 0.645 | 3.361 |
| Q40 manual edit + gain map | 1.323 | 1.603 | 0.287 | 3.646 |

The first output has pixel-identical SDR rendering to the owner's original
edit, with only about 134 KB net overhead. The Q40 variant is lossy
relative to the original edit; its SDR identity check refers to its own
recompressed JPEG. Both opened for visual review. Reproduce with
`python scripts/benchmark_edited_ultra_hdr.py --source RAW --edited EDITED.jpg
--out NEW_DIR --codec /path/to/ultrahdr_app`.
Output: `/Volumes/NVMe_2TB/2023_EDITED_ULTRA_HDR_20261207-165847/`.
Existing HEIC production unchanged.

## Standalone approximation of manual RAW edit (no Luminar runtime)

Read the owner's local catalog and history state **read-only**. Exact
final slider values recovered: highlights −97.0799, shadows +37.5256,
exposure −0.3032 EV, smart contrast −23.1077, saturation +16.9602,
vibrance +26.5753. WB As Shot (reference displayed 5455 K/tint 16).
Saturation was initially +23 then revised; final state is authoritative.
These are proprietary slider values, not portable adjustment equations.

At owner's request, stopped the initial Luminar reference-export attempt.
The actual benchmark outputs were rendered independently with no Luminar
runtime or exports. Using the existing edited JPEG paired with the aligned
RAW active crop, fit a monotone piecewise luminance curve and regularized
RGB/chroma correction with robust residual weights, no spatial coordinates.
Camera WB and fixed linear development were used for each input. The
held-out pixel sample PSNR against the original edit was 27.80 dB;
this is a global approximation, not exact reconstruction of local edits
or proof of generalization to arbitrary scenes. Saved fitted coefficients
and slider provenance in `profiles/manual-look-v1-experimental.json`.
The preset can be used without the reference photos or catalog.

| Sample | JPEG Q85 MB | HEIC 10-bit Q40 MB | Ultra HDR Q85 MB | Decoded HDR peak RGB |
|---|---:|---:|---:|---:|
| Calibration reference | 4.010 | 1.291 | 4.124 | 3.125 |
| Independent adjacent scene | 3.654 | 1.046 | 3.781 | 3.223 |
| Independent city scene | 3.025 | 0.757 | 3.128 | 3.207 |

All formats start from the same learned 16-bit SDR appearance;
JPEG Q85 and Ultra HDR's SDR base were verified pixel-identical after
decode. Ultra HDR uses RAW-derived selective highlight gain, single
channel Q85 at factor 4, 812-nit nominal capacity, dual metadata, EXIF
and orientation preserved. HEIC 10-bit verified; source originals
unchanged. Outputs opened in Preview and Finder for owner review.

Use `python scripts/benchmark_learned_raw_style.py --preset
profiles/manual-look-v1-experimental.json --source RAW [RAW ...]
--out NEW_DIR --codec /path/to/ultrahdr_app`. Or calibrate with
`--reference-raw RAW --reference-edit EDITED.jpg`. Samples:
`/Volumes/NVMe_2TB/2023_STANDALONE_RAW_STYLE_20261207-170616/`.
Do not automatically change the running SS-PHOTO Q40 pipeline; this
preset remains exploratory pending visual review across conditions.

## Genuine HDR HEIC using Apple's native Core Image pipeline

The installed libheif lacks the unmerged ISO gain-map API, so used the
macOS native [Core Image HDR export APIs](https://developer.apple.com/videos/play/wwdc2024/10177/)
rather than replacing system libheif or relying on a patched dependency.
Swift sample `scripts/benchmark_hdr_heic.swift` loads the same Ultra HDR
JPEG twice (SDR plus expanded HDR), renders with a Metal-backed CIContext
on Apple M1 Pro, and writes adaptive HEIC with `.hdrImage` or direct
10-bit PQ HEIC. This is a transcode experiment, not a new RAW development;
native HEIC quality numbers are not equivalent to x265/libjpeg Q values.
The native encoder was fast; exact dedicated hardware encoder utilization
was not independently instrumented.

Preferred initial Ultra HDR Q40 (1.848 MB, 6742×4498), Apple's expanded
HDR sampled peak 2.979, headroom 4:

| Format | MB | Native write s | Expanded peak |
|---|---:|---:|---:|
| Adaptive HEIC Q40 | 1.758 | 0.407 | 2.967 |
| Adaptive HEIC Q85 | 3.085 | 0.274 | 2.951 |
| PQ 10-bit HEIC Q40 | 0.836 | 0.173 | 3.113 |
| PQ 10-bit HEIC Q85 | 2.869 | 0.167 | 2.982 |

All outputs reopened as HDR, retained headroom 4, and measured brighter
than SDR white after Core Image decode. Adaptive HEIC uses an 8-bit SDR
base, ISO tmap gain map (verified via native auxiliary image at full
resolution), and ICC/NCLX-compatible color metadata; PQ uses 10-bit
YCbCr 4:2:0, BT.2020 primaries, SMPTE 2084 PQ, BT.2020 nonconstant
matrix, full range, MaxCLL 812. Verified using ffprobe/heif-info.
Direct PQ does not include a separate SDR base.

Second test from standalone styled Ultra HDR Q85 (4.124 MB, 6720×4480),
expanded peak 2.811, yielded adaptive Q40 1.392 MB/0.360 s,
adaptive Q85 4.189 MB/0.282 s, PQ Q40 1.052 MB/0.166 s, PQ Q85
4.875 MB/0.142 s. All four retained camera, capture date and orientation.
Both sets opened in Preview. No subjective quality equivalence or
cross-device display behavior claimed. Existing production unchanged.

Compile `xcrun swiftc -O scripts/benchmark_hdr_heic.swift -o benchmark_hdr_heic`,
then `./benchmark_hdr_heic INPUT_ULTRAHDR.jpg NEW_OUT_DIR`.
Samples: `/Volumes/NVMe_2TB/2023_HDR_HEIC_BENCHMARK_20261207-171409/`
and `/Volumes/NVMe_2TB/2023_HDR_HEIC_STYLED_TEST_20261207-171427/`.

Additional independent city-scene styled sample (6720×4480, original
Ultra HDR JPEG Q85 3.128 MB): adaptive HDR HEIC Q40 1.179 MB/0.341 s,
Q85 2.795 MB/0.276 s; PQ 10-bit Q40 0.627 MB/0.138 s, Q85
3.120 MB/0.153 s. All reopened with headroom 4 and sampled HDR peaks
2.96–2.99 (source 2.963). Outputs in the sample's
`HDR-HEIC-COMPARISON/` subfolder; opened for visual review.

### Adaptive HEIC display discrepancy in Preview

Owner reported the city-scene adaptive Q40 HEIC did not show the same
highlight lift as the source styled Ultra HDR JPEG in Apple Preview.
Measured both with Core Image, expanded HDR and unexpanded SDR, on a
1008×672 aligned sample in extended-linear sRGB.

| Metric | Ultra HDR JPEG | Adaptive HEIC Q40 |
|---|---:|---:|
| HDR headroom | 4 | 4 |
| Expanded HDR luminance p99 | 1.856 | 1.858 |
| Pixels above SDR white | 8.498% | 8.501% |
| Mean luminance of reference bright region, expanded | 1.5290 | 1.5287 |
| Same region, unexpanded SDR | 0.5536 | 0.5534 |
| HDR luminance RMSE vs JPEG | 0 | 0.00319 |

Consequently the HEIC contains essentially the same decoded HDR
highlight luminance; the user's observed difference is not explained by
lost gain-map data. Preview may choose SDR, adapt to display headroom,
or use a different presentation path. Apple documents foreground HDR
behavior in [Preview](https://support.apple.com/guide/preview/prvw11470/mac).
Actual viewer behavior not independently established from decoded data.
Reproduce with `xcrun swiftc -O scripts/compare_hdr_render.swift -o compare_hdr_render`
and `./compare_hdr_render SOURCE_ULTRAHDR.jpg CANDIDATE.heic`.

### Styled Q40 matched HDR pair

Regenerated the original sample from RAW with the learned style and Q40
base JPEG. JPEG Ultra HDR Q40: 1.178 MB; adaptive HEIC Q40 from that
rendition: 1.330 MB; direct PQ HEIC Q40: 0.838 MB. Both adaptive HDR
files have headroom 4; reference bright-region mean luminance 2.0467
(JPEG) versus 2.0458 (HEIC), RMSE 0.00473. Pair folder:
`/Volumes/NVMe_2TB/2023_HDR_PAIR_3188_Q40/`, opened together in Preview.
Benchmark defaults now Q40; reproduce older Q85 tests with
`--jpeg-quality 85` or native Swift CLI quality arguments `40 85`.

## Curated discovery review

Created a local chronological review folder with 49 verified image copies,
777.38 MB, numbered 00–48: MASTER RAW, representative SDR compression and
resolution tests, the original manual edit, initial HDR JPEG and native
HEIC tests, P3 controlled comparisons, manually edited base plus gain map,
learned portable-style outputs, and final Q40 HDR pair/PQ candidate.
`REVIEW_INDEX.md` records technical configuration, file sizes and the
stage for each sample. This is a review collection, not a new production
profile or a complete duplicate of every compression sweep. All copies
were verified by SHA-256; no source moved or modified. No media or
per-file index committed to Git.

The owner subsequently requested a Q40-only review and full bitácora.
The local review folder now contains 15 sequentially numbered images:
original RAW and manual edit as references, plus 13 Q40 derivatives at
native resolution capped to 8K (one historical upscaled 7680-long-edge
test is explicitly labeled). The 34 other review copies and old index
were moved to a sibling superseded-tests folder; original benchmark
sources were untouched. `BITACORA.md` contains the full technical
history, conclusions, configurations, selected sizes and reproducibility
instructions; `REVIEW_INDEX.md` reflects only the current review selection.
No production profile was silently switched.

## 4K chroma refinement

Owner noticed lower saturation in the automated look versus the manual edit.
Using aligned RAW/manual-edit pixels, the experimental V2 preset learns
smoothed 12-bin hue-dependent OKLab chroma gains (1.081–1.425), with a neutral
gate and gamut clipping. It preserves perceptual lightness before clipping.
Held-out chromatic pixel mean chroma ratio increased from 81.85% to 88.74%
of the manual target; mean absolute chroma error fell from 0.01199 to
0.01123 (6.3%), RGB PSNR stayed approximately 27.80 dB. This is a pixel
holdout from one reference scene, not validation on unseen manual edits.
V2 is saved in profiles/manual-look-v2-chroma-experimental.json.
The benchmark now defaults to a 3840 longest-edge cap, no upscaling;
use --long-edge 7680 for historical comparisons. All recent samples are
Q40, 3840×2560, directly rendered from RAW; HDR JPEG uses a gain map.
The previous and refined 3188 HDR JPEGs are 451327 and 456616 bytes.
The independent 1448 scene is a transfer check. No HDR/style production
profile has been selected yet.

## V3: explicit saturation/vibrance approximation

The owner's screenshots for 3189 confirmed As Shot WB (display 5455 K,
tint 16), exposure -0.30 EV, smart contrast -23, highlights -97,
shadows +37, saturation +16, vibrance +26, remove color cast zero.
V3 reuses the V1 learned Light/color baseline and adds calibrated
OKLab saturation and vibrance terms, preferentially enhancing lower
chroma while preserving neutrals. Response constants 0.3 and 0.8
are fitted to the 3188 manual edit, not proprietary slider formulas.
Independent sampled holdout of 27,718 chromatic pixels: mean chroma
81.90% to 98.61%, mean absolute chroma error 0.01203 to 0.01096,
RGB PSNR 27.75 to 27.55 dB. This is not exact pixel reproduction or
unseen-image ground truth validation. 3188 and screenshot scene 3189
both rendered at 3840×2560 Q40 in Ultra HDR JPEG and adaptive/PQ HEIC.
All HDR output decodes verified. Reusable experimental preset:
`profiles/manual-slider-look-v3-experimental.json`; fitting script
`scripts/benchmark_manual_slider_look.py`. Production stays paused.

## V4 stronger color experiment

Owner requested intentionally stronger color for testing. V4 doubles
V3 saturation response (0.3 to 0.6) and increases vibrance response
50% (0.8 to 1.2); tone, WB, HDR method and output settings unchanged.
Same 3188 pixel holdout: V3 98.61%, V4 108.84% of reference mean chroma,
mean absolute chroma error 0.01096 vs 0.01259, PSNR 27.55 vs 27.15 dB.
Deliberate overshoot, not improved fidelity. Both scenes rendered to
4K Q40 Ultra HDR JPEG and verified adaptive/PQ HDR HEIC. Preset:
`profiles/manual-slider-look-v4-strong-experimental.json`. No change to
production behavior.

## V5 visual stress test (3188 only)

Owner found V3 and V4 visually similar. Decoded JPEG SDR base comparison
confirmed mean absolute channel delta of only 1.71/255, with mean chroma
ratio 1.095 on chromatic V3 pixels. V5 test deliberately amplifies
saturation response to 2.5 and vibrance response to 3.0 (nominal +40%
and up to +78%, respectively, before neutral gating/gamut clipping).
Same tone and HDR method; no production change. Generated 4K Q40 Ultra
HDR JPEG and adaptive/PQ HEIC, verified HDR decode. Preset:
`profiles/manual-slider-look-v5-bold-experimental.json`.

## Interactive macOS Photo Lab

Built the independent SwiftUI/AppKit client in `macos-photo-lab/`; local
build installed in the user's Applications folder. It caches a 1440-long-edge
RAW proxy with the same learned baseline and color/HDR math as the 4K exporter,
coalesces live slider changes, regenerates a gain-map JPEG preview, requests
AppKit HDR display, supports a manual reference side by side, and exports
new verified 4K Q40 HDR JPEG/adaptive HEIC/PQ HEIC plus reusable parameters.
Relative Light controls are independent approximations, not proprietary
Luminar slider units. On Apple M1 Pro, preview response ~390–460 ms; full
3840×2560 HDR export tested. Three adjustment math tests and eight existing
storage-saver tests passed. No production plan or MASTER modified.
See [app build and use instructions](../macos-photo-lab/README.md).

Photo Lab now supports two independent reference slots, persisted locally
and instantly selectable without touching the RAW settings. Verified on
the active client with the manual HDR gain-map reference and original
Luminar SDR edit; both image panes render and switching selects the
alternate filename. No new production changes.

Photo Lab added Live/Split/Single layouts, a Space keyboard shortcut and
on-screen switch between the active reference and live output in Single
mode. Each slider has its own non-destructive reset to V3 defaults; other
sliders are unchanged. Current controls and selected layout are persisted
locally. Rebuilt app and confirmed the single-pane reference/live switch
and all nine reset controls in the native UI. Production unchanged.

Single-view comparison now uses key-down/key-up rather than latching:
only show the selected reference while Space is held; return to the live
image upon release or loss of app/window focus. This replaces the earlier
Space toggle; the A/B and layout controls remain independent.

### Photo Lab advanced controls

The app exposes the complete learned V1 transform: 56 pairs of luminance
knots and all 39 RGB regression coefficients, with editable numeric fields,
a curve plot, validation and point/row reset. Also exposes global transform
strengths, residual limit, RAW WB/demosaic/highlight recovery/noise/exposure/
CA, 12-sector OKLab hue saturation/luminance/rotation, detail controls,
HDR mapping/headroom/threshold/gain-map parameters, export quality/size/
sampling. Defaults remain 4K Q40, and saved custom controls persist
locally. Color pipeline invariants and production defaults stay unchanged.
The live 1440 proxy uses the same transform and adjustable HDR math as
export; RAW-option changes redevelop and recache. Tested live defaults
and a non-default 1920×1280 export with Q45 JPEG/Q50 HEIC, tone strength,
hue, sharpening and gain-map gamma changes; Ultra HDR and both HEIC HDR
decodes passed. Six worker unit checks and eight storage-saver checks
passed. Native baseline editor opened and exact values inspected.

Photo Lab's baseline editor now uses draggable luminance and RGB coefficient
graphs instead of numeric edit tables. Hover a point for exact value and
Up/Down fine movement (Shift for coarse), reset an individual point, switch
shadow/linear scale or RGB channel/range, then apply the validated draft.
Native continuous sliders emit during tracking and coalesce for two seconds
after the last movement using common/event-tracking run-loop timers, not
mouse release. Stale in-flight results are discarded and the latest render
is scheduled after the idle window. Verified interactive curve displayed in
native UI and timer coalescing in AppKit event-tracking mode; six worker and
eight storage-saver tests passed. No production changes.

### Photo Lab size, navigation, profiles and inline Bézier editor

The toolbar now shows the original RAW byte count beside its filename;
output bar shows selected HDR container, approximate proxy-scaled bytes,
and percent reduction, with exact file bytes from an export receipt when
settings match. 2K/4K/8K/Native presets fill resolution width/height, manual
changes select Custom (fit box, aspect preserved, no upscale, even dims).
The standard 4K RAW remains 3840×2560. Full raw development is cached to
1440×960 for interactive preview; export redevelops MASTER independently.
Size estimates use actual proxy quality/gain-map encodings and pixel-area
scaling; HDR HEIC may be unavailable if selected settings lack headroom.
Tested exact sizes for JPEG Q41 and HEIC Q29, including rounded HEIC
filenames. Top-level viewing options are Single (held-Space compare) and Split.
Last selected slider is highlighted, horizontal precision scroll adjusts
it and Up/Down navigates controls (graph hover has arrow priority).
Default baseline (identity tone, zero RGB matrix) is independent from
Learned; each stores custom edits separately. Inline resizable graph
with native mouse tracking supports Direct and Bézier luminance edits:
double-click adds an anchor with controls, using de Casteljau subdivision;
switching to Direct bakes adaptive samples; direct edits invalidate the old
Bézier representation. The cubic render path uses sampled monotonic input
coordinates; discrete RGB coefficients remain individually editable.
Numerical insertion error ~2.2e-14 and direct-bake max error ~0.000473 on
the test curve. Native UI showed size estimate, selected-slider navigation,
inline graph and Default profile. Nine worker checks, eight storage-saver
checks, event-loop and curve math tests. App requires macOS 15 (window
restoration disabled; last source and preferences stored separately).
No production profile or MASTER file changed.

Custom fit-box integration test: 2000×1000 request yielded 1500×1000
preview target and verified HDR JPEG/adaptive/PQ HEIC exports. Proxy size
estimates 83,883/127,325/64,567 bytes; actual 83,578/126,172/64,006 bytes.

### Photo Lab saved settings, direct neighbor editing, output favorites

Owner removed Bézier UI; existing cubic edits migrate via adaptive bake to
direct knots. Neighbor Influence slider is only visible in luminance editor,
spreading vertical curve movement and relative slider changes within logical
sections; RGB coefficients and individual resets remain independent.
Reset All beside Basic/Advanced restores identity/default processing,
zero Basic offsets/influence, default RAW/HDR and 4K/Q40 output favorites.
Learned Manual Look is first saved profile (V1 transform with V3 color);
named profiles store editable settings plus portable PIPELINE_PRESET.json
under local Application Support, including both output favorites in editor
settings and the selected output in the pipeline preset. apply_saved_profile.py
renders that preset to a new folder for one or multiple RAWs, without
production configuration changes. Benchmark CLI honors saved export settings
unless explicit overrides supplied. A/B output favorites independently store
resolution, family, variant, quality, sampling, gain-map parameters; actual
encoded proxy (not HQ JPEG) is displayed and size estimated for that codec,
with explicit SDR fallback if HDR HEIC cannot be generated. Export keeps
only selected derivative and receipt/preset. Selected slider is orange until
new preview shown, then green. Async reference file loads prevent startup
stall on removable drives. Tested all five proxy formats and selected PQ
HEIC export (1920×1280, Q40, 92,490 bytes), profile JSON, neighbor math,
existing fit and storage-saver tests. Original files and existing production
defaults preserved.


### Photo Lab codec settings and timing

The local Photo Lab exposes the installed libheif/x265 encoder's ten speed
presets (ultrafast through placebo), four supported tunes, optional TU depth
and complexity, lossless coding, and 4:2:0/4:2:2/4:4:4 SDR chroma. JPEG exposes
Huffman optimization and progressive encoding; libultrahdr exposes Realtime
and Best, plus optional min/max content boost. Apple's adaptive/PQ HEIC
encoder is automatic (the x265 presets do not apply). Defaults remain Fast,
SSIM, Q40 and 4K where configured previously; production defaults are unchanged.
The UI distinguishes measured proxy elapsed/encode milliseconds from actual
full export elapsed milliseconds; the latter is measured only by exporting.
Photo Lab exports only the selected codec and necessary source JPEG/gain map,
and can invoke the Apple helper for one HDR HEIC variant via
`--variant=adaptive` or `--variant=pq`. The original standalone benchmark
continues to generate and compare all variants by default.

The toolbar now uses JPEG/HEIC directly as two separately remembered output
configurations, migrating the former A/B slots by their actual format. The
compact output timing pair is preview total / included encode milliseconds;
the approximate size retains the ≈ indicator instead of a separate label.


### Independent interactive preview and export workers

Photo Lab now runs an interactive cached preview process separately from
lower-priority one-shot RAW export and preset-compilation processes. UI
preference persistence is coalesced on a utility queue, and unchanged
NSImage instances are not reassigned while editing. On the local CR3 at the
1440px preview size, an SDR JPEG Q40 preview measured 427 ms, a Q50
encoding-only change with cached styled pixels measured 11 ms, and a light
adjustment preview measured 295 ms while a separate 3840px Q40 export was
still processing (export completed in 6,487 ms). These are example measured
test times, not guarantees for every image/codec; full-resolution export
and previews still share the physical CPU and storage. Production defaults
are unchanged.

## Native engine migration (2026-12)

Photo Lab's runtime, setup, CLI and tests now use Swift and a native C++ bridge.
LibRaw develops linear 16-bit sRGB; the native pipeline implements Lanczos
resizing, the existing learned tone/RGB model, relative light and OKLab color
adjustments, detail filtering and RAW-derived HDR. libjpeg-turbo, libheif/x265
and the pinned libultrahdr 2.0.2 encode the selected derivative; Core Image
writes adaptive and PQ HEIC from the gain-map JPEG. Native queues retain the
per-source RAW, baseline and edited caches without a worker process.

Native smoke tests validate the five selectable codec variants, 8/10-bit SDR
HEIC encoding, HDR headroom, output dimensions, adjustment changes, and
collision-safe paired exports. A real camera RAW and an existing editor
sidecar were used locally to verify development and an Ultra HDR JPEG export.
No original photos or private test outputs are included in the repository.

## Optimization milestones (2026-12-11)

Run `./scripts/benchmark-preview.sh` for two generated 24 MP SDR JPEGs,
or supply two local RAW/JPEG paths to measure real sources. Five iterations,
median/min/max in milliseconds; the worker benchmarks exclude UI drawing,
queue delays and asynchronous compression in the live adjustment/quality
change cases. The cold-load test includes the original comparison PNG.
Shader initialization is warmed before measurement. Local input paths and
photos are not stored in the repository. SHA-256 checks guard deterministic
pixel/preview output when comparing the same inputs and settings.

### Baseline (before optimization)

Apple Silicon, 8 CPU cores, 16 GiB RAM, macOS 26.7.3; native Metal enabled.
These are sample timings, not performance guarantees.

| Worker operation | Synthetic JPEG median ms | Two local CR3 median ms |
|---|---:|---:|
| Cold load | 76.32 | 960.79 |
| Live adjustment | 6.22 | 5.77 |
| JPEG quality change (display only) | 3.28 | 3.45 |
| Edited thumbnail | 13.55 | 868.61 |
| Return to photo | 45.49 | 893.18 |

RAW development dominates both thumbnail generation and returning to a
previous image. The existing live creative-edit pipeline is already fast.

### Milestone 1 — bounded developed-preview cache

The serial preview worker now retains up to four developed samples within
96 MiB, including any calibrated source HDR partner. The cache key includes
source path, size, modification timestamp, effective RAW options, sample
edge and sanitized crop. A hit restores only immutable development pixels;
styling is independently invalidated. Exports still develop full-resolution
sources independently. The same local CR3 inputs and benchmark workload:

| Operation | Baseline ms | Cache ms |
|---|---:|---:|
| Cold load | 960.79 | 958.41 |
| Edited thumbnail | 868.61 | 873.22 |
| Live adjustment | 5.77 | 5.34 |
| Quality change (display only) | 3.45 | 3.16 |
| Return to photo | 893.18 | 9.47 |

Return-to-photo development is eliminated on a cache hit (~94× faster in
this run). The four emitted preview/original SHA-256 digests match baseline.
Regression coverage includes JPEG source switches, modification invalidation,
crop and RAW settings changes, byte-identical revisits, and a local CR3.

### Milestone 2 — reduced development for background RAW miniatures

If the RAW options are neutral, crop is identity and LibRaw reports
compatible evenly aligned Bayer geometry, a display-only miniature uses
half-size sensor development before the normal styling and Lanczos fit.
Other RAW options, cropped photos, nonstandard geometry, foreground previews
and exports retain the exact full-development path. This approximation is
never used for exported pixels. The optional real-RAW regression test
compares the fast and exact miniature geometry and PSNR, and verifies custom
RAW options bypass the fast path.

| Operation | Milestone 1 ms | Milestone 2 ms |
|---|---:|---:|
| Cold load | 958.41 | 972.95 |
| Edited thumbnail | 873.22 | 177.06 |
| Live adjustment | 5.34 | 5.79 |
| Quality change (display only) | 3.16 | 3.43 |
| Return to photo | 9.47 | 9.30 |

The sampled CR3 miniature was ~4.9× faster, with 56.33 dB PSNR against
the exact 384px render. Foreground preview/original SHA-256 digests are
unchanged from baseline.

### Milestone 3 — reuse live display pixels and transfer native buffers

Codec-only changes reuse fitted pixels and the generated pre-encode bitmap.
HDR mapping changes rebuild the HDR bitmap while reusing its SDR base;
styling, crop and source changes invalidate both. The Swift bridge adopts
native output allocations with the native deallocator, and the SDR conversion
writes directly to the returned buffer rather than allocating a staging copy.

| Operation | Milestone 2 ms | Milestone 3 ms |
|---|---:|---:|
| Cold load | 972.95 | 884.72 |
| Edited thumbnail | 177.06 | 168.47 |
| Live adjustment | 5.79 | 4.11 |
| Quality change (display only) | 3.43 | 0.42 |
| Return to photo | 9.30 | 8.69 |

Quality-only display work was ~8.2× faster in this run. The real encoded
proxy is still recompressed independently; its new bytes reflect the new
quality. Foreground preview/original SHA-256 digests match baseline.

### Milestone 4 — reuse neutral RAW development and JPEG source information

Neutral original/crop comparison can reuse an exact matching RAW sample
without changing the active edited development. JPEG preview/export open
one ImageIO source for dimensions, orientation, map detection and capture
properties, and reuse the calibrated Core Image rendition rather than
re-probing it. Calibration failures still use the existing SDR/error or
original-container preservation behavior.

| Operation | Before ms | After ms |
|---|---:|---:|
| Edited RAW load, already developed neutral comparison | 1822.96 | 1002.09 |
| Cold Ultra HDR JPEG load | 102.01 | 85.83 |

The RAW comparison workload primes the neutral sample, then times a load
with changed RAW EV and neutral original requested. Run the JPEG workload
with `./scripts/benchmark-preview.sh --hdr-fixtures` (two synthetic
3840×2560 Ultra HDR JPEGs). All before/after preview and original SHA-256
digests match within each workload.

### Milestone 5 — indexed filmstrip and linear-time removal restore

The session indexes UUIDs and standardized source/copy identities instead
of rescanning all entries on import or viewport demand. Undo reconstructs the
order once, placing restored runs relative to old neighbors without moving
new virtual copies or imported rows.

`./scripts/benchmark-filmstrip.sh` measures the in-memory model only, with
500 synthetic entries and five runs. It excludes file I/O, AppKit drawing and
thumbnail generation.

| Operation | Before ms | After ms |
|---|---:|---:|
| Append 500 distinct sources | 476.38 | 2.76 |
| Resolve 400 twelve-photo viewports | 59.21 | 3.05 |
| Undo removal of 100 interleaved entries | 3323.98 | 3.60 |

The AppKit regression still checks viewport virtualization at 500 items,
native scroll delivery, hover behavior and stable presentation during motion.

### Milestone 6 — Metal and batch export profile

Run `./scripts/benchmark-preview.sh --export-profile [SOURCE_A SOURCE_B]`.
It reports seven isolated 24 MP-to-4K Lanczos resizes and three four-photo
4K export batches, output digests, GPU dispatches and process peak RSS.
The local CR3 runs used two workers with three CPU threads per worker.

Tested a disposable prototype that submitted both Lanczos passes in one
Metal command buffer instead of two. It halved resize submissions (14 to 7
for seven resizes) without changing dispatch count, resize pixels or any
export JPEG bytes. The alternating runs showed little isolated improvement
and no sustained export benefit:

| Run | Current resize median ms | Prototype resize median ms | Current batch median ms | Prototype batch median ms |
|---|---:|---:|---:|---:|
| Pair 1 | 35.83 | 35.18 | 3020.53 | 3144.83 |
| Pair 2 | 35.58 | 35.35 | 3280.23 | 3651.80 |

Process peak RSS was approximately 1.93 GiB with either engine. Keep the
existing Metal submission path; the prototype is not shipped. The
reproducible export profile remains available for investigating future
bottlenecks.

### Milestone 7 — direct bitmaps for original and crop previews

The native worker hands immutable sRGB bitmaps to the viewer, thumbnail
resizer and scopes. The cache charges the full raster size for originals
and cropped comparisons, and counts a shared SDR display frame once.
The encoded File preview and export codecs are unchanged.

Five-run worker medians in milliseconds on Apple Silicon with Metal,
using `./scripts/benchmark-preview.sh` and its `--hdr-fixtures` option.
The SDR inputs are 6000×4000 JPEGs and the Ultra HDR inputs are 3840×2560.
The baseline used the same crop requests on commit `8619169`.

| Operation | SDR before | SDR after | Ultra HDR before | Ultra HDR after |
|---|---:|---:|---:|---:|
| Load with neutral original | 71.52 | 40.19 | 83.40 | 54.34 |
| Build full-frame crop editor preview | 36.38 | 5.29 | 38.64 | 7.48 |
| Apply center 60% crop with neutral comparison | 329.16 | 295.23 | 286.21 | 261.12 |

The editor request measures the fallback when no current full-frame
display proxy is available. Crop application includes full source decoding
and rendering. Timings exclude AppKit presentation and digest generation.
For comparison with the baseline, the benchmark PNG-encodes the new
original and crop editor bitmaps after timing. All recorded SHA-256
digests matched, including the live frame after applying the crop.

### Homebrew update check (2026-12-14)

Five requests to the published tap formula returned HTTP 200 and transferred
4,371 bytes each. The median request took 98 ms (range 89–416 ms) on the
development Mac. These are network timings for the background check. A test
bundle with a Homebrew receipt and version 1.2.0 detected the live 1.2.2 formula.
