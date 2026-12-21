# FujiCull

Native macOS 14+ photo culling, Final Photo Library browser, and SD-card importing application built in Swift and SwiftUI (Swift Package Manager, zero third-party dependencies) for comparing and sorting Fujifilm RAW+JPEG pairs prior to editing in Lightroom Classic.

## Key Features (V3.5)

- **File Safety & Undo (V3.5)**:
  - **Undo Last Execute (`⌥⌘Z`)**: brings files back from the macOS Trash and `FINAL/`, restores folder names and re-stages the flags. Available from the results screen and the File menu until the next run, including after quitting.
  - Execute never trashes the last remaining copy of a shot, keeps flags on shots outside the current run, and moves Lightroom `.xmp` sidecars together with their RAW. Unreadable `.cull_state.json` files are set aside instead of overwritten.
  - Import copies to a hidden temporary file, checks it against the card (SHA-256), then renames it into place, so a pulled card or full disk never leaves a half-written photo. RAW and JPEG always end up with the same number, and photos locked in camera arrive unlocked.
  - The importer remembers what it has already copied: earlier shots are badged **Imported** and left unselected. It opens the card automatically when there is only one, warns when space is short, and can stop part-way or eject the card when done.
  - Folder rename and merge either finish completely or put everything back.

- **High-Throughput Performance & Stability (V3.4)**:
  - **Decode & Disk Cache Pipeline**: Process-wide shared bounded RAW decode pool (`BoundedDecodePool.shared`), waiter ref-counting for shared in-flight decodes (cancelling a prefetch or duplicate waiter never aborts an active viewer decode), asynchronous low-priority proxy disk-cache writes off the foreground display path, direction- & viewer-mode-aware prefetching (`.jpegOnly` skips RAW decode/prefetch; `.rawOnly` skips JPEG decode/prefetch), cached `FileFingerprint` reuse, and faster smart JPEG compression (`0.82` initial probe + `autoreleasepool` scoping + `FileHandle` leak fix).
  - **Zero-Allocation EXIF Dates & Low-Syscall Scanners**: Pure-Swift zero-allocation EXIF date parser, fast date-only `parseCaptureDateFast` probing across SD card, Final Library, and Rename/Merge scanners, lightweight `parseBurstProbe` background burst scanning isolated from the full metadata inspector cache, elimination of redundant RAW re-opens on non-burst paired shots, and reduced `realpath()` syscalls with `autoreleasepool` chunking.
  - **Memoized ViewModel Caches & Off-Main Loading**: Single-pass O(N) derived caches across `CullingViewModel`, `FinalLibraryViewModel`, and `SDCardImportViewModel`, non-blocking async startup workspace & sheet loading, 120ms debounced zoom 1:1 full-res upgrades (instant on `Z`), `FinalLibraryViewModel` custom date range preservation on refresh + `resetFilters()`, and generation-keyed thumbnail invalidation (`cacheGeneration`).
  - **Viewport & UI Polish**: `PhotoViewportNSView` state-equality short-circuiting and fast-path cursor tracking, balanced `NSCursor` push/pop lifecycle across split & importer handles, off-main `SettingsSheet` cache stats calculation, and accurate per-folder `Keep RAW Only` counts alongside `Keep Both` in **Review & Execute**.

- **Rock-Solid Bounded RAW Decoding & Isolated Review & Execute**:
  - Dedicated bounded GCD decode worker pool (capped at 2 concurrent RAW decodes with isolated per-worker Metal `CIContext` instances, strict `autoreleasepool` scoping, immediate task cancellation, and 12-second per-image timeout with embedded-preview fallback and Retry Decode button).
  - Triggering **Review & Execute** immediately pauses and cancels all background RAW decodes, prefetches, thumbnails, and preview builds, executing file operations on a dedicated background file-ops queue while `.cull_state.json` writes atomically.
- **Post-Import Shoot Folder Rename & Merge**:
  - Right-click context menu (`Rename / Edit Description…`) and hover-revealed edit button on every Editing sidebar folder row, plus multi-select (`⌘`-click) **Merge Selected Folders…** across `EDITING/`, `EDITING/jpegs/`, `FINAL/` (including `misc/`), matched filenames, and remapped `.cull_state.json` manifests.
- **Compact Multi-Day Date Ranges & Overlapping Date Import Merge**:
  - Shared compact date-range formatting & parsing everywhere (`2026-10-01`, `2026-10-07 to 08`, `2026-11-29 to 12-01`, `2026-12-30 to 2027-01-02`).
  - Automatic **Overlapping Dates Detected** confirmation sheet on SD card import (defaulting to **Merge into existing folder**, extending compact date ranges across `EDITING/`, `EDITING/jpegs/`, and `FINAL/`, skipping exact duplicates, and continuing chronological numbering from `max + 1`).
- **Full Workspace & Library Resync (`⌘R`), Focus Fixes & Filtered Auto-Advance**:
  - `⌘R` (and toolbar Refresh button) rescans `EDITING/`, `EDITING/jpegs/`, and `FINAL/` off the main thread, prunes stale `.cull_state.json` keys, and selectively invalidates only changed cache entries (or refreshes mounted SD cards when the Importer window is focused).
  - Persistent group UUIDs keep Importer description fields rock-solid; Editing sidebar search drops focus cleanly on `Return`, `Esc`, `×`, or clicking outside without closing the sidebar; filtered Auto-Advance operates strictly on `filteredPairs` without skipping or stalling.
- **Fluid Custom Calendar & Plain Backspace-Editable Date Inputs**:
  - Replaces native macOS `DatePicker`s in Library & Importer with a shared spacious custom calendar (quick month/year navigation, animated month transitions, photo-day dots, continuous range band) and plain Backspace-editable `DD/MM/YYYY` / `D/M/YYYY` / `YYYY-MM-DD` fields.
- **Unified `EDITING/` Root Workspace & Multi-Folder Culling**:
  - Automatically loads your entire configured `EDITING/` root on launch (excluding `EDITING/jpegs/`), pairing RAWs with `EDITING/jpegs/<relativePath>/` (and legacy JPEGs) using natural Finder sorting (`localizedStandardCompare`).
  - **Collapsible Shoot Folder Sidebar** with **All Editing Folders** at the top, exact RAW & JPEG counts per shoot, pastel sage green tint for 0-JPEG shoots, and click / `⌘`-click multi-folder selection.
  - Lightweight **`All | JPEGs`** browse filter in Editing mode to view only shots with companion JPEGs, grouped by shoot folder headers in Gallery View.
  - Per-folder `.cull_state.json` persistence and multi-folder **Review & Execute** mirroring every photo to its own `FINAL/<relativePath>/`, `FINAL/<relativePath>/misc/`, or `EDITING/jpegs/<relativePath>/`.
- **Full Library Zoom/Pan & 50% Fit Zoom Everywhere**:
  - Zoom out smoothly down to **50% of Fit (`0.5× Fit`)** across all Cull (Single, Split, Wipe) and Final Library viewers via `-`, toolbar controls, or trackpad pinch-out, automatically re-centering pan at `<= 1.0× Fit`.
  - Full zoom/pan (`+`/`-`/`Z`, pinch, scroll-wheel zoom, clamped click-drag pan) and lazy 1:1 full-resolution decoding inside the **Final Photo Library** lightbox.
- **Centered Vertical Date Roller & Debounced Importer Grid (`⌘I`)**:
  - Mathematically centered 3-row (`132pt` / `44pt` per row) vertical Date Roller with `▶ ... ◀` framing for both scrolling and ▲/▼ stepping, plus 200ms debounced grid settlement that cancels in-flight thumbnail decodes on date changes.

- **Strict Image-Only Import Allowlist**: Both SD card scanning and file copying enforce a strict case-insensitive image allowlist (`raf`, `cr2`, `cr3`, `arw`, `nef`, `dng`, `jpg`, `jpeg`) so `.MOV`, `.MP4`, `.M4V`, `.AVI`, `.MTS`, `.THM`, `.XMP`, and all other non-image files are never displayed, paired, or copied.
- **Visible `EDITING/jpegs/` Mirrored Architecture**:
  - Importing copies RAW files into `EDITING/<shoot>/` and companion JPEGs into `EDITING/jpegs/<shoot>/` (keeping every Lightroom shoot folder RAW-only while remaining easy to browse in Finder, and creating empty anchor folders for JPEG-only shoots).
  - `EDITING/jpegs/` is excluded from the in-app folder picker, which displays exact **RAW** and **JPEG** counts per shoot and highlights folders with **0 JPEGs** remaining in a subtle pastel sage green.
  - **Keep Both (`3`)** performs zero file moves for already-mirrored JPEGs (and moves legacy in-place JPEGs into `EDITING/jpegs/<relativePath>/`), persisting confirmed Keep Both decisions in `.cull_state.json`. Empty mirrored directories inside `EDITING/jpegs/` (and empty intermediate parents) are pruned automatically after execution.
- **Chronological Auto-Renaming on Import & Natural Sort**:
  - Sorts each group chronologically by EXIF capture timestamp and assigns identical sequence numbers to RAW+JPEG pairs (`1 - 2026-12-10.RAF` + `1 - 2026-12-10.JPG`), continuing seamlessly from `max + 1` when appending to existing folders.
  - Configurable in **Settings (`⌘,`)**: `Number First` (default), `Folder Name First`, or `Keep Original Filename`, plus optional **Zero-Pad Numbers** toggle and live preview. Natural Finder sorting (`localizedStandardCompare`) is used everywhere.
- **Overhauled Resizable Importer Window (`⌘I`)**:
  - Opens in a freely resizable native macOS window with persisted dimensions, dynamic thumbnail-size slider, full-brightness un-dimmed unselected thumbnails, and global **Clear Selected**.
  - Two-mode date selector: vertical-scrolling **Date Roller** (`▶ [ Date ] ◀` spring pop-out + click-to-expand month calendar with photo dots) and single-calendar **Date Range** picker with continuous connecting range bands.
- **Clean Wipe Slider, Library Filmstrip (`B`) & Two-Tier Full-Screen (`F` / `⇧F`)**:
  - Minimalist thin wipe divider line with no obstructing center pill handle (generous 20pt invisible drag hitbox).
  - Collapsible bottom filmstrip in **both** Cull and Final Photo Library views (`B`).
  - **Maximize Viewer in App (`F`)** hides top toolbar, metadata inspector, and filmstrip with a hover-revealed exit button; **Full Screen on Mac (`⇧F` or `⌃⌘F`)** enters native macOS full-screen edge-to-edge and restores chrome cleanly on `Esc`.
- **Light & Dark Mode, Pass Counter (`1P`, `2P`, …), Empty Folder Cleanup, Burst Grouping & Final Photo Library (`⌘L`)**: Full two-stage 100MP progressive decoding, native `CIRAWFilter` lens corrections (`L`), pure-Swift Fujifilm Recipe MakerNote inspector (`I`), six staged flags (`1`–`6`), and chronological Final Photo Library browsing.

## Build & Run

```bash
swift build -c release
swift run -c release
```

### Test

```bash
./scripts/test.sh
```

Works with only the Command Line Tools installed; accepts `swift test` options such as `--filter`. The tests leave a few tiny dummy files in the macOS Trash.

### Install as a Regular macOS App (`/Applications/FujiCull.app`)

```bash
./scripts/build_app.sh --install
```

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `F` | **Maximize Viewer in App** (hides toolbar, inspector & filmstrip in Cull & Library) |
| `⇧F` / `⌃⌘F` | **Full Screen on Mac** (native macOS edge-to-edge full screen in Cull & Library) |
| `Esc` | Exit Search Focus / Full Screen / Maximize View, or close Library Lightbox |
| `⌘R` | **Refresh / Resync** `EDITING/`, `EDITING/jpegs/`, and `FINAL/` (or refresh SD cards when Importer is focused) |
| `B` | Toggle **Bottom Filmstrip** (Cull & Library views) |
| `⌘L` | Switch between **Culling Workspace** & **Final Photo Library** |
| `←` / `→` | Previous / Next shot (`↑`/`↓` in Gallery View, `←`/`→` in Library Lightbox) |
| `1` | Stage **Keep RAW Only** (trash JPEG from `EDITING/jpegs/`) |
| `2` | Stage **Keep JPEG Final** (`FINAL/<relativePath>/`) |
| `3` | Stage **Keep Both** (keep RAW + mirrored `EDITING/jpegs/<relativePath>/`) |
| `4` | Stage **Discard Shot** (macOS Trash) |
| `5` | Stage **Keep JPEG Misc** (`FINAL/<relativePath>/misc/`, smart compression) |
| `6` | Stage **Keep RAW Misc** (convert RAW → JPEG in `FINAL/<relativePath>/misc/`) |
| `0` / `Delete` | Clear staged / confirmed flag (Unreviewed) |
| `⌘Z` / `⇧⌘Z` | Undo / Redo last flag change |
| `⌥⌘Z` | **Undo Last Execute** (restore files, folder names & flags) |
| `G` | Toggle Full-Window **Gallery View** |
| `Enter` | Open selected Gallery photo in detailed viewer |
| `Q` / `W` / `E` / `R` | RAW Only / JPEG Only / Split View / Continuous Wipe |
| `V` | Cycle viewer modes |
| `T` | Toggle Side-by-Side (Horizontal) / Top-Bottom (Vertical) split |
| `M` | Toggle Mirror / Sync Zoom & Pan |
| `L` | Toggle Native RAW Lens Corrections |
| `I` | Toggle EXIF & Fujifilm Recipe Metadata Inspector |
| `Z` / Double-Click | Toggle Fit-to-View ↔ 100% (1:1 pixel zoom) |
| `+` / `-` | Zoom in / out |
| Pinch / `⌥`+Scroll | Smooth zoom toward pointer |
| Click-Drag / Scroll | Pan while zoomed in |
| `⌘I` | Open resizable **SD Card / Folder Importer** window |
| `⌘O` / `⇧⌘F` / `⌘,` | Open shoot folder / Configure roots / Settings & Preferences |
| `?` | Toggle keyboard shortcuts overlay |
