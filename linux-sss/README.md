# Experimental Linux SSS CLI (x86-64 / WSL)

This is a portable C++17/OpenMP CPU port of the macOS Studio's RAW-to-JPEG imaging path. It reuses the existing LibRaw development options, antialiased Lanczos-3 resize, learned tone curve/RGB and OKLab equations, light/color/detail adjustments, libjpeg encoding and libultrahdr HDR gain-map synthesis. There is no Python, ImageMagick or Metal in the rendering process. ExifTool is invoked solely for capture metadata; the selected EXIF groups avoid CR3 QuickTime date ambiguity. LittleCMS creates the sRGB ICC profile.

The pilot deliberately accepts CR2/CR3 with identity crop and JPEG SDR/Ultra HDR output only. Apple auxiliary images, HEIC, interactive UI, arbitrary crop and rotation are not implemented. It rejects unsupported inputs instead of silently changing the preset. Input files are read-only; output directory must not exist. Final publication should be performed by a separate verifying coordinator; a failed pilot export may leave an incomplete scratch output directory.

## Build and run

The CLI and SSS Light write the release from the repository's `VERSION` file
as `sss_version` in each export sidecar. The recipe format
(`photo_lab_sidecar_version`) and rendering behavior
(`processing_engine_version`) are versioned independently. Both start at 1.
Legacy presets without version fields remain supported. The CLI rejects
explicitly unsupported format or engine versions before rendering.

Install the C++ compiler/OpenMP, LibRaw, libjpeg-turbo, LittleCMS and nlohmann/json development headers, plus ExifTool. Build the same pinned libultrahdr 2.0.2 source used by Studio with static libraries (see root setup). Pass its source directory, static build directory and a new output executable path:

```sh
./linux-sss/build.sh LIBULTRAHDR_SOURCE LIBULTRAHDR_BUILD /path/to/sss-cli
/path/to/sss-cli --help
/path/to/sss-cli --preset pipeline.json --source photo.CR3 --out new-directory --threads 4
```

The build uses host CPU instruction tuning; rebuild on the target if moving between different CPU architectures. The CLI prints one JSON export receipt per source and creates a settings sidecar in the source-named output subdirectory. By default RAWs are processed sequentially, each using the specified OpenMP thread budget (1–16, default 4). Add `--jobs 4 --threads 2` for four concurrently rendered photos with two OpenMP threads per photo. Up to twelve concurrent jobs are supported. The product of jobs and threads cannot exceed the host’s detected logical CPUs; a Linux available-memory guard reserves 1.5 GiB per active job plus 2 GiB headroom before starting. `--continue-on-error` emits an ordered per-source error receipt instead of aborting the batch, allowing the coordinator to verify and publish unaffected candidates. Without that option the CLI returns a nonzero status if any source failed. Keep the output separate from the original archive. Run `./linux-sss/test.sh /path/to/sss-cli` for CLI guard and unsupported-input checks.

## Validation

Do not substitute this engine into production merely because compilation succeeds. Compare identical approved-preset RAWs against native macOS SSS for geometry, pixel fidelity, HDR reconstruction, capture metadata, source immutability and end-to-end throughput. Record the executable fingerprint and dependency versions before enabling a production lane.

### Initial Beelink validation (2026-12-08)

Four CR3 files (including portrait, landscape, small and large RAWs) passed independent production validation and compared to the already verified Mac SSS files at 63.13–74.23 dB sampled SDR PSNR, identical sampled reconstructed HDR peaks, and mean absolute linear HDR error at most 0.000060. Two CR2 files also passed (63.76–65.48 dB). The final four-thread CR3 repeat took 15.88 s for the remote native renderer and 23.99 s including upload, download and local validation; same four inputs on the existing two-worker Python lane took 40.25 s including transport/validation. The native and Python configurations use different thread budgets; this is a small workload pilot, not a language microbenchmark. Libraries on the tested target: GCC 13.3, LibRaw 0.21.2, libultrahdr 2.0.2 pinned build, libjpeg-turbo, LittleCMS 2.14 and ExifTool 13.55.

### Native independent verification

Build `sss-verify` on the local publisher (macOS or Linux) using `./linux-sss/build-verify.sh LIBULTRAHDR_SOURCE LIBULTRAHDR_BUILD OUTPUT_BINARY`. Run `sss-verify SOURCE.CR3 CANDIDATE.jpg WIDTH HEIGHT` with the requested fit box: this probes source geometry via LibRaw, verifies ICC and full SDR JPEG decoding, reconstructs real linear HDR using libultrahdr, and checks finite stride-8 HDR samples. It returns dimensions, bytes and HDR peak as JSON, without writing a decoded pixel file or using Python image libraries. Capture tags/orientation, source/transfer hashes and exclusive publication remain independent coordinator checks.

Parallel pilot: same eight CR3s, sequential four-thread 28.32 s, three concurrent three-thread 14.93 s, four concurrent two-thread 13.62 s. Final integrated native-only batch (including upload, digest and metadata checks, local native verification) 30.46 s, all eight validated.

Higher-concurrency Beelink pilot (12 logical WSL CPUs, 24 GB configured WSL RAM): same 12 CR3s rendered in 16.92/17.96 s at 4×2 (repeat), 13.88 s at 6×2, 18.36 s at 8×1, 13.98 s at 12×1, and 19.00 s at 6×1. Peak RSS at 6×2 was 3.60 GiB versus 7.22 GiB at 12×1, no swap increase. Six concurrent jobs with two threads each is the recommended tested setting for this host. All 12 outputs passed native validation; compared with baseline only the ICC creation timestamp bytes changed.

Adaptive SDR RAW recipes can include `"auto_exposure":{"raw":false,"creative":true,"target":0.2,"highlightCeiling":1.5}`. With `raw_options.auto_bright=true`, LibRaw automatically brightens the RAW, then the creative meter samples that same developed raster once at 768px. No second development. JSON receipt records measured median, P99, EV, metering milliseconds and one development.

### SSS Light (SDR batch renderer)

The standard macOS build includes Metal. Linux and WSL builds include CUDA when `nvcc` is on PATH, plus nvJPEG when its static libraries are available. Light selects the GPU automatically and keeps supported RAW stages, metering and resizing accelerated for presets that require CPU styling. Check `gpu_device`, `gpu_raw_stages` and `jpeg_encoder` in the JSON output. Use `--backend cpu` for reference output, `--backend metal` or `--backend cuda` to require fused GPU rendering, and `--jpeg-encoder cpu` to compare renderers with the same codec. See [GPU setup and measurements](../docs/SSS_LIGHT.md#gpu-acceleration).

Build the SDR-only target with `./linux-sss/build-light.sh OUTPUT_BINARY` on Linux or macOS; no libultrahdr dependency. Defaults: fused neutral-baseline creative kernel (exact fallback for unsupported profiles), persistent per-worker ExifTool, bounded input buffer up to 256 MiB. Select `--kernel exact`, `--metadata-process per-file` or `--input-file` for reference/fallback behavior. Light accepts CR2/CR3/DNG with the same LibRaw development path. The full CPU target retains HDR and its CR2/CR3-only input guard. Both print stage-level timings. See [LibRaw audit, dependencies, tests and measurements](../docs/SSS_LIGHT.md).

New exports write full-filename sidecars in `.sss/`. Omit `--preset` to load the compiled pipeline recipe from each source folder’s `.sss/default.sss.json`; an explicit preset overrides it. GUI-created folder defaults contain the required `pipeline_preset`.
