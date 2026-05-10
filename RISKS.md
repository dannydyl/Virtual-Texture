# Risk Assessment — Private API Use for Personal Prototype

Scope: this project runs on the author's own MacBook as a haptics research prototype. Not App Store, not distributed, not commercial. This document is the practical engineering risk read, not a generic security disclaimer.

## TL;DR

Safe by any reasonable engineering standard. No SIP changes, no kexts, no system-file edits, no firmware work, no root. Plain userspace app + TCC Input Monitoring permission. The Taptic Engine has no documented failure mode from software-driven actuation, and Apple's own driver fires it at higher cumulative volume during normal click use than this prototype will. Real risks are: (a) code breakage on future macOS releases when the private API moves, (b) audible buzz from the actuator at high pulse rates, (c) driver wedge requiring a reboot. None are scary.

## 1. What "private API" actually means here

People conflate four very different risk classes under "private API." Only two apply to this project.

| Risk class | Applies? |
|---|---|
| **Unsupported, may break across macOS releases** | ✅ Yes. ABI can change. Mitigation: `dlopen` + `dlsym` so a missing symbol fails soft. Track record: stable since ~2008, HapticKey/mactic still work on current macOS. |
| **Dangerous to OS or hardware** | ❌ No. Userland code calling a system framework. Worst case: process crash or framework error return. Cannot brick the machine. |
| **App Store prohibited** | ✅ Yes — irrelevant for personal use. |
| **Requires disabling security protections** | ❌ **No.** SIP stays on. Hardened runtime optional. AMFI fine. Only TCC Input Monitoring required (one click, one time). |

The two that apply ("may break in future" and "can't ship on App Store") are entirely livable for a research prototype.

## 2. Userland-only path: confirmed feasible

| Constraint | Status |
|---|---|
| Normal userspace | ✅ HapticKey, mactic, MTMR, OpenMultitouchSupport, TrackWeight all run as ordinary apps. |
| `dlopen`/`dlsym` private framework loading | ✅ Recommended; also handles arm64e PAC quirk. |
| No SIP changes | ✅ Confirmed across every reference repo. |
| No privileged/root access | ✅ Runs as user. TCC permission only. |
| No kext / DriverKit / IOKit driver writing | ✅ Acting as a *client* of `AppleMultitouchDevice`, not a driver author. |

Edge note: some private `IOHIDEventSystemClient` paths have been getting locked down in recent macOS releases. **Not needed here.** `MTActuator*` and `MTRegisterContactFrameCallback` work from a normal app with Input Monitoring granted.

## 3. Safest architecture for this scope

```
Plain Swift/AppKit (or SwiftUI) app
├── Input:  Kyome22/OpenMultitouchSupport  ← already does the dlopen
├── Output: thin C/ObjC bridge to MTActuator*  ← copy from HapticKey
├── Synthesis: pure Swift, position+velocity → pulse-event stream
├── Code signing: ad-hoc (codesign --sign -)
├── Hardened runtime: off (avoids entitlement headaches)
├── Sandbox: off
└── Run from Xcode against own user account
```

No daemon needed during prototyping. No installer. No special entitlements. Reboot fixes anything wedged.

### Belt-and-suspenders safety rails (recommended, not required)

- **Gate haptics on active touch.** If `numTouches == 0`, never fire. Should fall out naturally from a position-keyed renderer; enforce as an invariant.
- **Cap sustained duty cycle.** E.g., refuse to fire more than 500 pulses in any rolling 5-second window. Kills runaway-bug scenarios cheaply.
- **Bail on repeated `IOReturn` errors.** If `MTActuatorActuate` returns non-success twice in a row, close the handle and back off rather than hammering.
- **Stop the loop on app suspend / sleep notifications.** Driver state across sleep/wake transitions is uncharted.

## 4. Hardware-risk reality check on the Taptic Engine

- **What it is.** Linear electromagnetic actuator: copper coils, ferrous mass on springs, driven in-plane. Mechanically simple and robust.
- **Apple's own usage profile.** Fires on every click and every Force Click stage transition during normal use — ~10⁴–10⁵ actuations/day for heavy users. Specced for laptop lifetime.
- **Typical LRA cycle life.** Industry-standard LRAs rated 10⁸–10⁹ cycles. Apple doesn't publish theirs; design isn't materially different.
- **Worst-case prototype load.** Sustained 100 Hz × 8 h/day × 365 days ≈ 10⁹ cycles/year — upper bound of typical LRA life, and won't actually happen because synthesis is gated on touch (real duty cycle = minutes/day, not hours).
- **Thermal.** Coils warm under sustained drive. Firmware has thermal throttling. mactic's high-rate experiments report no thermal failures. Don't loop at full rate with no touch present.
- **Documented destruction-by-software cases.** Zero known. Community has been pulse-bombing these since 2015.
- **Plausible *temporary* weirdness modes.** Driver confusion (flat/weak clicks until reboot). Force calibration drift (resolves with idle pad). Audible electromagnetic buzz at high pulse rates (unpleasant, not damaging). All recoverable, none permanent.

**One-line summary:** the Taptic Engine is more durable than the rest of the laptop.

## 5. What to actually avoid

- ❌ **Kexts.** Need Reduced Security on Apple Silicon, deprecated, real bricking potential. Not needed here.
- ❌ **DriverKit drivers.** Overkill, entitlement provisioning. Userland MTActuator path is sufficient.
- ❌ **Always-on synthesis loops.** Don't fire haptics when no finger is on the pad. Not dangerous — just pointless and rude to the actuator.
- ❌ **Multiple processes opening the actuator simultaneously.** Undefined behavior, races on the close/open quirk. Use a singleton owner.
- ❌ **High-rate actuation across sleep/wake/lid transitions.** Stop loop on suspend/sleep notifications.
- ❌ **Bypassing TCC.** Just grant Input Monitoring when asked.

## 6. Breakage-not-danger risks (what will actually go wrong)

1. **macOS update breaks the code.** Symbol renamed, struct shifted, undocumented arg behavior changed. Mitigation: `dlopen` everything, fail soft, version-gate. Will happen at least once across major macOS versions.
2. **Audible buzz at high pulse rates.** Sometimes worse than the haptic illusion is good. Real UX constraint.
3. **Driver wedge requiring reboot.** Rare, harmless, annoying during dev.
4. **Single-shot handle quirk biting in some new way.** Recent macOS versions vary; HapticKey-style close/open per pulse is the safe default.
5. **TCC permission "stuck" after rebuild.** New bundle ID may require re-granting. Trivial.

None of these touches the OS or hardware in a way that needs cleanup beyond a reboot.

## Bottom line

For a personal research project on the author's own MacBook: go ahead. Risk profile is "userland app that may need a recompile after a macOS update and may want a reboot if the driver wedges." The scary parts of the "private API" reputation (SIP off, kexts, hardware bricking) come from a totally different category of work that this project is explicitly not doing.
