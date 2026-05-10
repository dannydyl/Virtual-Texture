# Virtual Texture

A macOS prototype that turns the Force Touch trackpad into a **tactile image viewer**. Slide your finger on the trackpad, a pointer follows on screen, and the trackpad fires a haptic pulse every time the pointer crosses an edge in the image. The crossings are direction-aware — sliding *along* a crack stays quiet, sliding *across* it fires.

## Requirements

- macOS 13+ on Apple Silicon
- Xcode 16 / Swift 6.2+

## Build & run

```sh
bash scripts/build-app.sh
open VirtualTexture.app
```

First launch will prompt for **Input Monitoring** in System Settings → Privacy & Security. Grant it and re-launch.

For development: `swift run VirtualTexture` works too, but TCC may re-prompt because the executable path changes between rebuilds.

## How it works

- **Input** — [Kyome22/OpenMultitouchSupport](https://github.com/Kyome22/OpenMultitouchSupport) wrapping `MTRegisterContactFrameCallback` for per-finger position at ~125 Hz.
- **Output** — thin C bridge in [Sources/HapticBridge](Sources/HapticBridge/) that `dlopen`s `MultitouchSupport.framework` and calls `MTActuatorActuate` (with the open/close quirk dance per actuation).
- **Image processing** — Sobel edge detection + a direction filter that compares finger motion to the edge's gradient direction. Motion across the edge fires a pulse; motion along the edge is suppressed.

## Adding images

Drop any `.jpg` / `.png` / `.heic` into `Images/`, then re-run `bash scripts/build-app.sh` to bundle them. Use `n` / `p` in the app to cycle. Drag-drop onto the window also works for one-off testing (not added to the cycle).

## Controls

- `n` / `p` — next / previous image
- `o` — open image from file picker
- `?` — show settings panel (edge threshold, direction filter, pulse type, etc.)

## Background

Project rationale, hardware constraints, and prior-art notes live in [FEASIBILITY.md](FEASIBILITY.md). Risk assessment for using private APIs lives in [RISKS.md](RISKS.md). The phased plan is in [PLAN.md](PLAN.md). Notes for future contributors (and AI assistants) are in [CLAUDE.md](CLAUDE.md).

This is a personal research prototype — it uses macOS private frameworks, so it's not App Store-compatible and isn't intended to be.
