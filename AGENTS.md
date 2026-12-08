# Photo Lab development handoff

Photo Lab is the standalone continuation of SS Photo Lab from organize-backups commit 4d47260.
Do not depend on the old checkout or production backup tooling. Read the root README and macos-photo-lab/README.md; historical decisions and benchmarks are in docs/PHOTO_BENCHMARK_2023.md.

- Native SwiftUI/AppKit interface: macos-photo-lab/PhotoLab.swift; typed settings in PhotoSettings.swift; helpers and unit tests alongside.
- Persistent JSON-lines Python preview worker: macos-photo-lab/worker.py, numerical stages and encoders under scripts/, learned baseline and historical versions under profiles/.
- Default output: 4K fit box, aspect preserved, no upscale, Q40. JPEG and HEIC retain independent configurations. HDR should be genuine gain-map JPEG or adaptive/PQ HDR HEIC, not just SDR brightness. Preserve original RAW files.
- Preview development uses up to 1440px; full export independently develops RAW at requested size. UI is grayscale, 300ms trailing-edge debounce, independent high-priority preview and lower-priority export/profile workers, coalesced settings persistence. Keep expensive work off the main thread.
- Curves / HDR / Edit / None segmented selector; modified Curves/Edit and enabled HDR marked by dots. Hold Space to compare in Single view.
- Built-in Learned Manual Look and Default Settings profiles auto-created on first startup; personal saved settings retain the legacy path ~/Library/Application Support/SS Photo Lab/Saved Settings for compatibility. Preserve bundle identifier com.ssphoto.lab; default installation is ~/Applications/Photo Lab.app. Local references and preferences are not version-controlled.
- After each app change, build/install and restart the app; verify behavior and run relevant tests. Update documentation with behavior changes. Never commit personal photos, credentials, local dependencies, or unrelated files.
