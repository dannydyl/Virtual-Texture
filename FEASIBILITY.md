# Texture Rendering on the MacBook Force Touch Trackpad — Feasibility Investigation

## TL;DR

**Your concept is viable.** The MacBook trackpad's hardware can produce the kind of velocity‑modulated, temporally patterned pulse streams that the academic haptics literature has used for ~20 years to create texture illusions on global single‑actuator devices. The core method — finger position/velocity in, time‑stamped pulse stream out — is squarely what Kuchenbecker, Romano, Culbertson et al. have validated empirically across 100+ texture models. Apple itself patented essentially this idea in 2015 ("Touch surface for simulating materials"; never shipped).

**But you must accept three hard constraints before designing anything:**

1. **Private API only.** Every useful capability lives in `/System/Library/PrivateFrameworks/MultitouchSupport.framework`. The public `NSHapticFeedbackManager` is useless for this (3 fixed patterns, no intensity/timing control). `CoreHaptics` on macOS does **not** address the built‑in trackpad. ⇒ App Sandbox off, no Mac App Store distribution.
2. **Discrete pulses, not waveforms.** The Taptic Engine takes one of ~6–8 firmware‑baked actuation IDs per call. You cannot upload PCM, you cannot drive a continuous AC waveform, you cannot smoothly fade intensity mid‑pulse. Texture illusions must be built out of *event streams*, not signals.
3. **Global, never local.** All actuators in the assembly drive the same rigid steel bar; the entire pad surface oscillates as one rigid body. **Multi‑finger differential textures are physically impossible.** The same vibration is felt by every finger on the pad.

**Realistic operating envelope:** ~125 Hz touch‑frame input, ~8 ms input quantum; ~5–10 ms actuator pulse duration; ~15–20 ms minimum useful inter‑pulse interval before pulses fuse into a continuous tone; ~10–25 ms total finger‑to‑bump latency (need to measure on your hardware). That is **inside** the perceptual budget for texture rendering at typical finger sliding speeds.

---

## A. Haptic Output — what you can actually drive

### Public APIs (mostly useless for texture rendering)

| API | What it gives you | Verdict |
|---|---|---|
| [`NSHapticFeedbackManager`](https://developer.apple.com/documentation/appkit/nshapticfeedbackmanager) | 3 patterns (`.generic`, `.alignment`, `.levelChange`) × 2 timings (`.now`, `.drawCompleted`). No intensity, frequency, waveform, repetition, or duration control. | Useless. Apple's own `ForceTouchCatalog` sample uses one `.alignment` call. |
| `NSEvent.pressure` / `NSEvent.stage` / `NSPressureConfiguration` | A single global pressure scalar [0,1] within the current Force Click stage; integer stage 0/1/2. Not per‑finger; rate not stable (modulated by force, not constant). | Adequate for "is the user pressing hard" — useless for per‑finger pressure. |
| `CoreHaptics` (`CHHapticEngine`) | Exists on macOS 11+; **does not** target the built‑in trackpad's actuator. `supportsHaptics` returns `false` on a MacBook. Only useful via Mac Catalyst on iOS‑style hardware. | Verified by [Marco Eidinger](https://blog.eidinger.info/haptics-on-apple-platforms). Don't waste time. |

### Private API: the only path that matters

The whole community converges on five symbols in `MultitouchSupport.framework`. Authoritative reference: [HapticKey/HTKMultitouchActuator.m](https://github.com/niw/HapticKey/blob/master/HapticKey/Sources/HTKMultitouchActuator.m), cross‑checked against [MTMR/HapticFeedback.swift](https://github.com/Toxblh/MTMR/blob/master/MTMR/HapticFeedback.swift) and [mactic.c](https://github.com/MatMercer/mactic/blob/main/mactic.c).

```c
CFTypeRef MTActuatorCreateFromDeviceID(UInt64 deviceID);
IOReturn  MTActuatorOpen(CFTypeRef actuator /*, uint32_t options=0 */);
IOReturn  MTActuatorClose(CFTypeRef actuator);
IOReturn  MTActuatorActuate(CFTypeRef actuator,
                            int32_t actuationID,
                            uint32_t unknown1,    // 32-bit bitfield routed into MTActuationCalculateWaveform
                            float    unknown2,    // appears to be amplitude/sharpness modulator
                            float    unknown3);   // HapticKey passes 2.0 for "press start", 0.0 for "release"
bool      MTActuatorIsOpen(CFTypeRef actuator);
```

**Discovery:** `IOServiceMatching("AppleMultitouchDevice")` → filter by `ActuationSupported == YES` and `MT Built-In == YES` → read `Multitouch ID` → pass to `MTActuatorCreateFromDeviceID`. (Also: an `__TEXT,__tpad_act_plist` segment inside the framework binary lists supported actuation IDs — extract per the otool one‑liner in [HapticKey HTKHapticFeedback.m:110‑116](https://github.com/niw/HapticKey/blob/master/HapticKey/Sources/HTKHapticFeedback.m).)

**Empirically discovered actuation IDs** (consistent across HapticKey / MTMR / mactic):

| ID | Felt character |
|----|----------------|
| 1 | weak click |
| 2 | strong click ("Force Touch feel") |
| 3 | weak / buzz‑notification |
| 4 | medium tap |
| 5 | medium tap (variant) |
| 6 | strong tap |
| 15 | "soft thud" (firmware‑dependent) |
| 16 | "strong thud" (firmware‑dependent) |

**The single‑shot handle quirk** ([mactic implementation notes](https://github.com/MatMercer/mactic/blob/main/docs/implementation.md)): on recent macOS, after a successful `MTActuatorActuate`, subsequent calls on the same handle return success but produce no felt output. **Workaround: `MTActuatorClose` + `MTActuatorOpen` between every actuation.** Adds ~hundreds of microseconds; caps practical pulse rate around 100–200 Hz before the kernel coalesces.

**Apple Silicon caveat:** on `arm64e`, direct linking can fault on PAC‑signed pointers. Use `dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)` + `dlsym`.

### Per‑capability table (haptic output)

| Capability | `NSHapticFeedbackManager` (public) | `MTActuator*` (private) |
|---|---|---|
| Trigger single pulse | ✅ 3 fixed flavors | ✅ ~6–8 useful flavors |
| Intensity control | ❌ | Partial — `unknown3` float modulator, plus pick a different actuationID |
| Frequency control | ❌ | At waveform level: ❌. Inter‑pulse rate: ✅ (you choose) |
| Custom PCM waveform | ❌ | ❌ (firmware‑synthesized via internal `MTActuationCalculateWaveform`) |
| Min usable inter‑pulse interval | Coalesced | ~15–20 ms before perceptual fusion; HapticKey enforces ≥50 ms; mactic accepts 1 ms but unreliable |
| Continuous AC drive (sustained vibration) | ❌ | ❌ — fake it by repeating ID 3 ("buzz") at high rate |
| End‑to‑end latency, API → felt bump | unpublished | ~5 ms physical pulse onset + sub‑ms IOKit roundtrip; total <10 ms estimated, must measure |

---

## B. Touch / Pressure Sensing — what you can actually read

### Public AppKit (sufficient only if you don't need per‑finger force)

Set `view.acceptsTouchEvents = true`, override `touchesBegan/Moved/Ended/Cancelled`, call `event.touches(matching:in:)`. [`NSTouch`](https://developer.apple.com/documentation/appkit/nstouch) gives you:
- `normalizedPosition` ∈ [0,1]² (lower‑left origin)
- `deviceSize` in points → multiply for physical mm
- `identity` — opaque finger handle, stable across phases
- `phase`, `type` (indirect)

**Crucially missing on macOS:** no `force`, no `pressure`, no `majorRadius` per finger. (UIKit's `UITouch` has these; `NSTouch` does not.) Force is only available globally via `NSEvent.pressure`/`stage` — not per finger.

### Private: `MultitouchSupport.framework` (the real path)

Authoritative reverse‑engineered header: [asmagill/hs._asm.undocumented.touchdevice — MultitouchSupport.h](https://github.com/asmagill/hs._asm.undocumented.touchdevice/blob/master/MultitouchSupport.h). Cross‑checked against [bakercp/ofxTouchPad MTTypes.h](https://github.com/bakercp/ofxTouchPad/blob/master/libs/ofxTouchPad/include/ofx/MTTypes.h), traced back to Steike's 2008 reverse‑engineering.

**Per‑frame callback registration:**
```c
MTRegisterContactFrameCallback(MTDeviceRef device, MTFrameCallbackFunction cb);
// or with userdata:
MTRegisterContactFrameCallbackWithRefcon(MTDeviceRef, MTFrameCallbackFunction, void *refcon);

typedef void (*MTFrameCallbackFunction)(
    MTDeviceRef device, MTTouch *touches, size_t numTouches,
    double timestamp, size_t frame /*, void *refcon */);
```

**`MTTouch` struct:**
```c
typedef struct {
    int32_t   frame;
    double    timestamp;
    int32_t   pathIndex;          // transducer slot (reused)
    MTPathStage stage;            // MakeTouch / Touching / BreakTouch / Lingering / ...
    int32_t   fingerID;           // STABLE per-finger identity
    int32_t   handID;
    MTVector  normalizedVector;   // .position [0,1]², .velocity in normalized units/sec
    float     zTotal;             // capacitive contact-area approximation [0,1]
    float     zPressure;          // strain-gauge force (Force Touch only) — 0 on non-Force devices
    float     angle;              // contact-ellipse orientation
    float     majorAxis;
    float     minorAxis;
    MTVector  absoluteVector;     // .position and .velocity in mm, mm/s
    int32_t   field14, field15;
    float     zDensity;           // distinguishes finger vs stylus
} MTTouch;
```

**TrackWeight's empirical finding:** on Force Touch trackpads, `zPressure` is reportedly already in **grams** ([TrackWeight README](https://github.com/KrishKrosh/TrackWeight/blob/main/README.md)). Caveat: `zPressure` only updates while there is capacitive contact — you can't read baseline strain‑gauge values without a finger.

**Sample rate (empirical):**
- Built‑in MacBook Pro Force Touch trackpad: **~120–125 Hz** ([MacRumors thread](https://forums.macrumors.com/threads/trackpad-with-more-than-90hz-polling-rate.2411444/), [mactic README](https://github.com/MatMercer/mactic))
- External Magic Trackpad 2/3: **~90 Hz**
- IORegistry shows `ReportInterval = 8000` µs on the built‑in device → 125 Hz hardware report rate.

**Velocity is provided directly** in `normalizedVector.velocity` and `absoluteVector.velocity`. You may want to filter — the framework's internal estimator can lag/jitter at touch start.

**`fingerID` is stable** through `MakeTouch → Touching → BreakTouch`. `pathIndex` is just a slot and gets reused. Always key on `fingerID`.

### Per‑capability table (touch/pressure)

| Capability | Public AppKit | MultitouchSupport (private) | IOKit/HID raw |
|---|---|---|---|
| Per‑finger position | ✅ normalized | ✅ normalized + mm | ✅ raw digitizer |
| Per‑finger velocity | compute from deltas | ✅ provided | compute |
| Per‑finger pressure | ❌ | ✅ `zPressure` ≈ grams (Force Touch); `zTotal` on all | ✅ `tipPressure` (IOFixed) via `IOHIDEventSystemClient` |
| Global pressure / stage | ✅ `NSEvent.pressure` + `.stage` | ✅ derive | manual |
| Stable finger ID | ✅ `identity` | ✅ `fingerID` | `transducerIndex` |
| Contact ellipse | ❌ | ✅ angle / major / minor | ✅ |
| Capacitive heatmap | ❌ | ✅ `MTRegisterImageCallback` | ✅ |
| Sample rate (built‑in) | implicit, ≤HID rate | ~125 Hz | same |
| Sandbox‑compatible | ✅ | ❌ | ❌ |
| App Store eligible | ✅ | ❌ | ❌ |

---

## C. Hardware — physical envelope and what it implies

### Anatomy

- **Actuator: electromagnetic linear actuator ("Taptic Engine")** — coils of copper wire forming electromagnets that push/pull a steel bar mounted under the rigid trackpad. Drives the pad **laterally (in‑plane)**, not vertically. Sources: [iFixit Magic Trackpad 2 teardown](https://www.ifixit.com/Teardown/Magic+Trackpad+2+Teardown/51032), [TechCrunch teardown](https://techcrunch.com/2015/03/12/look-inside-the-new-retina-macbook-pros-force-touch-trackpad-and-taptic-engine/), [Apple US 8,633,916 B2](https://patents.google.com/patent/US8633916B2/en).
- **Coil count: 4 ferromagnetic cores** in a single Taptic Engine assembly, **all driving the same shared steel bar**. Not 4 independent actuators.
- **Force sensors: 4 strain gauges, one per spring tab at the corners** — Wheatstone bridge readout to an ST Microelectronics STM32F103 ARM Cortex‑M3, paired with a Broadcom BCM5976 touch digitizer.
- **Resonant frequency: ~150–250 Hz** (not officially published; consistent with LRA design and Pacinian‑corpuscle peak sensitivity at 200–300 Hz). [UNSOURCED for exact f₀.]
- **Pulse duration: ~5–10 ms** — "peak output in one cycle" per [Wikipedia: Force Touch](https://en.wikipedia.org/wiki/Force_Touch) and [TechCrunch teardown](https://techcrunch.com/2015/03/12/look-inside-the-new-retina-macbook-pros-force-touch-trackpad-and-taptic-engine/).

### Localized vs. global feedback — definitive

**Localized haptic output is hardware‑impossible** on this device. The whole rigid trackpad surface oscillates as one body driven by a shared armature. Apple's design intent is the *opposite* of localization: the click illusion must feel identical anywhere on the pad.

For comparison, hardware that *can* do localized texture/feel:
- **Tanvas / TanvasTouch** — electrostatic friction modulation per‑finger‑position
- **TPaD** — ultrasonic plate flexure for variable friction
- **Ultraleap** — phased mid‑air ultrasound
- **Piezo/VibraForge arrays** — many independent actuators

The MacBook trackpad is firmly in the *single‑actuator, global‑output* category.

### Apple patents worth knowing

| Patent | Why it matters |
|---|---|
| [US 8,633,916 B2](https://patents.google.com/patent/US8633916B2/en) — Touch pad with force sensors and actuator feedback | Foundational; describes 4 corner strain gauges, in‑plane solenoid actuator, "symmetric, asymmetric, or subsonic" actuator drive signals |
| US 2015 / Puskarich — "Touch surface for simulating materials" ([AppleInsider summary](https://appleinsider.com/articles/15/04/23/apple-invention-uses-vibrations-temperature-control-to-simulate-different-materials-on-touchscreens)) | **Apple patented your idea.** Explicitly claims simulating wood/metal textures via temporally‑varying vibration amplitudes. Never shipped. |
| [US 9,612,674 B2](https://patents.google.com/patent/US9612674B2/en) | Mechanical depressible flexure mounting |

---

## D. Prior art — what exists, ranked by usefulness

### Most directly applicable repos

| Project | Role | Why it matters |
|---|---|---|
| [niw/HapticKey](https://github.com/niw/HapticKey) (ObjC) | **Canonical** `MTActuator*` reference | IOKit matching dictionary, the close/open dance, the float‑modulator pattern (`unknown3 = 2.0`/`0.0` for press/release). Read [HTKMultitouchActuator.m](https://github.com/niw/HapticKey/blob/master/HapticKey/Sources/HTKMultitouchActuator.m) and [HTKHapticFeedback.m](https://github.com/niw/HapticKey/blob/master/HapticKey/Sources/HTKHapticFeedback.m) first |
| [MatMercer/mactic](https://github.com/MatMercer/mactic) (C CLI) | **Best technical docs** | Full waveform table, single‑shot handle quirk, `dlopen` strategy for arm64e PAC, chained‑pattern examples ("door knock", "heartbeat") |
| [Toxblh/MTMR](https://github.com/Toxblh/MTMR/blob/master/MTMR/HapticFeedback.swift) (Swift) | Swift port of HapticKey's path | Reference for Swift FFI to MultitouchSupport |
| [Kyome22/OpenMultitouchSupport](https://github.com/Kyome22/OpenMultitouchSupport) (Swift Package) | **Best input wrapper** | Modern, maintained, exposes `OMSTouchData { id, position, pressure, total, axis, angle, density, state, timestamp }`. Use this as your input layer. |
| [KrishKrosh/TrackWeight](https://github.com/KrishKrosh/TrackWeight) | **Per‑finger pressure proof** | Established that `zPressure` ≈ grams. Uses fork of OpenMultitouchSupport. |
| [asmagill/hs._asm.undocumented.touchdevice](https://github.com/asmagill/hs._asm.undocumented.touchdevice) | **Symbol bible** | Most complete reverse‑engineered `MultitouchSupport.h` |
| [Rupakpoddar/MacBook-Trackpad-Haptic-Feedback-Test](https://github.com/Rupakpoddar/MacBook-Trackpad-Haptic-Feedback-Test) | Empirical inter‑pulse latency probe | Tests 10/25/50 ms intervals — exactly the question you'll need to characterize |
| [faroit/magiclock](https://github.com/faroit/magiclock) | Periodic pulse stream proof | Drives Taptic on every MIDI clock — proves rhythmic, sub‑100 ms‑spaced pulses are reliable |

### Texture‑rendering research (this is where your concept lives)

- **Minsky's "Sandpaper" (1990)** — original lateral‑force‑field proof that humans confuse lateral vibration patterns for spatial texture. [Semantic Scholar](https://www.semanticscholar.org/paper/Computational-haptics:-the-sandpaper-system-for-for-Minsky-Negroponte/468741c4bbcac59bb018dbd6ec5942f28bcf68e1).
- **Kuchenbecker / Romano / Culbertson — Penn Haptic Texture Toolkit (HaTT)** — directly applicable. They:
  1. Record real surface accelerations at known sliding velocities and forces with an instrumented stylus
  2. Fit piecewise autoregressive (AR) models labeled by speed/force
  3. At render time, interpolate among AR models by *current finger speed* and drive white Gaussian noise through the chosen model into a single voice‑coil

  100 textures, open‑source. Project page: [Penn GRASP — Haptic Texture Toolkit](https://www.grasp.upenn.edu/projects/the-penn-haptic-texture-toolkit/). Paper: [UPenn ScholarlyCommons](https://repository.upenn.edu/meam_papers/299/).

  **Key empirical finding from this body of work:** removing **speed responsiveness** kills perceived realism; removing **force responsiveness** does not. Velocity is the dominant input. **Highly favorable for a trackpad implementation** where pressure is harder to use continuously than velocity.
- **Culbertson HaRVI Lab (USC)** — extending HaTT with deep learning. [Surface Modeling project](https://sites.usc.edu/culbertson/surface-modeling/), [arXiv 2212.13332](https://arxiv.org/html/2212.13332v3).
- **Cluster Haptic Texture Database (2024)** — 118 surfaces × 5 velocities × 8 directions. [arXiv 2407.16206](https://arxiv.org/abs/2407.16206).
- **HAPmini (PLOS One 2023)** — explicitly: 2D haptic feedback generation using a single actuator. [PLOS One](https://journals.plos.org/plosone/article?id=10.1371/journal.pone.0285002).
- **Brewer, Klatzky, Colgate — "Viscous Textures" (2016)** — direct evidence of velocity dependence in fingertip‑surface texture perception. [PDF](http://peshkin.mech.northwestern.edu/publications/2016_Brewer_ViscousTextures.pdf).

### Pacinian‑corpuscle psychophysics (why this works)

- Pacinian corpuscles peak at **200–300 Hz**, useful range 80–1000 Hz
- Detection threshold as low as **0.7 µm peak‑to‑peak at 200 Hz**
- Texture perception is fundamentally a *temporal spectrum* problem; the brain reconstructs spatial texture from velocity‑dependent temporal patterns
- The Taptic Engine's resonance sits squarely in the Pacinian sweet spot

Sources: [Bolanowski et al.](https://pubmed.ncbi.nlm.nih.gov/1918626/), [Pacinian frequency response](https://link.springer.com/article/10.3758/BF03342215).

### Important negative finding

**Almost no published work uses a consumer laptop trackpad** for Kuchenbecker‑style velocity‑modulated texture rendering. Existing texture‑rendering papers use research apparatus (Phantom Omni, custom voice‑coil rigs) or specialized testbeds (HAPmini, Cluster DB). **Your project would be one of the earliest published implementations of this paradigm on a stock MacBook trackpad.** That's a real research/product gap, not a sign that it doesn't work.

---

## E. Feasibility verdict

### ✅ Definitely possible (well‑trodden)
- Fire any of ~6 distinct discrete pulse "feels" on the built‑in trackpad on demand from userspace via `MTActuator*`.
- Stream per‑finger position + velocity + pressure (≈grams) at ~125 Hz via `MTRegisterContactFrameCallback`.
- Synchronize haptic pulses to finger position with end‑to‑end latency in the ~10–20 ms range (well inside the texture‑rendering perceptual budget).
- Build a position→pulse map ("for every Δx of finger motion in this region, fire actuationID N") to render virtual detents, sandpaper, stripes, fabric.
- Do all of the above on Apple Silicon (proved by mactic on M3/Sequoia), with some `dlopen` care.

### 🟡 Probably possible with private APIs but needs empirical validation
- Modulating perceived "intensity" via the `unknown3` float modulator beyond what the 6 IDs already give you. HapticKey's pattern (`2.0` press, `0.0` release) is the only documented usage; the parameter space is undocumented.
- Pulse rates above ~50 Hz reliably (mactic accepts `-i 1` but warns it may drop). Realistic ceiling is somewhere between 50 and 200 Hz — must measure.
- Whether the system OS click haptic interferes with your stream when both run simultaneously (`MTDeviceSetSystemForceResponseEnabled(false)` may help — undocumented contract).
- Sub‑10 ms total finger‑to‑bump latency. Hardware allows it; full pipeline measurement is unpublished.
- Reading the capacitive image (`MTRegisterImageCallback`) on modern Force Touch hardware. Worked on older trackpads; recent confirmation missing.

### ❌ Likely impossible due to hardware
- **Per‑finger differential textures** — entire pad is one rigid body, all fingers feel the same vibration. Single‑active‑finger UX only.
- **Custom PCM waveform upload** — no exposed API; firmware‑synthesized only.
- **Continuous AC drive** at an arbitrary chosen frequency — only canned events, with rapid repetition as a workaround for "sustained buzz".
- **Smooth mid‑pulse intensity fades** — pulses are atomic.
- **App Store distribution** — private framework usage is incompatible with sandbox.

### Realistic prototype envelope

For your ultimate concept (finger motion → pulse stream → texture illusion), the feasible parameter space is:
- **Texture spatial resolution:** ~0.8 mm at 100 mm/s finger speed (8 ms input quantum × 100 mm/s)
- **Texture grain types possible:** discrete bumps, regular detents, stochastic clicks, anisotropic spacing, 1‑D and 2‑D position‑keyed patterns, velocity‑gated stochastic noise (Kuchenbecker AR‑model style is feasible if you precompute pulse trains for several velocity bins)
- **Texture grain types NOT possible without major additional work:** continuous frequency sweeps, smooth amplitude envelopes, true PCM playback of recorded surface acceleration

---

## Suggested empirical first measurements (before any architectural commitment)

These are the unknowns that a researcher actually has to measure on the specific MacBook target — they cannot be answered from documentation alone:

1. **Real callback rate of `MTRegisterContactFrameCallback`** on your MacBook. Log `frame` increments per second. Validate ~125 Hz claim.
2. **Whether the callback rate degrades under sustained CPU load** (since you'll have a haptic synthesis loop competing for cycles).
3. **End‑to‑end latency from physical finger move to the callback firing** — high‑speed camera + an LED triggered inside the callback is the standard rig.
4. **Min reliable inter‑pulse interval before the actuator/driver coalesces.** Use the [Rupakpoddar latency test app](https://github.com/Rupakpoddar/MacBook-Trackpad-Haptic-Feedback-Test) as a starting point — extend to 5/10/15/20/30/50/100 ms.
5. **`zPressure` resolution and noise floor** in grams — does it really resolve below ~5 g? What does it report under static load?
6. **Behavior of the four `MTActuatorActuate` arguments** beyond HapticKey's `(2.0, 0.0)` pattern. Sweep `unknown1` as bitfield, `unknown2`/`unknown3` as floats, observe felt differences.
7. **Whether `MTDeviceSetSystemForceResponseEnabled(false)` cleanly suppresses the OS click haptic** while leaving your `MTActuator*` calls effective.
8. **Whether `MTRegisterImageCallback` returns useful capacitive heatmap data** on your trackpad generation.
9. **Pulse audibility** — at high inter‑pulse rates the actuator's electromagnetic ringing produces an audible buzz that may be a worse user experience than the haptic illusion is good. Measure.

---

## Verdict in one paragraph

The MacBook Force Touch trackpad's hardware can do what you want, the macOS private API exposes both ends of the loop you need, and the haptics literature has validated the temporal‑pulse‑by‑velocity texture‑illusion paradigm on single‑actuator devices for two decades. Your project sits in a real research/product gap — Apple patented essentially this idea in 2015 but never shipped it, and no published work demonstrates it on a stock laptop trackpad. The path is: `OpenMultitouchSupport` for input, `MTActuator*` for output (with the close/open quirk), with sandbox off, distributed outside the App Store, accepting that it's single‑finger‑texture only, ~6 discrete pulse flavors, ~125 Hz update rate, ~10–25 ms end‑to‑end latency, ~0.8 mm spatial texture resolution at 100 mm/s. Within those constraints, virtual detents / sandpaper / wood‑grain / fabric / programmable click zones are not just feasible — they're the obvious next experiments.

When you're ready to move to design, the first step I'd recommend is the empirical‑measurement battery above, since several of the architectural choices (event‑driven vs. polled rendering loop; one Swift `OpenMultitouchSupport` consumer vs. raw C; whether to use a separate haptic dispatch thread) hinge on numbers that aren't in any document.
