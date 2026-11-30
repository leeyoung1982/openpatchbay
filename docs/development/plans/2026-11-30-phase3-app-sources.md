# Phase 3: App Sources Implementation Plan

**Goal:** A source in the config can be an app (by bundle identifier); its sound is captured and wired into a virtual device like a hardware input.

**Architecture:** `Route` takes a `Source`: `.device(uid:)` as before, or `.app(name:processes:mute:)`, which creates a Core Audio process tap (stereo mix-down of the app's audio processes) and joins it with the destination in a private aggregate device whose clock master is the destination. The runner polls the app's process set every 2 s and rebuilds the route when it changes.

**Spec:** `docs/development/specs/2026-11-29-patchbay-design.md` (phase 3).

## Findings from the spike (these drove the design)

- A tap created by a bare command-line tool started from another app's shell delivers silence: the capture permission is attributed to the launching app. The engine therefore also ships as `build/Patchbay.app` (bundle id `local.patchbay.app`, `NSAudioCaptureUsageDescription`, `NSMicrophoneUsageDescription`, `LSUIElement`), started with `open`. This is the first piece of phase 5 pulled forward.
- In the aggregate, the tap's 2 channels come after the destination's own input channels.
- Ad-hoc signing ties the permission grant to one build; a rebuild asks again.

## Global Constraints

- `"app"` is a bundle identifier; a process matches when its bundle id equals it or starts with it plus `.`.
- A source has exactly one of `device` / `app`; `mute` only with `app`; app wires use `from` 1–2.
- Tap rate must equal the destination's rate, otherwise a clear error (no silent pitch shift).

## Review Focus

- App not running at start → route waits and connects when it launches.
- App quits and relaunches → route reconnects (verified with a test tone app).
- App with helper processes (browsers) → helpers captured too; `ChromeCanary` must not match `Chrome`.
- Launched with no arguments inside the bundle → runs with the default config and logs to `~/Library/Logs/Patchbay/patchbay.log`.
- Not yet covered: an app whose output device runs at a different rate than the default output.

## Tasks (done)

1. `AudioHardware.processes()`, `processObjects(bundleID:)`, `defaultOutputSampleRate()`; test `testAppMatchesItsHelpersOnly`.
2. `SourceConfig` gains `app`, `mute`; validation; tests `testDecodesAppSource`, `testRejectsSourceWithBothOrNeither`, `testRejectsAppWireBeyondStereo`.
3. `Route.Source`, tap + aggregate path.
4. Runner: app sources, process-set polling; `patchbay apps`.
5. `engine/Info.plist`, `scripts/build.sh` assembles and signs `build/Patchbay.app`.
