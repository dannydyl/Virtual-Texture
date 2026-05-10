# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project status

Phase 0 scaffold landed (per [PLAN.md](PLAN.md)). Goal is a macOS texture-rendering app that turns finger motion on the MacBook Force Touch trackpad into a haptic pulse stream producing the *illusion* of surface texture — current centerpiece is the **tactile image viewer** (image of bark/rock/cracked surface displayed in the app, virtual pointer follows the finger absolutely, pulses fire from local image features).

## Build & run

This is a Swift Package — no Xcode project. Toolchain: Swift 6.2+, macOS 13+, arm64 (Apple Silicon).

```sh
swift build                       # debug build
swift run VirtualTexture          # run from terminal (rpath/framework already wired)
bash scripts/build-app.sh         # produce VirtualTexture.app (debug)
bash scripts/build-app.sh release # release variant
open VirtualTexture.app           # run as a real .app (cleaner for TCC)
```

First run: macOS will prompt for **Input Monitoring** in System Settings → Privacy & Security. Grant it. The `.app` form gets a stable bundle ID (`com.virtualtexture.prototype`) so the permission persists across rebuilds; `swift run` is path-based and TCC may re-prompt.

No tests yet. No `swift test` target. Don't invent one until there's something worth asserting.

## Code layout

- [Package.swift](Package.swift) — SPM manifest; depends on [Kyome22/OpenMultitouchSupport](https://github.com/Kyome22/OpenMultitouchSupport) (binary xcframework, version 3.0.3+) for trackpad input.
- [Sources/HapticBridge/](Sources/HapticBridge/) — C target. `dlopen`s `MultitouchSupport.framework` and resolves `MTActuator*` symbols at runtime. Public API in [HapticBridge.h](Sources/HapticBridge/include/HapticBridge.h): `haptic_bridge_init`, `haptic_bridge_actuate(actuationID)`, `haptic_bridge_actuate_full(...)`, `haptic_bridge_shutdown`. Does the close/open quirk dance internally per actuation.
- [Sources/VirtualTexture/main.swift](Sources/VirtualTexture/main.swift) — AppKit app. `OMSManager.shared.touchDataStream` (AsyncStream) consumed in a `Task`; touch-down (new finger id appearing) fires `haptic_bridge_actuate(2)` as a smoke test.
- [scripts/build-app.sh](scripts/build-app.sh) — wraps the SPM build into a `.app` bundle. Copies the executable, generates `Info.plist` with the bundle ID, copies bundled frameworks into `Contents/Frameworks/`, adds `@executable_path/../Frameworks` rpath, ad-hoc codesigns.

## API gotchas (already learned)

- **OpenMultitouchSupport version pinning.** The package has tags `1.0`, `1.1`, `2.0.0`, `3.0.x`. SPM's `from: "1.0.0"` doesn't resolve — pin to `from: "3.0.3"`. API in 3.x is `OMSManager.shared.startListening() -> Bool` (sync, not async) and `touchDataStream: AsyncStream<[OMSTouchData]>` (not `@Published`).
- **Swift 6 concurrency at top level.** A `@MainActor` class can't be instantiated from nonisolated top-level code. `main.swift` uses `MainActor.assumeIsolated { ... }` to bridge. If you switch to a `@main` struct later, this goes away.
- **`MTActuator*` close/open dance** lives in [HapticBridge.c](Sources/HapticBridge/HapticBridge.c) `haptic_bridge_actuate_full`. Open + actuate + close every call. Works around the single-shot-handle quirk on recent macOS.

## Risk envelope (don't go bureaucratic)

## Read FEASIBILITY.md first

[FEASIBILITY.md](FEASIBILITY.md) is the load-bearing design document. It catalogs every relevant API, hardware constraint, prior-art repo, and academic reference. Read it before suggesting any implementation direction. The constraints below are summarized for context; the doc has the citations and detail.

## Risk envelope (don't go bureaucratic)

This is a personal-machine research prototype, not an App Store product. Private API use is **accepted scope**. Userland-only path is confirmed feasible: no SIP changes, no kexts, no DriverKit, no root, no firmware work — just `dlopen`/`dlsym` + a TCC Input Monitoring grant. The Taptic Engine has no documented software-driven failure mode; Apple's own driver fires it harder during normal click use. Real risks are macOS updates breaking the symbols, audible buzz at high pulse rates, and driver wedges that a reboot fixes. Don't pad responses with generic "private API is risky" warnings — the author already knows. Full detail in [RISKS.md](RISKS.md).

When suggesting code, do include the cheap safety rails: gate haptics on active touch (`numTouches == 0` → never fire), cap sustained duty cycle, back off on repeated `IOReturn` errors, stop the loop on app suspend/sleep. Belt-and-suspenders, not required, but easy.

## Hard constraints (these will trip you up if you don't know them)

These are non-negotiable facts about the target hardware/OS. Don't propose architectures that violate them.

- **Public APIs cannot do this.** `NSHapticFeedbackManager` exposes 3 fixed patterns with no intensity/timing/waveform control. `CoreHaptics` (`CHHapticEngine`) does **not** address the built-in trackpad on macOS — `supportsHaptics` returns `false` on a MacBook. Any plan that starts with these is dead on arrival.
- **The only viable haptic output path is the private `MultitouchSupport.framework`.** Specifically `MTActuatorCreateFromDeviceID`, `MTActuatorOpen`, `MTActuatorActuate`, `MTActuatorClose`. This means: **no App Sandbox, no Mac App Store, no notarization-friendly entitlements path.**
- **The Taptic Engine is global, not local.** Four coils, one shared steel bar, the entire pad oscillates as a rigid body. **Per-finger differential haptics are physically impossible.** Design for single-active-finger texture rendering.
- **Output is discrete pulses, not waveforms.** ~6–8 firmware-baked actuation IDs (1=weak click, 2=strong click, 3=buzz, 4/5=medium tap, 6=strong tap, 15/16=thuds). No PCM upload, no continuous AC drive, no mid-pulse amplitude fades. Texture must be synthesized as event streams.
- **The "single-shot handle" quirk.** On recent macOS, repeated `MTActuatorActuate` on the same open handle silently stops producing felt output after the first call. Workaround used by every working project: `MTActuatorClose` + `MTActuatorOpen` between every actuation. This caps practical pulse rate around 100–200 Hz.
- **Apple Silicon (`arm64e`) PAC quirk.** Direct linking to `MultitouchSupport` symbols can fault on PAC-signed pointers. Use `dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY) + dlsym`, not `-framework MultitouchSupport`.
- **Operating envelope.** ~125 Hz touch-frame input (8 ms quantum) on built-in trackpad, ~90 Hz on external Magic Trackpad 2/3. ~5–10 ms physical pulse duration. ~15–20 ms minimum useful inter-pulse interval before pulses fuse perceptually. ~10–25 ms estimated end-to-end finger-to-bump latency. ~0.8 mm spatial texture resolution at 100 mm/s finger speed.

## Planned architecture (per FEASIBILITY.md §E)

When implementation starts, the intended shape is:

- **Input layer:** [Kyome22/OpenMultitouchSupport](https://github.com/Kyome22/OpenMultitouchSupport) (Swift Package) wrapping `MTRegisterContactFrameCallback`. Per-finger position (normalized + mm), velocity, `zPressure` (≈grams on Force Touch), stable `fingerID`. Always key on `fingerID`, never `pathIndex`.
- **Output layer:** raw C/Swift FFI to `MTActuator*` symbols. Reference implementations: [niw/HapticKey](https://github.com/niw/HapticKey) (canonical, ObjC) and [MatMercer/mactic](https://github.com/MatMercer/mactic) (best technical docs, C).
- **Synthesis core:** position+velocity → pulse-event scheduler. Texture models are Kuchenbecker-style (Penn HaTT) — velocity-binned pulse-train tables, not continuous waveforms.
- **Distribution:** outside the Mac App Store, sandbox off. Likely a userland Swift/AppKit app or daemon; **not** a kernel extension and **not** an IOKit driver — userland `MTActuator*` is sufficient and the only path that has working prior art.

## Empirical measurements come before architecture

[FEASIBILITY.md §"Suggested empirical first measurements"](FEASIBILITY.md) lists 9 unknowns that must be measured on the actual target MacBook before committing to architectural choices (real callback rate under load, true min inter-pulse interval, latency, `zPressure` noise floor, behavior of the undocumented `unknown1/2/3` actuator parameters, etc.). If asked to design the rendering loop or threading model, push back and ask whether these have been measured first — several choices (event-driven vs. polled, dispatch thread strategy) hinge on numbers that aren't in any document.

## Reference repos to consult before reinventing

- [niw/HapticKey](https://github.com/niw/HapticKey) — canonical `MTActuator*` usage, IOKit matching, the `(2.0, 0.0)` press/release float pattern
- [MatMercer/mactic](https://github.com/MatMercer/mactic) — full waveform table, single-shot handle quirk write-up, `dlopen` arm64e strategy
- [Kyome22/OpenMultitouchSupport](https://github.com/Kyome22/OpenMultitouchSupport) — input wrapper to use as-is
- [KrishKrosh/TrackWeight](https://github.com/KrishKrosh/TrackWeight) — empirical proof that `zPressure` ≈ grams on Force Touch
- [asmagill/hs._asm.undocumented.touchdevice](https://github.com/asmagill/hs._asm.undocumented.touchdevice) — most complete reverse-engineered `MultitouchSupport.h`
