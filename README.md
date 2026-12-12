# FujiCull

Native macOS 14+ photo culling, Final Photo Library browser, and SD-card importing application built in Swift and SwiftUI (Swift Package Manager, zero third-party dependencies) for comparing and sorting Fujifilm RAW+JPEG pairs prior to editing in Lightroom Classic.

## Key Features (V3)

- **Light & Dark Mode + Comprehensive Settings (`⌘,`)**: Switch between neutral greyscale **Dark**, **Light**, and **System** appearances, adjust canvas brightness (`#000000`–`#FFFFFF`), and customize folder pass automation, empty-folder cleanup, default launch view/split orientation, burst zoom persistence, HUD toasts, Misc export file-size ceiling, SD card importer scroll span & day cutoff, and preview disk cache cap.
- **Culling Pass Counter (`1P`, `2P`, …) & Empty Folder Auto-Cleanup**:
  - Automatically appends or increments a pass tag on editing folders after each batch review (`10-12-26` → `10-12-26 1P` → `10-12-26 2P`), toggleable in Settings. Mirrored exports to `FINAL/` automatically strip pass tags so subsequent passes merge cleanly into the same final folder.
  - When an editing folder no longer contains any supported images after execution, safely moves the empty folder to macOS Trash (toggleable in Settings; never touches your Editing Root).
- **Chronological Final Photo Library (`⌘L`)**: Browse everything inside your configured `FINAL/` root in a clean chronological gallery grouped by date, with **All / Final Only / Misc Only** filters, date-range presets & custom date pickers, filename/shoot search, newest/oldest sorting, thumbnail size slider, and a full zoomable Lightbox with EXIF & Fujifilm Recipe inspector.
- **Redesigned SD Card Importer (`⌘I`) with Scrollable Date-Range Selector**:
  - Auto-detects mounted `DCIM` volumes and recursively pairs RAW+JPEG photos while ignoring all video files.
  - Browse large SD cards without tedious day tags via three selector modes: **Scroll Ranges** (discrete horizontally scrollable cards representing customizable `1–30` day spans, e.g., 3-day chunks), **Single Date** (`DatePicker` + prev/next shot day), and **Date Range** (custom From/To `DatePicker`s).
  - Step 2 supports collapsible day groups, draggable horizontal group separators across rows, inline mid-row splitting, merging, custom folder descriptions, and safe **copy-only** imports with identical-file deduplication.
- **Two-Stage Progressive Decoding (100MP Ready) & Build Previews Cache**: Stage 1 decodes fast screen-sized proxies (~2560px) cached in RAM and `~/Library/Application Support/FujiCull/PreviewCache/`; Stage 2 lazily decodes full 1:1 resolution on zoom and cancels immediately on navigation.
- **Native RAW Lens Corrections (`L`) & Customizable Fujifilm Recipe Inspector (`I`)**: Pure Swift `CIRAWFilter` lens correction toggle + direct binary Fujifilm MakerNote parser (Film Simulation, Dynamic Range, Grain, Highlight/Shadow Tone, Color Chrome, Clarity, WB Shift, and standard EXIF)—every field individually toggleable.
- **Six Staged Culling Flags (`1`–`6`)**:
  - `1` **Keep RAW Only** (trash JPEG; keep RAW)
  - `2` **Keep JPEG Final** (move JPEG to `FINAL/<relativePath>/`; trash RAW)
  - `3` **Keep Both** (move JPEG to local `JPEG/`; keep RAW)
  - `4` **Discard Shot** (trash both RAW & JPEG)
  - `5` **Keep JPEG Misc** (move `<=` max MB untouched or binary-search smart-compress into `FINAL/<relativePath>/misc/` preserving EXIF/MakerNote/IPTC; trash RAW & compressed source JPEG)
  - `6` **Keep RAW Misc** (demosaic RAW via `CIRAWFilter` into a target-size JPEG in `FINAL/<relativePath>/misc/` preserving EXIF/MakerNote; trash original RAW & paired JPEG)
- **Burst Grouping, Burst-Aware Zoom Persistence & Gallery View (`G`)**: Groups consecutive bursts using Fujifilm MakerNote sequence tags + configurable timestamp fallback, preserving zoom/pan within bursts and supporting collapsible burst stacks in Gallery View.

## Build & Run

For full optimization (recommended for 40MP–100MP Fujifilm files):

```bash
swift build -c release
swift run -c release
```

### Install as a Regular macOS App (`/Applications/FujiCull.app`)

Build, ad-hoc code-sign, and install the standalone `FujiCull.app` bundle (with custom icon) directly into `/Applications`:

```bash
./scripts/build_app.sh --install
```

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘L` | Switch between **Culling Workspace** & **Final Photo Library** |
| `Esc` | Close Lightbox in Final Photo Library |
| `←` / `→` | Previous / Next shot (`↑`/`↓` in Gallery View, `←`/`→` in Library Lightbox) |
| `1` | Stage **Keep RAW Only** |
| `2` | Stage **Keep JPEG Final** (`FINAL/<relativePath>/`) |
| `3` | Stage **Keep Both** (local `JPEG/` + keep RAW) |
| `4` | Stage **Discard Shot** (macOS Trash) |
| `5` | Stage **Keep JPEG Misc** (`FINAL/<relativePath>/misc/`, smart compression) |
| `6` | Stage **Keep RAW Misc** (convert RAW → JPEG in `FINAL/<relativePath>/misc/`) |
| `0` / `Delete` | Clear staged flag (Unreviewed) |
| `⌘Z` / `⇧⌘Z` | Undo / Redo last flag change |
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
| `F` | Collapse / Expand bottom filmstrip |
| `⌘I` | Import from SD Card / Folder |
| `⌘O` / `⇧⌘F` / `⌘,` | Open shoot folder / Configure roots / Settings & Preferences |
| `?` | Toggle keyboard shortcuts overlay |
