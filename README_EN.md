# QuickShot

A native macOS screenshot annotation tool inspired by iShot/Snipaste. Pure Swift — no Xcode required.

[中文文档](README.md)

## Features

| Feature | Details | Entry |
|---|---|---|
| Region capture | Frozen-screen overlay + drag selection + auto window highlight (single click captures the window) — release the mouse and you're straight in the editor | `⌥⇧S` or menu bar |
| Annotation | Arrow / rectangle / ellipse / pen / text / auto-incrementing counters / mosaic / highlight / move & delete, Snipaste-style palette (click the current-color dot to open), scroll wheel adjusts stroke width 1–12 pt, undo & redo | After selection |
| Export | Copy to clipboard (`Enter`), save PNG (`⌘S`, defaults to Desktop), pin to screen | Icon bar at the bottom |
| Pin | Keep a screenshot floating on top of everything, across Spaces; drag to move, scroll to zoom (0.25×–4×), hover for quick actions | Editor pin icon |
| Screen recording | Region recording (native `sourceRect` cropping — only the selected area is captured), optional microphone, 15/30 fps, H.264 MP4, live timer bar | `⌥⇧W` (macOS 15+) |
| Scrolling capture | Select a region, scroll down, frames are matched and stitched automatically (candidate + 3-band pixel verification + seam selection); finish when done | `⌥⇧L` (macOS 14+) |
| Delayed capture | Start a capture after 1 / 3 / 5 seconds (great for menus that dismiss) | Menu bar |

Menu-bar app (no Dock icon). Screen Recording permission is required on first launch.

## Build & Run

```bash
# Recommended: build + install to /Applications and launch
./Scripts/build-app.sh release --install

# Build only
./Scripts/build-app.sh release
```

Requirements: macOS 13+ (recording requires macOS 15, scrolling capture macOS 14), Swift 5.9+ (Command Line Tools suffice — no full Xcode needed).

### Granting Screen Recording permission

1. First capture triggers a prompt — click "Open System Settings"
2. Enable the QuickShot toggle under Screen Recording
3. If the toggle was already on, turn it off and back on (stale grants don't survive app re-signing)
4. Fully quit and reopen QuickShot for the permission to take effect

The app is signed with an Apple Development certificate, so the screen-recording permission survives rebuilds. Since the certificate is not notarized, launching from Spotlight/Launchpad shows the "opening…" Gatekeeper verification for a few seconds — that's expected for unsigned-norarized apps. Enable "Launch at Login" in the menu bar and you'll rarely launch it manually.

## How each capture mode works

**Screenshot**: `⌥⇧S` → drag a region (or single-click a window) → release → annotate → `Enter` copy / `⌘S` save / pin.

**Screen recording**: `⌥⇧W` → select region → choose mic & fps → start (red border + timer) → stop or press `⌥⇧W` again → save MP4.

**Scrolling capture**: `⌥⇧L` → select the region → scroll down inside it; the bar shows stitched height live → click ✓ to finish → preview, copy, or save PNG. (Downward scrolling only; smooth, moderate scrolling works best.)

**Editor shortcuts**: `Enter` copy · `⌘S` save · `⌘Z` / `⇧⌘Z` undo/redo · `Delete` remove selected annotation · `Esc` cancel.

## Project structure

```
Sources/QuickShot/
├── App/            # Entry point, menu bar, Carbon global hotkeys
├── Capture/        # ScreenCaptureKit engine, multi-screen freeze overlay, region selection, frame poller
├── Editor/         # Annotation model/rendering (shared by screen & export), canvas, editor window
├── Recording/      # Screen recording (SCStream + SCRecordingOutput), setup bar, timer bar
├── LongCapture/    # Scrolling capture (candidate + 3-band verification stitching), capture loop, preview
├── Pins/           # Always-on-top pin windows
└── Support/        # Geometry, clipboard/save, UI styles, floating panels
```

## Roadmap

Multi-window capture, screenshot translation, customizable hotkeys, system-audio recording (mic only for now). OCR and a color picker were removed (accuracy / not needed); both live in git history.

## License

For personal use. All rights reserved by the author.
