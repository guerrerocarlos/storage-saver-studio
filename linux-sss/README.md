# Experimental Linux SSS CLI (x86-64 / WSL)

This is a portable C++17/OpenMP CPU port of the macOS Studio's RAW-to-JPEG imaging path. It reuses the existing LibRaw development options, antialiased Lanczos-3 resize, learned tone curve/RGB and OKLab equations, light/color/detail adjustments, libjpeg encoding and libultrahdr HDR gain-map synthesis. There is no Python, ImageMagick or Metal in the rendering process. ExifTool is invoked solely for capture metadata; the selected EXIF groups avoid CR3 QuickTime date ambiguity. LittleCMS creates the sRGB ICC profile.

The pilot deliberately accepts CR2/CR3 with identity crop and JPEG SDR/Ultra HDR output only. Apple auxiliary images, HEIC, interactive UI, arbitrary crop and rotation are not implemented. It rejects unsupported inputs instead of silently changing the preset. Input files are read-only; output directory must not exist. Final publication should be performed by a separate verifying coordinator; a failed pilot export may leave an incomplete scratch output directory.

## Build and run

Install the C++ compiler/OpenMP, LibRaw, libjpeg-turbo, LittleCMS and nlohmann/json development headers, plus ExifTool. Build the same pinned libultrahdr 2.0.2 source used by Studio with static libraries (see root setup). Pass its source directory, static build directory and a new output executable path:

```sh
./linux-sss/build.sh LIBULTRAHDR_SOURCE LIBULTRAHDR_BUILD /path/to/sss-cli
/path/to/sss-cli --help
/path/to/sss-cli --preset pipeline.json --source photo.CR3 --out new-directory --threads 4
```

The build uses host CPU instruction tuning; rebuild on the target if moving between different CPU architectures. The CLI prints one JSON export receipt per source and creates a settings sidecar in the source-named output subdirectory. Multiple RAWs are processed sequentially, each using the specified OpenMP thread budget (1–16, default 4). Keep the output separate from the original archive. Run `./linux-sss/test.sh /path/to/sss-cli` for CLI guard and unsupported-input checks.

## Validation

Do not substitute this engine into production merely because compilation succeeds. Compare identical approved-preset RAWs against native macOS SSS for geometry, pixel fidelity, HDR reconstruction, capture metadata, source immutability and end-to-end throughput. Record the executable fingerprint and dependency versions before enabling a production lane.

### Initial Beelink validation (2026-12-08)

Four CR3 files (including portrait, landscape, small and large RAWs) passed independent production validation and compared to the already verified Mac SSS files at 63.13–74.23 dB sampled SDR PSNR, identical sampled reconstructed HDR peaks, and mean absolute linear HDR error at most 0.000060. Two CR2 files also passed (63.76–65.48 dB). The final four-thread CR3 repeat took 15.88 s for the remote native renderer and 23.99 s including upload, download and local validation; same four inputs on the existing two-worker Python lane took 40.25 s including transport/validation. The native and Python configurations use different thread budgets; this is a small workload pilot, not a language microbenchmark. Libraries on the tested target: GCC 13.3, LibRaw 0.21.2, libultrahdr 2.0.2 pinned build, libjpeg-turbo, LittleCMS 2.14 and ExifTool 13.55.
