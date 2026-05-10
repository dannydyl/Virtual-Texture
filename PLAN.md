# Plan — Virtual Texture Trackpad

A pragmatic, phased plan for building the texture-rendering prototype. Hobby-scale: evenings/weekends, exploration over shipping. References [FEASIBILITY.md](FEASIBILITY.md) and [RISKS.md](RISKS.md).

## The actual concept (centerpiece)

**Tactile image viewer.** An image of a textured surface (tree bark, rocks, cracked stone, fabric, etc.) is displayed in the app window. A virtual pointer is drawn on top. The trackpad acts as an **absolute** input surface: the finger's normalized position on the trackpad maps 1:1 to the pointer's position over the image. As the pointer moves across the image, the trackpad fires haptic pulses derived from the local image texture — edges feel like ridges, rough areas feel like grit, smooth areas feel like nothing.

```
finger position on trackpad
      → pointer position over image (absolute mapping)
      → pixel sample of precomputed texture maps (edges, local variance, gradient)
      → pulse decision (fire / don't, which actuationID, how often)
      → MTActuatorActuate
```

Key design choices fixed by this concept:
- **Absolute mapping**, not cursor-relative. Trackpad's full surface = image's full display rect. Finger lift = pointer disappears.
- **Pointer is drawn in the app window**, not the system cursor. No fight with macOS cursor; system cursor can be hidden while the app has focus.
- **Texture comes from the image**, not from a synthetic field. Precompute texture maps once on image load, sample per-frame.
- **Single finger.** First touch wins; ignore others. (Hardware can't do per-finger anyway.)

## Guiding principles

- **Measure before architecting.** Several architectural choices (event-driven vs. polled, dispatch thread strategy, close/open frequency) hinge on numbers that aren't in any document. Get the numbers first.
- **Smallest fun thing first.** A single ridge that feels like a ridge is more motivating (and more informative) than a clean abstraction layer with nothing to feel.
- **Steal liberally.** OpenMultitouchSupport for input, HapticKey/mactic patterns for output. Don't reimplement the IOKit matching dance from scratch.
- **Each phase ends in a felt artifact.** If a phase doesn't produce something you can actually feel under your finger, the phase isn't done.

## Phase 0 — Scaffolding (target: ~half a day)

The boring required stuff. Goal: a project that builds, runs, and can fire one pulse on touch.

- [ ] Create Swift/AppKit Xcode project. SwiftUI fine for the UI shell; AppKit `NSView` for the touch surface.
- [ ] Add [Kyome22/OpenMultitouchSupport](https://github.com/Kyome22/OpenMultitouchSupport) as a Swift package dependency.
- [ ] Add a thin C/ObjC bridge for `MTActuator*` — copy the relevant pieces from [niw/HapticKey/HTKMultitouchActuator.m](https://github.com/niw/HapticKey/blob/master/HapticKey/Sources/HTKMultitouchActuator.m). Use `dlopen` + `dlsym` per [mactic](https://github.com/MatMercer/mactic) (handles arm64e PAC).
- [ ] Disable App Sandbox. Disable hardened runtime. Ad-hoc code signing.
- [ ] On first run, grant Input Monitoring in System Settings → Privacy & Security.
- [ ] **Done when:** putting a finger on the trackpad fires a single click pulse (`actuationID = 2`).

**Exit criterion:** finger-down → felt click. If this doesn't work, nothing else matters.

## Phase 1 — Characterization (target: 1–2 evenings)

Empirical measurements that turn assumptions into numbers. Build a small "lab" mode in the same app.

- [ ] **Touch frame rate.** Log `frame` increments per second over a 10s window with a finger sliding. Validate ~125 Hz built-in claim.
- [ ] **Frame rate under load.** Same, while running a CPU stressor (or a tight loop). Does it degrade?
- [ ] **Inter-pulse minimum.** Sweep intervals: 5, 10, 15, 20, 30, 50, 100 ms. For each, fire 50 pulses, count how many felt distinct vs. fused. Reference: [Rupakpoddar/MacBook-Trackpad-Haptic-Feedback-Test](https://github.com/Rupakpoddar/MacBook-Trackpad-Haptic-Feedback-Test).
- [ ] **Actuation ID survey.** Fire each ID (1, 2, 3, 4, 5, 6, 15, 16) with default args. Note felt character. Re-fire with `unknown3 = 0.5, 1.0, 2.0, 5.0`. Catalog what changes.
- [ ] **`unknown1` bitfield probe.** Try a few values (0, 1, 2, 4, 8, 16, 0xFF). Look for felt differences.
- [ ] **`zPressure` calibration sanity.** Place a known weight (a coin of known mass) on the pad, read `zPressure`. Verify ≈ grams.
- [ ] **Close/open quirk reproduction.** Try without close/open between pulses; confirm second pulse is silent on this macOS version. (May not reproduce on all versions — worth knowing.)
- [ ] **Audibility check.** Fire 50 pulses at 10 ms intervals. Note how loud the actuator is. This may bound the practical pulse rate more than perception does.

**Exit criterion:** a small `measurements.md` (or just notes in PLAN.md) with the numbers, plus a felt sense of which actuation IDs are useful for texture vs. for "click."

**Decision point:** if frame rate is stable at ~125 Hz and inter-pulse minimum is ≤20 ms, proceed with event-driven architecture. If either is bad, reconsider.

## Phase 2 — MVP: tactile image viewer, edges only (target: 1–2 evenings)

The smallest version of the centerpiece concept. Goal: feel the cracks in a picture of bark or stone.

- [ ] **App layout.** Window with a square/rect image area at the top, a debug strip at the bottom. Image area aspect-locked to trackpad aspect (built-in is roughly 16:10 — match it).
- [ ] **Image loader.** Drag-and-drop an image, or hardcode a test image first. Suggested test images: tree bark close-up, cracked dry mud, stone wall — anything with strong dark crack lines on a lighter background.
- [ ] **Edge map preprocessing.** On load, compute a Sobel edge magnitude map at the image's display resolution. Threshold to a binary "is edge" map. Cache.
- [ ] **Pointer rendering.** Small circle (or finger-shaped icon) drawn over the image at the current finger position. Hidden when no finger is on the trackpad.
- [ ] **Coordinate mapping.** `MTTouch.normalizedVector.position` (0–1 in trackpad space) → image pixel coordinates. Watch the Y axis: NSTouch has lower-left origin, image rendering usually has upper-left.
- [ ] **Edge-crossing detection.** Each frame, sample the edge map at current pointer pixel. If the previous frame's sample was non-edge and current is edge, fire a pulse (`actuationID = 2`).
- [ ] **Single-finger lock.** Track first `fingerID` to appear; ignore others until it lifts.

**Exit criterion:** load a picture of bark, slide finger across trackpad, feel a distinct bump every time the on-screen pointer crosses a visible crack. If this doesn't work, diagnose before continuing — it's the heart of the project.

## Phase 3 — Richer texture maps (target: a weekend)

Make the image viewer actually feel like the surface, not just "edge / not edge."

- [ ] **Local variance map.** Per pixel, compute the standard deviation of intensity in a small window (e.g., 7×7). High variance = rough/noisy area (rock surface, gravel). Cached alongside the edge map.
- [ ] **Roughness → stochastic pulses.** When pointer is in a high-variance region, fire pulses with rate ∝ variance × finger speed. Use `actuationID = 3` (buzz) or `1` (weak click) for the gritty feel rather than the hard `2`.
- [ ] **Velocity gating.** `absoluteVector.velocity` magnitude scales pulse rate everywhere. No motion → no pulses (matches real touch — you don't feel texture if you're not moving).
- [ ] **Pulse-strength selection.** Edge magnitude (not just binary edge) picks `actuationID`: weak edges → ID 1, strong edges → ID 2 or 6.
- [ ] **Optional: gradient-direction anisotropy.** For wood-grain images: edges parallel to motion fire less, edges perpendicular fire more (closer to actually crossing a ridge).
- [ ] **Image gallery.** A few preset test images (bark, rock, denim, sandpaper, smooth metal) the user can swap between with arrow keys. Useful for comparing textures back-to-back.

Architectural note: by this phase, separate the layers cleanly:
1. **Input** — `MTTouch` callback → normalized finger state
2. **Texture sampling** — finger pos × image texture maps → "haptic descriptor" (edge?, variance, gradient)
3. **Synthesis** — descriptor + velocity → pulse-event decisions
4. **Output scheduler** — queue + close/open quirk handling + `MTActuatorActuate`

Four layers, clear interfaces. Don't over-engineer beyond that.

**Exit criterion:** at least 3 distinct test images that feel meaningfully different under the finger. Bark ≠ smooth stone ≠ sandpaper.

## Phase 4 — Polish & spin-offs (target: open-ended, fun)

The image viewer is now the project. Polish it, then optionally branch.

Polish:
- [ ] **Drag-and-drop any image.** Auto-recompute texture maps. Cache results keyed by image hash so re-loading is instant.
- [ ] **Texture-map visualization toggle.** Press a key to overlay the edge map / variance map on top of the source image. Useful for demos and for tuning.
- [ ] **Pulse visualization.** Briefly flash the pointer or draw a ripple each time a pulse fires. Helps when explaining the project to others.
- [ ] **Tuning sliders.** Edge threshold, variance window size, pulse-rate scaling — exposed in a debug panel so each image can be dialed in.

Spin-offs (pick if motivated):
- **Procedural texture mode.** Skip the image, drive haptics from a procedurally-generated noise field. Useful as an A/B against image-derived textures.
- **Texture brush / painter.** Paint texture regions onto a blank canvas, then feel them. Edge tools, roughness tools.
- **Virtual detent slider as a UI control.** Spin off the pulse-on-position core into a reusable haptic slider widget.
- **Tactile thumbnail gallery.** Hover over thumbnails of images; trackpad gives a brief preview of each one's texture.

## Phase 5 — Optional / open questions

Things to investigate if motivation persists:

- **`MTRegisterImageCallback` for capacitive heatmap.** Worked on older trackpads; unclear on current Force Touch hardware. If it works, it opens up contact-area-aware textures.
- **`MTDeviceSetSystemForceResponseEnabled(false)` to suppress OS haptics.** Would give a cleaner output channel during synthesis. Test for side effects.
- **Kuchenbecker AR-model textures.** Precompute pulse trains from real surface acceleration recordings (Penn HaTT data is open). Significant jump in realism if it works on discrete pulses.
- **External Magic Trackpad 2/3 support.** ~90 Hz instead of 125 Hz — degrades the experience but expands hardware coverage.
- **A small "texture format" file.** YAML or JSON describing a texture (type, params, image asset). Makes sharing textures easy.

## What we're not doing

To keep scope sane, explicitly out of scope unless something changes:

- Multi-finger differential textures (hardware-impossible)
- Custom waveform synthesis (no API path)
- Kernel extension or DriverKit driver (not needed)
- App Store distribution (incompatible with private APIs)
- Cross-platform (macOS only — the whole project is macOS-specific)
- A polished installable app (Xcode-run is fine for prototype)

## Risks that could derail the plan

- **Phase 1 measurement reveals frame-rate or pulse-rate floors are worse than [FEASIBILITY.md](FEASIBILITY.md) suggests.** Mitigation: revisit Phase 2 with a sparser texture model.
- **Phase 2 edge crossings don't feel like ridges.** Diagnose in order: (a) is the pulse firing at all? (b) is the timing aligned with the visible edge crossing? (c) is the pulse strong enough? Try larger pointer-to-edge proximity tolerance, stronger pulse ID (6 instead of 2), or thicker edges in the threshold step.
- **macOS update lands mid-project and breaks symbols.** Mitigation: dlopen everything, check for nil at startup, version-gate. Re-derive symbols from `otool` if needed.
- **Audibility ceiling lower than perceptual ceiling.** Means rapid stochastic textures sound bad even when they feel fine. Compromise: use slower, more discrete patterns.
- **Motivation runs out.** Honest risk for hobby projects. Phase 2 produces the most motivating artifact relative to effort — get there fast.

## What "done" could mean

There's no single finish line. Reasonable stopping points:

- **Minimum viable:** Phase 2 done — one felt texture from finger motion.
- **Satisfying:** Phase 3 done — multiple distinguishable textures, velocity-modulated.
- **Shareable:** Phase 4 done — at least one demo worth showing someone else.
- **Research-grade:** Phase 5 with HaTT-derived textures and a reproducible characterization writeup.

Pick a stopping point honestly when energy starts dropping. A finished Phase 2 beats an abandoned Phase 4.
