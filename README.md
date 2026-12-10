# FujiCull

Native macOS 14+ photo culling and SD-card importing application built in Swift and SwiftUI (Swift Package Manager, zero third-party dependencies) for comparing and sorting Fujifilm RAW+JPEG pairs prior to editing in Lightroom Classic.

## Key Features (V2)

- **Two-Stage Progressive Decoding (100MP Ready)**: Stage 1 renders fast screen-sized proxies (~2560px via `CIRAWFilter.scaleFactor` and `CGImageSourceCreateThumbnailAtIndex`) with cost-limited `NSCache`s; Stage 2 lazily decodes full 1:1 resolution only when zooming past proxy resolution and cancels immediately on navigation.
- **Optional "Build Previews" Disk Cache**: Pre-render screen-sized RAW and JPEG proxies into `~/Library/Application Support/FujiCull/PreviewCache/` (keyed by path, modification date, and lens-correction state) with progress bar, cancel control, and cache cleanup in Settings.
- **Native RAW Lens Corrections (`L`)**: Toggle `CIRAWFilter.isLensCorrectionEnabled` on demand while inspecting RAWs, showing `"No embedded profile"` when `isLensCorrectionSupported` is false.
- **Customizable EXIF & Fujifilm Recipe Inspector (`I`)**: Pure Swift `ImageIO` + direct binary Fujifilm MakerNote parser (no external CLI tools) decoding Film Simulation (including Acros/Monochrome & Reala Ace), Dynamic Range, Grain Effect, Highlight/Shadow Tone, Color, Sharpness, High ISO NR, Color Chrome Effect & FX Blue, Clarity, White Balance + WB Shift, plus all standard EXIF tags—every field individually toggleable and persisted in `UserDefaults`.
- **Adjustable Canvas Background Darkness**: Smoothly adjust canvas background luminance behind images from `#000000` (pure black) to `#808080` (mid-grey) with presets and slider.
- **Five Staged Culling Flags (`1`–`5`) + Smart JPEG Misc Compression**:
  - `1` **Keep RAW Only** (trash JPEG; keep RAW)
  - `2` **Keep JPEG Final** (move JPEG to `FINAL/<relativePath>/`; trash RAW)
  - `3` **Keep Both** (move JPEG to local `JPEG/`; keep RAW)
  - `4` **Discard Shot** (trash both RAW & JPEG)
  - `5` **Keep JPEG Misc** (move `<= 4.0 MB` untouched or binary-search smart-compress `> 4.0 MB` into ~3–4 MB preserving all EXIF/MakerNote/IPTC metadata to `FINAL/<relativePath>/misc/`; trash RAW & compressed source JPEG after verification)
  - `6` **Keep RAW Misc** (demosaic RAW via `CIRAWFilter` into a 3–4 MB JPEG in `FINAL/<relativePath>/misc/` with EXIF/MakerNote preserved; trash original RAW and paired JPEG if present; mutually exclusive with JPEG Misc)
- **Burst Grouping & Burst-Aware Zoom Persistence**: Groups bursts using Fujifilm MakerNote drive/sequence tags (`0x1100`, `0x1101`, `0x1103`) with configurable timestamp proximity fallback (default `1.5s`), preserving zoom scale and normalized pan focal point when stepping within the same burst.
- **Full-Window Gallery View (`G`)**: Fast thumbnail grid with size slider, burst stack collapse/expand, direct flagging (`1`–`5`, `0`), filtering, and `Enter` / double-click to inspect.
- **SD Card / Folder Importer (`⌘I`)**: Auto-detects mounted `DCIM` volumes, scans photos recursively while ignoring all video files, groups chronologically with a configurable late-night day-cutoff hour (default `4:00 AM`), lets you drag horizontal group separators across rows / split mid-row / merge / add custom descriptions with live `EDITING/<folder>` previews, and safely **copies** files with identical-file deduplication.

## Build & Run

For full optimization (recommended for 40MP–100MP Fujifilm files):

```bash
swift build -c release
swift run -c release
```

### Install as a Regular macOS App (`/Applications/FujiCull.app`)

Build, code-sign, and install the standalone `FujiCull.app` bundle (with custom icon) directly into `/Applications`:

```bash
./scripts/build_app.sh --install
```

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `←` / `→` | Previous / Next shot (`↑`/`↓` in Gallery View) |
| `1` | Stage **Keep RAW Only** |
| `2` | Stage **Keep JPEG Final** (`FINAL/<relativePath>/`) |
| `3` | Stage **Keep Both** (local `JPEG/` + keep RAW) |
| `4` | Stage **Discard Shot** (macOS Trash) |
| `5` | Stage **Keep JPEG Misc** (`FINAL/<relativePath>/misc/`, smart 3–4 MB) |
| `6` | Stage **Keep RAW Misc** (convert RAW → 3–4 MB JPEG in `FINAL/<relativePath>/misc/`) |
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
| `⌘O` / `⇧⌘F` / `⌘,` | Open shoot folder / Configure roots / Settings & Cache |
| `?` | Toggle keyboard shortcuts overlay |
