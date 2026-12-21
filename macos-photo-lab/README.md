# Storage Saver Studio — experimental macOS client

For standard installation, use the [Homebrew instructions](../README.md#install-with-homebrew-macos-15).
The following commands build directly from a development checkout.

Build and install the native SwiftUI/AppKit app on macOS 15+:

```sh
./macos-photo-lab/build.sh
open "$HOME/Applications/Storage Saver Studio.app"
```

The optional first build argument specifies a different app bundle path.
The bundle contains its learned baseline and native library dependencies, and a multiresolution app icon generated from the original vintage slide-carousel projector artwork in `assets/AppIcon.png`. The build creates a compatible ICNS and, when supported by the installed Xcode tools, the modern macOS Icon Composer asset catalog.
It is locally ad-hoc signed and does not need Luminar or Python. Run
`./setup.sh` from the repository root first to install LibRaw, libjpeg-turbo,
libavif, libimobiledevice and build pinned libultrahdr with HEIF disabled. The app runs entirely in Swift and C/C++,
using libaom for AV1 encoding. It has no interpreter or
external rendering subprocess. Native dependency notices are in
`Contents/Resources/ThirdPartyNotices` inside the app bundle.
See the [photo benchmark record](../docs/PHOTO_BENCHMARK_2023.md) for
the underlying pipeline. The updater checks GitHub at launch and hourly; see [In-app updates](../README.md#in-app-updates). Photo processing remains local.
Click the installed version to the left of **HDR display** to check GitHub
for updates. When a newer stable release is available, the dialog links to
its changelog and shows the Homebrew upgrade command. **Copy Command**
copies it to the clipboard. Run it in Terminal to update a Homebrew installation.

The native CPU path and [browser WebAssembly engine](../web/README.md) both include [shared/Pixel.h](../shared/Pixel.h) for exposure, tone, OKLab color ranges and generated HDR highlight gain. The macOS build still uses its own Metal acceleration and Apple imaging frameworks. Building the app does not require the web toolchain.

## UI colors

Press **⌘,** or choose **Storage Saver Studio → Settings…** to open
`~/Library/Application Support/Storage Saver Studio/UI Colors.txt` in the
default text editor. The file starts with every app theme color and its
default RGB hex value, including window and viewer surfaces, text, controls,
status indicators, filmstrip, crop guides, curves, scopes, and each stop
of the slider gradients.

Set colors as `name = #RRGGBB` and save to apply them to the open app.
Lines beginning with `#` are comments. Remove or comment out individual
settings to restore their defaults. If a line is invalid, the app displays
its line number and keeps the last valid palette until the file is fixed.
The Opt., Prog. and Lossless checkboxes use the same gray `window.accent`
as the adjustment panel checkboxes. Native macOS menus, dialogs and system
cursors use the system appearance.
Theme settings are local and affect UI drawing only.

The compact top toolbar shares the window’s traffic-light row. Use the
blank space between its controls to drag the window. The toolbar accepts
photo drops through the native window import target. This also covers the
sidebar, preview footer and empty window areas. Videos and other non-photo files are silently skipped, including in mixed drops with photos.


## Apple File Conduit

Connect an iPhone or iPad by USB, unlock it and trust this Mac. Select photos
as usual. Studio uses Image Capture for discovery, the grid and thumbnails.
On the first original download, Studio tries Apple File Conduit (AFC) for that
specific device. Selected imports, the manual camera importer and **Copy To…**
share this behavior. The device header shows **AFC** or **PTP** after a transfer.

Studio reads local DCIM originals and matching full-size edits in small chunks.
It checks the size and file metadata before and after reading. If it cannot
identify the phone, match a file unambiguously or finish the read, it falls
back to Image Capture in a separate staging path. An unresponsive AFC connection
is skipped for the rest of the session. Reconnect to try it again. The app
never writes to the phone. Other cameras and mounted drives work as before.

The app bundles libimobiledevice and its dependencies. For an existing
development checkout, rerun `./setup.sh` to enable AFC before building.

## Copy all device photos

Select a connected camera, unlocked iPhone, SD card or drive in **Devices**.
When its catalog is ready, click **Copy To…** in the device header and
choose a destination folder on another drive. The command includes every
available supported photo, even unselected or previously imported ones.
It leaves the device, carousel, editing selections and local import records
unchanged. Videos and offline cached previews are excluded.

For mounted drives, Studio reads the entire drive from its root, even when
you’re browsing a subfolder. For a folder using **Import Selected**, the
command covers that folder tree. Hidden files, packages and symlinks are
skipped. Choose a destination outside the source tree. Studio puts originals
directly in the chosen folder. It reuses a byte-identical file with the same
name and adds suffixes like `-2` when different photos share a name.

Studio copies one original at a time through a private staging folder and
checks its file size before making it visible. An extraction gets 60 seconds.
Failed or timed-out items get one more attempt after the first pass.
The header shows verified photos / total photos and the percentage verified.
A bright inner frame identifies each verified photo in the source grid for
the current copy job. Click the count to inspect issues and reveal the
destination in Finder. **Stop** keeps completed files. Run **Copy To…**
again with the same folder to check existing files and fill gaps.

Keep the phone unlocked and the device connected. Switching USB cameras
or disconnecting the active source stops its transfer. Selected camera
imports wait until the device copy ends. Eject is disabled for drives
involved in an active copy.

## Sources and folder selection

Use the sidebar button beside the window controls to show or hide Sources.
**All Photos** opens a zoomable grid with folder shortcuts, photos in
in-place folders, imported originals from all devices and other library
files. Each file appears once. Click a folder to browse it. Selecting photos
temporarily filters the All Photos carousel. Clear the selection or reopen
All Photos to return to the whole library. Switching sources keeps the
same photo's edits, review marks, virtual copies and export history.
Navigation, range selection and batch saves follow the current carousel.
Camera-only items become editable and exportable once copied.

Drop one or more folders anywhere in the window or use **File → Add Folder…**
(⇧⌘O). Click an SD card or external drive under **Devices** to browse one
directory at a time. Double-click a folder to enter it and use the up arrow
to go back to its parent. Click photos to put them in the carousel or
double-click a photo to edit it directly on the drive. Double-click other
files to reveal them in Finder. Click the drive again from the editor to
return to the same directory.

Drag a folder or the current path into **Folders** to save a shortcut.
Browsing alone adds no shortcuts and copies no originals. Click the eject
button beside the drive name to eject it. Saved shortcuts dim while the
drive is offline and become available again when it is reconnected.
The sidebar remembers folders and their grid selections. Use a folder's
context menu to remove its shortcut without deleting files.

For a removable drive, enable **Import Selected** in the folder grid or its
sidebar context menu to cache previews and copy checked originals to this
Mac. Turn it off to work directly from the folder again. The two modes keep
separate selections. Existing local copies stay on disk in either mode.

Selecting a folder shows a grid of supported photos throughout that folder and
its subfolders. Hidden files, package contents, symbolic links and non-photo
files are skipped. Selection applies to the photos found across the full tree.
Use **⌘+** (or **⌘=**) and **⌘−**, or pinch on the trackpad, to resize
the grid thumbnails. Grid zoom is shared across folders and cameras for the session
and is independent of photo preview zoom. During the session, **All Photos**,
each folder and each device remember their own vertical scroll position.
When you return from editing, Studio restores the partial row you were viewing.
If the grid layout or file order has changed, it tries to keep the same photo
near the top.
In any photo grid, click a tile to add or remove it, Shift-click to include
a range, or use **Select All** (⌘A) and **Clear**. Drag from one photo to
another to add the entire range in grid order, including both endpoints.
Drag back to shorten the range before releasing. Existing selections stay
checked. Use **⇧←** and **⇧→** to extend a selection one photo at a time
in grid order. Reverse direction to shorten it. With no selection, **⇧→**
starts at the first photo and **⇧←** starts at the last. The same device
import and offline rules apply as when clicking.
Double-click any photo to select it and open it in the editor.
While browsing the grid, **Curves / HDR / Edit** is disabled and shows no
selection or edit dots. Opening a photo restores the previous panel and
its indicators. If you closed the panel before browsing, it stays closed.

The carousel always runs from **oldest on the left to newest on the right**.
Studio uses the capture timestamp, including fractional seconds and UTC offsets
when available. Photos still on a camera use the date supplied by the device.
If a local file has no capture time, Studio tries the device date, the TIFF
timestamp and then the file dates. Filenames break ties. Virtual copies stay
beside the source. Arrow navigation and Shift selections follow this order.
The grid keeps its own order. Older libraries sort after a background metadata
scan and save the dates for future launches.

Only highlighted photos appear in a folder's carousel. Click a carousel thumbnail or **Edit Selected** to edit.
Click the folder again to reopen and refresh its grid. The grid chooses
which photos to show. Multi-selection in the carousel still controls
synchronized edits.

## Import from a USB camera

Connect the camera and turn it on. For an iPhone, connect via USB,
unlock it and trust this Mac if prompted. Select the device in **Devices**.
For a Fujifilm X100VI, set **Network/USB Setting → Connection Mode → USB CARD READER**.
Allow removable volume access if macOS asks. If the camera stays missing, check
**System Settings → Privacy & Security → Files & Folders → Storage Saver Studio**,
then reopen the importer. The camera does not need to appear in Finder.
Studio uses macOS ImageCaptureCore directly. You can leave Image Capture closed.

Each camera has its own entry under **Devices**, with **Offline** beside
its name when disconnected.
Studio shows **Reading photo list…** while macOS lists files, with a percentage
when the device reports progress. **Preparing photos…** follows while Studio
builds the grid. If cached photos are already visible, look for the progress
message under the device name above the grid. Keep the device connected
until the selection controls are ready. For libraries
over 128 photos, Studio loads thumbnails on demand, one at a time. The
carousel has priority, then the visible grid after scrolling settles.
Scrolling past a photo skips its queued request. Previously viewed previews
are reused from `~/Library/Application Support/Storage Saver Studio/Device Previews`.
Photos without a cached preview may show a placeholder when offline.
For up to 128 photos, Studio also fills the remaining previews in the
background while **Caching previews…** is visible. The shared device
thumbnail cache targets 48 MiB and 128 images. Visible tiles and the
carousel can retain their own references.

Studio tries the second ImageCaptureCore thumbnail interface only if the
first fails to supply a usable preview. RAW camera previews
come from the camera’s embedded thumbnail; Studio does not need to import or
develop the full original to show them. For locally copied RAWs, Studio also
extracts the embedded preview directly if ImageCaptureCore did not provide one.
A circular arrows badge marks originals still on the device.
The carousel uses cached grid previews immediately, including while originals
are queued and after a restart. Edited or exported thumbnails take priority
as soon as they’re available.

Right-click a camera or removable drive under **Devices**, choose **Remove
Device…** and confirm to clear its cached previews and stop queued imports.
A transfer already in progress may finish. Studio keeps your originals,
imported photos, edits and saved folder shortcuts. The device appears again
when reconnected or when Studio restarts with it attached. To forget just
one **Import Selected** folder and its previews, right-click it under
**Folders** and choose **Remove from Sidebar**.

Cameras always use **Import Selected**. Dragging starts imports only on
release. Double-click a camera-only photo to prioritize its import and open
it in the editor as soon as the local copy is ready. Only checked photos appear
in that device’s carousel. Studio copies selected originals one at a time to
`~/Pictures/Storage Saver Studio/Camera Imports`. Click the carousel or
**Edit Selected** to start editing. Clicking a pending thumbnail prioritizes
it after the current transfer. Use the sidebar to pause or resume copying.
Unchecking removes a queued transfer. A copy already in progress can finish.
Unchecking never deletes an original, preview, local copy or saved edit.

With the camera disconnected, local copies remain editable. Other previews
appear at half brightness. Select one for a prompt to reconnect the device
with the original card. Studio recognizes previously imported files and
reuses verified local copies when you select them again.

For a different destination, use **File → Import from Camera…** (⌘I).
Pause any background import first.
Browse thumbnails on the camera, filter by format (for example, RAF), and
use ⌘-click, Shift-click or **Select All** to select photos. **Import Selected**
copies only those originals to `~/Pictures/Storage Saver Studio/Camera Imports`
or the folder you choose. Videos are skipped. Nothing on the camera is edited
or deleted. Keep the camera connected until copying finishes. **Stop After This
Photo** finishes the current file and opens the completed photos.

Studio checks the size of each copy before opening it in the filmstrip.
An identical file with the same name is reused. Different files with the
same name get numbered suffixes. Keep the local originals for future edits
and exports after disconnecting the camera. Removing a photo from the
filmstrip leaves the local original in place.

## Browser integration

Use the registered `sss://review?raw=…&processed=…` scheme with percent-encoded absolute local RAW and processed image paths. It selects the RAW in the filmstrip and attaches the processed JPEG as its comparison reference, respecting the photo’s explicit pane preference. No media write, export or network request is triggered.

## RAW brightness and CLI metering

LibRaw’s **Auto brightness** starts on for new RAW photos and turns back on
when you reset adjustments. Turning it off under **RAW Development** applies
to the selected photos. Previously edited photos, sidecars and explicit folder
defaults retain their saved settings.

The independent creative Exposure and RAW exposure sliders remain available. The experimental Auto Exposure buttons and calibration sliders are no longer exposed in the editor. Existing presets and CLI metering remain compatible: `sss-cli --meter RAW [target_fraction] [highlight_ceiling]` (defaults 0.0325 and 1.2) reports the recommended EV, median linear luminance and bright-channel P99 without exporting.

**Copy and paste settings:** Cmd+C on a photo copies its complete adjustments, curves and output choices as native clipboard data, and a compact version-2 JSON text containing only differences from neutral defaults. Cmd+V replaces settings on selected destination photos with undo support; Shift+Cmd+V merges only explicitly shared fields into each photo, leaving omitted values intact; normal text-field copy/paste is unchanged. Clicking a carousel thumbnail exits any stale slider text editing; copy and paste follow the highlighted carousel selection even when another RAW is still developing. The shared floating notice area at the top center of the edited image confirms copy/paste, settings and saved destinations without changing the live preview size. Informational notices disappear automatically; errors stay until dismissed or replaced by a newer notice, and their details can be copied. Dialogs that require a decision remain dialogs. The native snapshot and text are published together as one pasteboard item. Paste the same JSON into a text editor or chat for sharing. The text omits duplicated pipeline data, default values and the active codec favorite; non-default curves and inactive codec choices remain shareable. Paste compact JSON back into Studio to reconstruct defaults plus changes; legacy version-1 JSON remains accepted. For a complete CLI pipeline preset use an exported sidecar. Legacy global Auto Exposure calibration values are retained for clipboard compatibility and included in the compact JSON only when non-default (target fraction and highlight-ceiling factor); regular v2 paste restores missing calibration values to defaults, merge-paste leaves them intact. Legacy full clipboard text without calibration leaves the current calibration alone. Neither clipboard format includes source paths or image bytes. Reset All resets creative, RAW and curve adjustments per selected photo, preserving output format, encoding, resolution, HDR state/settings, both codec favorites and the global metering calibration.

## Embedded auxiliary maps

The layered-map button beside Eye appears only when ImageIO can identify auxiliary data. Choose HDR gain map, depth/disparity, portrait effects or semantic mattes (skin, hair, teeth, glasses, sky, when present). Brightness, contrast, inversion and reset alter only the map preview and separately saved lossless AVIF. For calibrated HDR, the HDR strength slider changes the actual exported gain; non-HDR maps are not reattached to the compressed image. For JPEG and AVIF inputs, Save Original Container copies the original file and its embedded auxiliary images byte-for-byte. Uncalibrated maps remain viewable; native HDR export refuses to fabricate their calibration. `sss-cli --preserve-jpeg` uses an unchanged original-container fallback in that case and never adds a synthetic HDR map to ordinary SDR JPEGs. See the root README for the command.

## Use

**Reference comparison:** drop photos anywhere in the app window to import them. Hold Option while dropping a single RAW, JPEG or other supported image on the left half of the viewer to attach it as a comparison, without adding it to the carousel or affecting edits, scopes or export. Each reference belongs to the carousel photo (including virtual copies) it was dropped beside. Its source path and the independently saved, manually selected pane preference are remembered in the local carousel manifest across app restarts; no reference files are copied. Switching photos restores their own reference or the single viewer if none is attached (an explicitly opened empty pane is also remembered across restarts). The icon-only Reference toolbar toggle uses the same pill styling as Crop (brighter when active) and starts off for every new photo, even if it already has an attached reference: select a photo to enable its own pane, even before attaching an image, or close it to return to the single viewer. With no selected photo the toggle is disabled and the pane cannot carry over to another photo. Only a manually enabled toolbar preference restores an open pane at startup. Dropping a reference, reopening batch exports, or opening a browser review link attaches the reference without changing that preference. Older visibility flags without recorded manual intent migrate to hidden once, retaining the attached reference. Crop temporarily hides the pane without discarding the preference. Duplicating a photo copies its reference link and visibility independently; with an empty carousel, both halves import normally. With the reference hidden, hold **Control-Space** to temporarily show it in the single live viewer; release Space to restore the edited image. Plain Space and Eye still show the original source; drop another on the left to replace the active photo’s reference. Reference images are decoded independently at up to 1440 pixels. Pan or zoom either pane; if aspect ratios differ by at most 5%, both share the same fitted-image magnification and normalized pan center (including the zoom shortcuts). Different aspect ratios are independently navigable. Momentary Ctrl-Space comparison uses matching framing for compatible references without changing the live view. Crop and image-only presentation temporarily hide the reference. Settings-file drops and carousel imports remain unchanged.

The native close, minimize and zoom/full-screen buttons share the top toolbar, with no separate title bar. Drag an empty toolbar area to move the window. On first launch the app opens maximized to the available desktop area on its current screen; later launches restore its last normal window size and position, including the previous display if still connected. If a display was removed or rearranged, the window is fitted onto an available desktop. Full-screen presentation and minimization do not replace the saved normal window geometry. Drag the small horizontal handle below the pinned scope to adjust its height; the size is remembered across restarts and constrained to leave space for the editor. **⌘⇧R** (Restart Storage Saver Studio in the application menu) flushes edits and relaunches the app; it is disabled during export or an active crop. It stays in the normal macOS Space; ⌘X remains the independent image-only full-screen presentation shortcut.

1. Drag one or more camera RAW or JPEG photos onto the live preview or the
   horizontally scrollable bottom filmstrip (native AppKit clip view and momentum, scrollbar hidden). Up to 128 photos keep native cells mounted like a static presentation; larger carousels mount only a bounded neighborhood, coalesced when the viewport moves beyond it. Scrolling moves the existing native clip view without per-delta cell reconciliation, viewport publishing, or SwiftUI notifications. Hover-to-original clears when scrolling begins and requires fresh pointer movement after scrolling/centering; incoming miniature edited-thumbnail updates are coalesced in an independent native presentation store and pause during scrolling, then resume at idle without notifying the main SwiftUI model. Queued background carousel rendering and settings snapshots also yield during motion; original and edited thumbnail decoding run one at a time, off-main, with a small CPU budget. Drag its top handle to resize
   thumbnails from 50 to 256 points (128 by default). Click any thumbnail
   to select it; **⌘←** / **⌘→** or **⌘⌥←** / **⌘⌥→** switch to the previous and next photo. **⇧←** and **⇧→** extend or shorten the range in carousel order, keeping earlier ⌘-click selections. Photo changes remove the old raster immediately and fade the new one in against black, without overlapping images, and selected thumbnails scroll smoothly into the center over about 340 ms, with a frame-paced transition that cannot be skipped by a slow photo load (both honor Reduce Motion). Thumbnail refreshes and queued carousel rendering wait for centering to finish. Background carousel edits render directly to a display-only SDR raster of at most 384 pixels, without JPEG/AVIF encoding or full-size comparison proxies. Originals and edited miniatures load on demand after scrolling settles, for the current viewport and a small adjacent margin, with a 48 MiB decoded-thumbnail budget (visible/nearby photos are protected). Full preview assets use a separate 96 MiB / eight-photo recent cache, with the active photo protected. Recycled cells release their previous images; offscreen entries retain their metadata and aspect ratios. Rendered thumbnails retain a separate, bounded 384-pixel-long-edge edited raster; the original is shown only on hover when an edited preview is available. Shift-click selects a contiguous range, Command-click adds or removes individual photos (at least one remains selected), and **⌘A** selects all photos. Selected thumbnails have a gray outline; the active photo has a brighter outline.
   Press **Delete** or **⌘Delete** to confirm removal of selected photos from the carousel. The original files stay on disk. **⌘Z** restores a manually removed photo or selection in its previous order, with edits, review marks and recent cached previews; **⌘⇧Z** redoes the removal. Missing-source automatic pruning is not undoable. Double-click a thumbnail to reveal the original source file in Finder. Shift-double-click or Command-double-click reveals that photo’s most recently saved JPEG or AVIF, if it exists; it never starts an export. **⌘D** creates a virtual copy next to each selected photo, preserving its current edits but starting a new independent edit history and review state. The original file is not copied. The active copy is selected alone so subsequent edits do not change the other photos. Virtual copies persist across app restarts and export with a stable creation timestamp (UTC) and short unique ID, e.g. `IMG_8501-edit-20261208-153000-123-a1b2c3d4.jpg`. Save remembers separate output pairs for each copy and codec; reopening a virtual copy’s export resolves the original source and restores that edition without changing the original edit. Press **P** or **Z** to mark the selected photos Picked (white heart) or **X** to mark them Rejected (white X and 50%-dimmed thumbnail). Both marks are unframed at the thumbnail’s bottom right, immediately to the left of the checkmark when both are present. A bare checkmark at the thumbnail’s bottom right indicates that the photo has a recorded successful export; it remains visible across restarts and does not appear just because a preview was rendered. Press **U** to unmark the selected photos. Repeating a pick or reject shortcut keeps the mark in place. Review marks persist across restarts and do not change edits, exported files, or save selection.
   Adjustments changed on the active photo are synchronized to the other
   selected photos, preserving unrelated settings. **⌘C** copies the active
   photo settings and **⌘V** pastes the full settings to all selected photos.
   Newly queued
   photos show the camera's unedited embedded thumbnail (or a neutral RAW
   development if unavailable). First opening a RAW applies the latest
   active adjustments, then updates the thumbnail with the rendered preview.
   Revisited photos retain their individual edits and undo/redo history.
   A bounded session cache keeps encoded previews, measurements and recent
   display frames. Neutral originals and cropped comparisons stay in memory
   as sRGB bitmaps shared with the viewer and scopes. The crop editor also
   receives its full-frame preview directly. Switching to an unchanged
   photo with a cached display frame shows it immediately. Changed settings invalidate the matching
   preview; the next render activates the correct source lazily.
   Thumbnail dots are gray while queued for a new render, red while
   rendering, and green after completion. Exported photos also
   receive an actual export thumbnail. Hover to compare the original. The viewer is single-pane unless the reference comparison is visible. Hold Space or the Eye button in Tools to compare with the original photo without edits;
   release to return to the edited preview. After a crop is applied, comparison uses the same cropped and rotated framing and zoom as the edited preview; the full uncropped original is retained for the crop editor. Pinch or use the mouse wheel
   (⌘ + two-finger scroll also works) to zoom at the cursor. Drag or
   two-finger scroll to pan. **⌘+** (or **⌘=**) and **⌘−** zoom in and out around the center of the preview. **⌘1** fits the image to the window, **⌘0** shows 1×
   (one preview pixel per display pixel), and **⌘2** through **⌘8** show 2× through 8×.
   Double-click toggles between fit and 1×. **⌘X** opens an image-only
   native full-screen view, hiding the toolbar, sidebar, footer and filmstrip.
   Press **⌘X** again or Escape to restore the editing interface.
   Zoom, pan, Space comparison and momentary H (HDR display off) also work in full screen.
   Zoom and pan remain unchanged
   during rendering and Space comparison; a new photo starts fitted.
   Zoom uses the existing preview proxy without changing export settings.
   The original is
   cached with default RAW development and neutral SDR display, independent of
   editing settings. The full filmstrip, active photo, individual settings
   and exported-file references are remembered across restarts. Thumbnails
   regenerate from the original RAWs or existing exported files; missing
   sources are automatically removed from the carousel at startup or during use. No files are deleted. Drop an exported JPEG or AVIF onto either viewer
   or filmstrip to reopen the original source photo with the matching
   full-filename .sss.json settings in the hidden .sss subfolder (or legacy full-filename or stem-only .photolab.json sidecars in .photolab or beside the image). New sidecars include the absolute source
   path for local use. With no matching sidecar, Studio looks for embedded
   settings even if you renamed or moved the export. It checks known carousel
   sources and the folder containing the export for the recorded filename,
   verifying the byte count and SHA-256 fingerprint. For new exports, Studio
   also checks [dated backups](#locate-an-original-in-a-dated-backup). If the
   source is missing or ambiguous, Studio asks you to locate it. Keep the original to continue
   editing at full quality. The exported file contains the recipe, not a copy of
   the source pixels. **File → Load Settings…** and `sss-cli --preset` also accept
   a Studio JPEG or AVIF to apply its settings to another photo. Imported edits replace
   only that photo's settings, not the other selected photos. ImageIO accepts standalone photos including JPEG, AVIF, HEIC/HEIF, PNG, TIFF, WebP, BMP and GIF where supported by the system. Camera RAW stays on LibRaw. They start with neutral edits and SDR output (or HDR for a calibrated HDR source) at the active compression quality and resolution; the RAW development controls are hidden. ImageIO honors EXIF orientation and converts the source color profile to sRGB before the native editing pipeline. Save produces a new JPEG or AVIF and a matching sidecar without modifying the original file.
   The manifest is stored locally in
   `~/Library/Application Support/SS Photo Lab/Filmstrip.json` and contains
   references and settings, not photos. Undo history and the export folder
   remain session-local.
2. **Reset All** in the adjustments panel restores the identity tone/zero
   RGB baseline, every adjustment, per-format output configurations and
   4K with JPEG quality Q40 and AVIF quantizer QP 38. Both pickers list options
   from lowest to highest quality. JPEG offers Q10 through Q100 in steps of 10.
   AVIF offers QP 63 followed by QP 60 through QP 0 in steps of 10.
   The current value also appears if it falls between presets. Current editing settings are remembered
   privately across restarts. There is no separate Save Settings toolbar;
   **Save** (⌘S) saves both the photo and its reusable settings.
   Each slider resets independently to its default value. The last selected slider has a background highlight without an outline;
   hovering an adjustment row immediately selects it without changing its value (while a drag or scroll is active, the gesture keeps its initial target);
   dragging during that initial click adjusts it normally. The native thumb tracks each pointer event without entering a blocking mouse-down event loop, even for an already-selected slider; private preview drafts are coalesced to at most 60 Hz (including a deferred first callback), and the exact final value is committed once on mouse-up. The main observable settings, undo history, synchronized carousel edits and settings persistence are untouched during a photo-adjustment drag. The first draft switches the independently observed footer to adjustments without clearing the encoded raster or republishing the main model. Clickable controls use the pointing-hand cursor; resize and pan targets retain their dedicated cursors. Completed draft frames go directly to the AppKit viewer; only the active numeric readout and an independently observed scope (up to about 7 Hz) update. Encoding estimates and queued background carousel renders resume after release. If the exact final draft frame is already displayed it is reused instead of regenerated. Carousel settings snapshots wait for 200 ms of idle and unchanged preview/thumbnail views skip unnecessary updates.
   Scroll horizontally with a trackpad or mouse wheel, or hold Shift while scrolling vertically, to adjust the slider under the pointer. Away from a slider the gesture adjusts the last selected slider, except over the viewer and filmstrip. The native thumb accumulates precise deltas immediately, with the same isolated preview draft as a mouse drag. A gesture commits its final value once at the end (or after 140 ms of inactivity); momentum does not change editing values. Up/Down
   navigates sliders.
   The interface remains grayscale apart from the status dot and subtle blue-to-gold Warmth, green-to-magenta Tint, gray-to-coral Saturation and gray-to-teal Vibrance tracks. Select any of the 12 OKLab hue ranges by clicking its colored dot (the selected dot has a white ring). Individual hue saturation, luminance and rotation tracks update to represent the selected OKLab hue sector; rotation shows its ±60° range. Tonal, detail and encoder controls remain grayscale.
   Sliders have thin gradient tracks, 24 × 14 point rounded thumbs with a padded grab area and borderless editable numeric labels; keyboard and accessibility actions remain native AppKit operations. Tab navigation remains active but button and slider focus halos are hidden; editable text fields and actual selections retain their visual cues. The bottom-right status dot is green when idle and red while rendering. After two seconds of continuous processing a small spinner appears beside the red dot until processing finishes. The last known output size remains in the preview
   footer. **Undo / Redo** (⌘Z / ⇧⌘Z)
   remains keyboard-only and restores explicit carousel removals or the previous/next complete editing state, including Basic and
   Advanced settings, graph edits, per-format output configurations and preset selections.
   Continuous drags and scroll adjustments are grouped; a new edit discards
   the redo branch. History is session-local and does not undo file exports
   or settings sidecar creation.
   Light controls precede Color, then all advanced sections in the same
   scrollable sidebar (native scrollbar hidden). A pill-shaped segmented Curves / HDR / Edit / ⓘ selector immediately left of Save chooses
   the editing panel; clicking the active pill again deselects it and hides the complete right-hand panel, including its scope. All four panels share a 340-point default sidebar width. Drag the divider horizontally to resize it; the selected width persists across panel switches, photos and app restarts. The Adjustments header has a master flat switch; the Light, Color, RAW Development, Individual Color Ranges and Detail cards each have smaller switches at their top-right corners. Disabling a card bypasses just its adjustments; RAW Development returns to default RAW options. The master bypasses all five without changing their individual switch states or slider values. The switches persist per photo and in saved settings, and affect previews and exports. Curves, HDR, crop and output encoding remain independent. The compact Curves header contains a flat, non-animated unlabeled enable switch immediately to the left of Luminance/RGB and Reset All at the right, with no point count, baseline title or separate close button. Turning the switch off bypasses both curve adjustments in previews and exports without deleting them; each photo remembers its switch state. Curves’ Luminance/RGB tab selection, luminance scale and RGB channel persist when switching photos; narrow panels stack controls and simplify axis labels. The independent Scope selector is pinned above Edit, HDR or Curves, so the graph or sliders remain below it while scrolling. Scope and adjustment headers share the same leading alignment and height; the gap below Adjustments visually matches the gaps between cards. Choose Histogram (RGB and luma level distributions), Luma Waveform (spatial brightness), RGB Parade (separate channel waveforms), Vectorscope (Rec.709 chroma and 75% targets), or None. Deselecting the active panel retains the scope preference for when Edit, HDR or Curves is reopened. A single bounded sRGB sample of the selected preview’s SDR rendition (original, adjustments, or actual encoded file) is analyzed off-main and reused across scope selections. A serial utility worker also rasterizes every scope, including its histogram curves, axes and labels, off-main; the UI only displays completed bitmaps. Slider and resize requests are coalesced to one latest pending job, and the previous plot stays visible until its replacement is ready, without a loading message. Holding Space or Eye compares the original. The scope preference persists across photos and launches. The toolbar, sidebar, crop controls, footer and carousel have opaque near-black charcoal backgrounds. Outer panels and carousel containers have square corners; inner adjustment and scope cards retain rounded corners. The sidebar resize divider is 3 points wide with a 2-point adjoining viewer margin; unselected thumbnails have subtly lighter gray containers. The live viewer remains black, clips zoomed images, and does not show a hover tooltip. For adjustment sliders, hover over the small question-mark button beside each title for its technical explanation, or click it to open a help popover. The sliders, labels and value fields themselves do not show hover tooltips. A dot beside HDR indicates HDR output is enabled; Curves and Edit also
   indicate modified curves and at least one non-default Edit adjustment,
   respectively. The Edit dot reflects current values even after loading or
   saving a preset; it clears only when all Edit values are at default.
   Curve marks persist across restarts and reset when loading/saving a preset or resetting settings. The grayscale chrome does not alter
   preview pixels; RGB graphs use neutral solid/dashed/dotted lines.
3. The luminance graph starts with two enlarged, editable endpoint dots. Click a dot to select it or click empty graph space to add a point. Drag the selected point or its spline handles to shape the curve. Spline handles show by default. Delete removes a selected luminance point and resets a selected RGB coefficient to its baseline value. Older saved curves retain their shape until edited.
4. A dedicated user-initiated native preview queue caches RAW development at up to
   1440 pixels and reuses styled pixels for encoder-only changes. The live viewer receives uncompressed adjusted SDR or extended-linear HDR pixels immediately, using the same native styling and HDR gain calculation as export. Scopes use the uncompressed SDR rendition while adjustments are active. A separate low-priority single-flight encoder waits for 180 ms of stable adjustments, then encodes and decodes the latest proxy using the actual JPEG or AVIF configuration. The encoded view shows genuine compression artifacts and HDR reconstruction; obsolete encodes/readbacks are discarded. The uncompressed Adjustments Preview remains available. Full-resolution exports still use the selected codec and all its settings. Applying a crop develops a fresh full-resolution RAW, samples the selected region at up to 1440 pixels, and caches that cropped sample for subsequent adjustments. Full export
   and preset compilation use independent lower-priority native engine instances
   and queues, so they do not block subsequent previews. Metal compute accelerates Lanczos resizing, tone and RGB curves, relative light, OKLab saturation/hue, detail filtering and HDR pixel generation. Shared reusable buffers avoid unnecessary CPU/GPU copies on Apple Silicon; CPU fallback preserves the same operations when Metal is unavailable (or `SSS_DISABLE_METAL=1` is set). HDR AVIF encodes the linear HDR rendition directly into AV1. The filmstrip uses low-priority on-demand direct thumbnail rendering and serializes original and edited thumbnail decoding; background filmstrip renders yield to batch exports and scrolling. Switching photos during export does not change the exported source. Selecting a photo immediately displays its best available cached image, including a magnified carousel thumbnail, even while a prior RAW is still developing; if no image is resident, a separate single-flight lightweight worker extracts the embedded preview. The full original upgrades the interim image as soon as available, and the completed adjusted preview replaces it without stale-photo flashes or resetting normalized zoom/pan. Preference writes
   coalesce on a utility queue; unchanged preview images are not reassigned
   to AppKit on each slider update. Slider changes start a render immediately when the foreground worker is idle, including during native slider tracking. While it renders, only the newest requested state is retained; completed intermediate frames update the viewer, and the next render starts immediately using the latest state. The exact final slider position is rendered without an idle delay. Stale results from a previous photo or an already-satisfied cached state are discarded. The red dot remains visible while rendering. Changing a RAW option redevelops the original.
   **Format** remembers independent JPEG and AVIF settings for resolution,
   quality, HDR mapping and encoding. JPEG offers SDR or Ultra HDR with an
   embedded gain map. AVIF offers 8-bit SDR, 10-bit SDR or 10-bit PQ HDR.
   The **HDR** switch turns HDR output on or off for the current format. Closing the panel keeps that choice.
   The Save pill's chevron opens save options.
   For SDR AVIF, choose AV1 speed and **Lossless** directly in the top toolbar.
   Lossless mode hides quality and chroma controls and uses full-resolution
   RGB at the selected bit depth. Lossy SDR
   supports 4:2:0, 4:2:2 and 4:4:4. LibRaw and AV1 share the CPU budget.
   JPEG supports optimized Huffman tables and progressive scans. Ultra HDR
   offers Realtime and Best quality presets. Legacy HEIC selections map to
   the corresponding AVIF SDR or PQ HDR mode. Existing exports stay intact.
   The displayed proxy is now the actual selected encoded format at that
   quality, not a separate high-quality JPEG. For smaller export dimensions
   it shrinks to fit. Display HDR depends on the display and macOS. Hold H to temporarily display SDR; releasing H restores the prior HDR Display preference, without changing output settings or rendering again.
   **Photo info (ⓘ):** Inspect the active file without changing edits. When
   a saved export is linked, the panel starts on **Saved export**. Choose
   **Original** to inspect the source. Capture details and embedded Studio
   adjustments are expanded first. Open the other sections for file dates,
   dimensions, EXIF, GPS, IPTC, XMP, manufacturer fields exposed by ImageIO
   and the complete decoded Studio recipe. Binary fields show their sizes.
   Search by field name or value, or right-click a row to copy its value.
   Clearing the search restores the sections you had open for that file.
   In **Full Studio recipe**, color coefficients appear as a 13-row matrix
   with Red, Green and Blue columns. The row labels match **Curves → RGB**.
   Hover over a row label for its full name or a number for its exact value.
   **Copy matrix** copies the full-precision table with tab-separated columns.
   **Pipeline preset › tone curve** pairs `tone_in` with `tone_out` on a
   read-only graph. Input increases to the right and output increases upward.
   The dashed diagonal marks unchanged luminance. Hover to inspect the nearest
   saved input or use the arrows to step through every point. Hover over a
   number for its exact value. **Copy tone curve** copies all pairs as two
   full-precision, tab-separated columns. Search for either field name or a
   number to find the curve. Matching editor curves use the same display.
   **Studio edits** lists the SSS release, recipe format and processing engine
   recorded in the selected file. Older recipes show **Unknown** for missing
   versions. Opening an old photo leaves its metadata untouched.
   These are the settings recorded in the file. Unsaved adjustments appear
   here only after a new export. Metadata is read locally in the background
   while the panel is open.

   **Crop and straighten:** click Crop in Tools beside Resolution. **⌘-click Crop** to reset the crop, straighten angle and rotation for the selected photos without changing other edits. This also discards an open crop draft and exits crop mode. Positive straighten angles rotate clockwise, and Apply matches the crop preview. The right sidebar (including scopes) hides during cropping and immediately returns to its previous width and mode after Apply or Cancel, even before the new preview finishes rendering; if both panel and scope were hidden, it stays hidden. Drag a new rectangle, resize any edge or corner using larger handles, or move the crop; the current aspect ratio is locked by default; hold Shift while resizing to change it, and release Shift to lock the new ratio. The crop footer shows the native crop and fitted output dimensions as you drag. The AppKit canvas moves reusable Core Animation rectangles on each pointer event, keeping the photo cached without re-rasterizing paths. Isolated resolution readouts update at up to 15 Hz; the editor draft commits only on mouse-up. An already-rendered full-frame preview is reused when available, and queued background filmstrip renders pause while cropping. Return or keypad Enter applies the exact native crop, even during a drag (while editing a text field, Return commits the field). Choose Current, Original, or common landscape/portrait aspect ratios. Toggle the alignment grid and drag Straighten (±45°), or drag around the image center in the black outer margin to straighten directly, with the image following the pointer; the rotation cursor and dense grid appear while rotating. The pointer shows the resize direction when hovering or dragging a crop handle. Crop handles take priority near the edges, and dragging in the shaded image still draws a new crop. Use the 90° buttons for photo quarter turns. Click **Swap Orientation** at the top right of the crop controls to rotate the crop frame between portrait and landscape while keeping the photo upright. Straightening automatically avoids empty corners and reduces the effective native resolution rather than upscaling. Apply, Return/Enter, or click Crop again commits the edit; Cancel/Escape discards the draft, and Reset restores the entire original frame. The editor uses a full-frame edited proxy, with the original available while holding Space or Eye. Cropping changes the actual output geometry for JPEG and AVIF, including HDR gain maps, is undoable and saved in the per-photo settings and portable sidecar/CLI preset. The original source photo is never modified. Save is enabled again after Apply or Cancel.
5. The live preview footer is a three-way selector: the original filename, format and bytes on the left; **Adjustments Preview** in the center; the actual encoded JPEG/AVIF preview (format and bytes) on the right. The active view is highlighted as a pill. Click Original to latch comparison, or hold Space/Eye momentarily and release to return to the current view. Editing immediately switches to the uncompressed adjustments preview; when the matching encoded proxy is ready, it automatically returns to the last explicitly selected Adjustments or File mode (default File; remembered across launches). An unavailable or stale encode never masquerades as the chosen output format; encoding-estimate errors leave the size unavailable without an intrusive footer message. The native viewer resolves the current selected raster directly, so late SwiftUI updates cannot replace it with a previous mode. File preview decodes the real compressed 1440px-or-smaller proxy, not the full-resolution export. Right-click the output selector to open the last export folder. HDR Display uses the flat non-animated switch in the top toolbar immediately before the mode selector. Choose resolution
   0.7K (720 px on the long edge), 1K (960 px), 2K, 4K, 8K or Native,
   or manually edit width/height (Custom fit box, no upscale,
   aspect preserved, even dimensions). Output size estimates scale the
   selected encoded proxy's bytes by pixel area; exact bytes replace the
   estimate following an export with matching settings.
   While previewing or exporting, the red status dot is the only rendering indicator in the footer. The ≈ size marker indicates estimated bytes before export; exact matching export sizes remain available. Development, preview, encoding and export durations are not displayed in the UI.
6. **Save** or **⌘S** opens a native destination-folder picker on the
   first save of the app session. On successful publication, the floating notice says “Saved to …” (or the number of photos and destination folder for a batch). Subsequent saves reuse that folder;
   if all photos are selected with ⌘A, ⌘S exports every selected photo
   using its own edits or the latest active edits for unopened photos. Batch
   exports (including the CLI) run concurrently, with up to four workers
   bounded by CPU count and physical memory; an 8-core, 16 GiB Mac runs up to
   two exports at a time. Each worker receives a share of the background CPU
   budget, reserving headroom for live editing. Paired file publication is serialized.
   **⌘⇧S** (Save As) chooses a folder again and saves the selected photos.
   The Save dropdown includes **Set Save Path** (choose the session destination without writing anything), **Save All** (every carousel photo), **Save all except rejected (X)** (picked and unmarked photos), **Save All (P)icked ♥** (heart-marked photos), and **Save As**. The batch options use the current carousel and leave your selection unchanged. They are also available in the File menu. Save
   writes the image directly into the selected folder and its settings into
   a shared hidden `.sss/` subfolder, created automatically: for a source
   `IMG_1234.CR3`, the selected image is `IMG_1234.jpg` or `IMG_1234.avif`,
   and `.sss/IMG_1234.jpg.sss.json` (or `.sss/IMG_1234.avif.sss.json`) contains the complete editor settings
   (including both output configurations), portable rendering preset and
   export receipt. The full RAW is developed independently at the selected
   output resolution; actual dimensions, decoding and capture metadata are
   verified by the benchmark. Exports preserve readable capture EXIF and
   descriptive TIFF metadata including camera/lens identification and serials,
   original/digitized timestamps (and offsets/subseconds when available), exposure,
   ISO, focal length, aperture/shutter, metering, flash, white balance, capture
   settings, author/copyright/caption, comments and GPS. The Mac app and CLI
   read standard EXIF tags in RAW, JPEG and AVIF sources, including precise
   fractions, time zone offsets and environmental data such as camera elevation angle.
   They rebuild descriptive XMP from available fields such as rating, label,
   keywords, title, location, credits and usage rights. Explicit XMP creators
   and rights take precedence over TIFF values in the rebuilt XMP, including
   when the source wraps the XML in an XMP packet. Ultra HDR JPEG keeps
   these in the same primary packet as its new gain map description.
   Each newly encoded JPEG or AVIF carries its own Studio XMP fields
   (`https://carlosguerrero.com/ns/sss/1.0/`). `sss:SourceFile` and
   `sss:SourceSHA256` identify the original. `sss:Recipe` stores
   `v1:<uncompressed byte count>:<base64 of zlib-compressed UTF-8 JSON>`.
   The JSON includes the source name and size, editor snapshot when available,
   effective pipeline preset, output format and dimensions, and any virtual
   copy identity or automatic exposure measurement. Studio replaces previous
   Studio recipes on re-encoding. The local sidecar retains the absolute path,
   final filename, file size and timings. Byte-for-byte HDR passthrough keeps
   the original metadata unchanged and records the new recipe only in the sidecar.
   The embedded recipe, export sidecar and newly saved folder defaults use
   three separate version fields. `sss_version` identifies the release that
   wrote the settings. `photo_lab_sidecar_version` (currently 1) identifies
   the JSON format. `processing_engine_version` (currently 1) identifies the
   rendering behavior. The XMP `v1` prefix describes the compression wrapper.
   Studio accepts compatible settings from other releases and keeps reading
   older settings without engine information. It refuses to apply unsupported
   recipe or engine versions. A future breaking change needs an explicit
   migration or a compatible rendering path before raising either version.
   The native app and CLI also write a readable summary of the applied
   settings to EXIF User Comment on new JPEG and AVIF encodes. In Preview,
   press **⌘I**, choose the **ⓘ** tab and expand **Exif**. Re-export replaces
   the previous Studio summary and retains the original camera note after it.
   The summary uses the source basename with no folder path. It fits within 255
   characters for Preview. Longer filenames are shortened and optional fields
   such as crop, detail and archive date are included as space permits.
   Values are rounded to two decimal places. Studio omits the summary if
   adding it would exceed the 60 KiB EXIF budget.
   If descriptive XMP and settings together exceed the 60 KiB JPEG packet
   budget, Studio prioritizes the settings. Review filename, edits, location
   and serial numbers before sharing. EXIF output dimensions
   and orientation describe the actual resized/cropped/rotated result. Camera
   maker notes, original thumbnails, source geometry, RAW-specific offsets,
   old color profiles and arbitrary source XMP are not copied into a newly
   encoded derivative; it uses its own color profile and HDR metadata.
   ImageIO-readable descriptive IPTC fields are mapped to their TIFF equivalents
   when needed. The original file remains intact. Intermediate files are private temporary
   files. The first save of each RAW/format in a folder uses a new pair;
   if either destination file already exists, both new names receive the same
   timestamp (and a counter for duplicate timestamps), such as
   `IMG_1234-20261208-123456.jpg` and `.sss/IMG_1234-20261208-123456.jpg.sss.json`.
   JPEG and AVIF may share a basename because their sidecars include the extension. Legacy stem-only files are left untouched.
   Subsequent saves replace only the exact pair created in this session,
   updating the photo and its sidecar together. Prior unrelated files and
   the original source photo are never overwritten. A folder-picker export opens
   Finder and Preview; subsequent saves stay in Storage Saver Studio.

### Locate an original in a dated backup

Drop an export onto Studio. If the original has moved, Studio checks folders
pinned in the sidebar for in-place editing. In **Locate Original Photo** you
can also select the original, an archive root, a year folder, or the matching
day folder. For example, a RAF captured on December 16, 2026 could be in
`261216_RAF/` or `2026/261216_RAF_X100VI/`. These are the layouts used by
`organize-backups`. The lookup reads directory listings only at those levels
and never reorganizes your files. It checks the filename, including collision
suffixes such as `__2`, then verifies size and SHA-256. If several copies
match, choose a specific file.

Newly encoded images and their local sidecars record the source file's
filesystem creation and modification times when available. The XMP fields
`sss:SourceCreatedAt` and `sss:SourceModifiedAt` use UTC with milliseconds.
`sss:SourceArchiveDate` records the folder date as `YYYY-MM-DD`, and
`sss:SourceArchiveDateBasis` identifies the date field used. Studio takes
the first valid available capture date from DateTimeOriginal, CreationDate,
CreateDate (including EXIF DateTimeDigitized), MediaCreateDate or TrackCreateDate.
It keeps the camera's calendar day across time zones. Without a capture date
it records the modification day in the exporting Mac's local time zone.
Copying a file can change filesystem timestamps, so Studio verifies its
contents even when the date matches. Older exports without these fields
continue to use the existing path and filename lookup.

### Reuse exported settings

Open the photo you want to edit. Choose **File → Load Settings…** and
select a Studio JPEG, AVIF or `.sss.json` sidecar. You can also drop a sidecar
onto the viewer. Dropping an exported image instead reopens its original. Existing full-filename and stem-only .photolab.json sidecars (hidden or adjacent) remain readable and are not moved automatically. The complete editor state is restored without
changing the original RAW. Legacy `.photolab` folders and their
`settings.json` files can also be loaded using this command. Existing
profiles under `~/Library/Application Support/SS Photo Lab/Saved Settings/`
are retained for compatibility, including the built-in presets.

The CLI can apply an exported image’s embedded recipe, a sidecar or a
portable pipeline preset. For example, reuse the edits from a JPEG on a RAW file.

```sh
"$HOME/Applications/Storage Saver Studio.app/Contents/MacOS/storage-saver-studio-cli" \
  --preset "/path/to/IMG_1234.jpg" --source "/path/to/photo.CR3" \
  --out "/path/to/new-output-folder"
```

The CLI accepts multiple distinct source filenames; its legacy output
layout contains per-photo subfolders. The destination must not exist.
No saved preset is automatically assigned to SS-PHOTO production.

## Static carousel diagnostic

Use **Diagnostics → Static Carousel Test…** (⌘⌥⇧T) for a temporary, independent AppKit scrolling window. It freezes the current carousel's image order, thumbnail height, cells and visible edited rasters (up to 128 photos centered on the active entry); missing cached thumbnails are generated directly at miniature resolution before the test opens. All cells mount once; no SwiftUI view, model callback, hover comparison, selection, virtualization, encoding, timer or prefetch runs as the static window scrolls. Queued editor thumbnail work pauses while the diagnostic window is focused and resumes when it loses focus or closes. The normal carousel, selection, edits and export targets remain unchanged. Compare both windows to distinguish the baseline AppKit/image drawing workload from live carousel bookkeeping; the diagnostic shares the application's main thread and GPU.

### Folder-level defaults

Choose **File → Save Folder Defaults…** to save the selected photo’s settings
in its source folder’s `.sss/default.sss.json`. New RAW/JPEG imports from that
same folder start with those settings, including individual adjustment switches,
curves and output preferences. A JPEG's HDR/SDR mode remains source-aware.
Existing edits and specific exported-photo sidecars win over folder defaults.
The file can be a full editor snapshot, compact copied settings, or a full SSS
sidecar; the app writes both editor settings and a portable compiled recipe.
No source files or earlier sidecars are modified. The macOS CLI also reads the
default per source when `--preset` is omitted; an explicit preset wins.

A batch-generated output folder can contain a single immutable
`.sss/default.sss.json` with `sss_folder_defaults_version: 1`,
`original_folder` (the absolute Default Origin directory), and
`pipeline_preset` (the shared compiled recipe). Open or drop `AAA.jpg`
to find a unique compatible `AAA.*` directly in that origin directory,
case-insensitively. A RAW recipe selects RAWs rather than paired JPEGs.
Missing or ambiguous matches are explicit errors; no recursive search.
The existing output becomes the comparison reference and creative auto
exposure is measured again from the original using the shared recipe.
No per-image entry or update to the default is required. Specific sidecars
still take precedence, and legacy folder defaults with an explicit
`originals` mapping remain readable. The CLI accepts the same recipe via
`--preset`; native and Light engines can differ in pixels or metadata.

## Advanced pipeline controls

The **Edit** panel exposes distinct processing stages; values are not Luminar's proprietary internal settings. The baseline curve and RGB coefficients remain available in **Curves**. Hover anywhere inside an adjustment slider row (including the label and surrounding padding) for a pointing-hand cursor and concise technical explanation, including the HDR, color ranges, RAW development and curve controls. Crop straightening and auxiliary-map sliders also explain their effects. The obsolete Export test card is removed.

- **Baseline:** Learned Manual Look starts with 56 input/output luminance
  knots and 39 RGB coefficients. Default (Reset All) is the identity curve
  and zero RGB coefficients. **Curves → Luminance** shows editable endpoints and added points above the underlying preset samples. Up/Down nudges the selected point, with Shift for coarser steps. The Spline handles switch shows or hides the selected point’s Bézier handles. Drag each handle horizontally between adjacent points and vertically across the graph to shape its segment. The initial endpoint handles align with the starting curve. Reset All restores the active preset and its endpoint dots. The graph, preview, export and saved recipe share the same sampled curve.
  RGB uses the 13 fixed regression features for each channel.
  Curves’ top-right Reset All restores the active baseline’s luminance curve and RGB matrix independently of Edit and HDR.
  Linear (default)/Shadow Detail scales and RGB channel/range filters remain.
  Input knots must increase and stay 0–1, output values 0–1, coefficients
  within ±10. The old tone/RGB strength and residual-limit sliders are no longer in Edit; existing presets retain these values for compatible rendering. Use Reset All in Curves to restore the original curve/matrix.
- **RAW development:** camera/auto/daylight WB, demosaic method, highlight
  recovery, FBDD noise reduction, wavelet threshold, median passes,
  exposure/preserve highlights, maximum adjustment threshold, automatic
  brightness, and red/blue chromatic aberration scaling. RAW settings
  re-develop the original, so allow several seconds. The white balance, demosaic, highlight recovery and FBDD selectors share a single compact unlabeled row; hover to identify each control and read its explanation. Some algorithms depend
  on the installed LibRaw build and may report unsupported options. See the [LibRaw processing parameters](https://www.libraw.org/docs/API-datastruct-eng.html) for technical detail.
- **Color ranges:** 12 OKLab hue sectors with interpolated saturation,
  luminance and rotation; **Detail:** sharpening and smoothing, defaults off.
- **HDR:** brightness strength, headroom cap, RAW scene scale, highlight
  threshold and transition, alongside gain-map controls in the HDR settings group. **Reset All** in the HDR panel restores the HDR mapping/gain-map defaults, independently for each selected photo’s current output family; it leaves creative edits, curves, crop, resolution, primary codec quality, HDR enabled state and output variant unchanged. The other format family’s favorite is preserved. Undo restores the previous HDR settings.
- **Output encoding** remembers quality, size and codec settings for each family.
  JPEG gain-map controls apply only to Ultra HDR. PQ AVIF encodes the
  edited HDR pixels directly with 203-nit diffuse white and BT.709 primaries.

Internal numerical/color-space invariants (linear 16-bit sRGB RAW pipeline,
linear half-float HDR, standard sRGB color transforms, metadata preservation,
aspect ratio and decode checks) remain fixed. This is not a UI for every
third-party library flag. The app is independent of production SS-PHOTO.

## Verification

The native suite checks JPEG SDR, Ultra HDR JPEG, AVIF SDR and PQ HDR AVIF
proxies, reconstructed highlights, metadata, dimensions and export pairs.
Historical results for retired encoders are in the benchmark record.

Run the native codec, adjustment, export-pair and UI state checks with `./test.sh` from the repository root.
The windowed tests exercise Photo Info while scrolled down, repeatedly
opening and closing File and EXIF and checking the layout after search
and a long Studio recipe.

Slider numeric fields accept typed values in their displayed units; Return or leaving the field applies the value. Readouts display at most two decimal places without reducing the stored adjustment precision. Enter a value beyond a slider’s usual range to extend both endpoints to the entered value and its opposite, wherever the native value domain permits. Existing endpoints never shrink. The extended range remains available for mouse, scroll and keyboard adjustment, including after changing photos or relaunching the app. Each slider’s reset arrow restores its default value and original range independently. Actual native processing and codec constraints still apply; invalid entries show a notice instead of being silently clamped. Left/right adjusts the selected slider by ten displayed increments, Shift+left/right by one (0.01 for fractional units). The Curves segment opens the curve and RGB editor.

### CLI concurrency benchmark

The command-line exporter accepts optional `--jobs 1–4` and `--threads N` flags for controlled concurrency tests. Without flags the existing RAM/CPU-adaptive worker budget is unchanged. With both flags, effective jobs × threads must fit available CPU cores. The UI remains on its existing automatic budget. On two 8-core/16 GiB Apple Silicon Macs, eight identical RAWs rendered faster at two jobs × three CPU threads than at three × two or four × two; all JPEGs were byte-identical and four jobs used approximately 3.8 GiB peak footprint.

### Developed preview sample cache

The foreground worker keeps up to four recent developed preview samples
within a 96 MiB pixel budget, including calibrated source HDR pixels. Returning
to a photo or an equivalent virtual copy reuses the matching source, effective
RAW settings, crop and preview size. A source size or modification-date change
invalidates the sample; styling and compression retain independent settings.
Full-resolution exports remain independently developed. Reproduce worker
timings with `./scripts/benchmark-preview.sh [SOURCE_A SOURCE_B]` from the
repository root; see the [optimization benchmarks](../docs/PHOTO_BENCHMARK_2023.md#optimization-milestones-2026-12-11).

Background edited RAW thumbnails can use reduced sensor development when
the photo has neutral RAW options, no crop and compatible Bayer geometry.
The miniature retains the same framing and creative styling; other cases
use exact full RAW development. This optimization is display-only and
does not affect the foreground preview, original comparison or exports.

Encoding-only adjustments reuse the current fitted display pixels. The
encoded File preview still reflects the selected codec and quality after
compression; changing HDR mapping updates the HDR display independently
of the SDR base.

Neutral RAW comparison reuses matching development samples without changing
the active RAW edit. JPEG source metadata and gain-map calibration are
reused within preview loads and exports without altering color or metadata.

Large filmstrips use indexed photo and source lookup for bulk imports and
viewport demand. Undo restores removed photos relative to surviving neighbors
in one pass, preserving independently inserted virtual copies and edits.

During an export, the Save button shows a spinner until all files finish. A notice at the top of the live view confirms completion or reports any failed saves.
The destination folder opens in Finder when saving finishes, including repeat saves to the session folder.
The Save spinner includes a processed/total image count. Failed images count as processed and are reported in the completion notice.

After editing pauses, the footer replaces its preview estimate with the size
measured by the full export encoder, including capture metadata. Measurement
runs in the background without saving a file. The ≈ marker stays visible until
measurement completes. Changing photos or settings discards stale results.
Full-resolution measurement can take longer for RAW and HDR files.

Save All and filtered batch saves are available while browsing the grid. The grid shows white hearts for picks and X marks for rejections. Carousel photos with a successful export show a white diskette at the top right.
