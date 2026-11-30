# Phase 2: Config File and Channel Wiring Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `patchbay run` reads one config file that lists the virtual devices and, for each, which hardware channels feed which of its channels at what gain, and keeps all of it running.

**Architecture:** A `Config` value type in `PatchbayCore` (JSON, validated on load). The CLI's `run` makes the driver's device list match the config, then keeps one `Route` per (device, source) alive, retrying every 2 s. Several sources into one device need no new mixing code: each `Route` is its own client of the virtual device and the HAL sums clients.

**Tech Stack:** Swift 5.9 package in `engine/`, XCTest, Core Audio HAL.

**Spec:** `docs/superpowers/specs/2026-11-29-patchbay-design.md` (phase 2). Dynamic devices and persistence already shipped in v0.1.0.

## Global Constraints

- Config path: `~/Library/Application Support/Patchbay/config.json`; `--config <path>` overrides.
- Channel numbers in the config are 1-based; gains are in dB.
- Device channels 1–16; sample rates 44100, 48000, 96000 only.
- The config is the whole truth for the device list: a virtual device not in the config is removed when `run` starts.
- Never touch Loopback's driver or devices, or SSL 360 settings.
- No allocation, locks or printing on the IO thread.

## Review Focus

- A wire whose `to` exceeds the device's channels → rejected at load with the device name and wire in the message.
- A wire whose `from` exceeds the source's channels → clear error once the source is present, not silence.
- Source named in the config is not connected at start → `run` keeps going for the other sources and picks this one up when it appears.
- Two devices with the same UID, or an empty name → rejected at load.
- Gain of 0 dB must be bit-exact pass-through (gain factor exactly 1).

---

### Task 1: Config type

**Files:**
- Create: `engine/Sources/PatchbayCore/Config.swift`
- Test: `engine/Tests/PatchbayCoreTests/ConfigTests.swift`

**Interfaces:**
- Produces:
  - `struct WireConfig: Codable, Equatable { var from: Int; var to: Int; var gainDB: Double }` — `gainDB` defaults to 0 when absent; `var wire: Wire` (zero-based, linear gain).
  - `struct SourceConfig: Codable, Equatable { var device: String; var wires: [WireConfig] }` — `device` is a UID, name or unique name fragment.
  - `struct DeviceConfig: Codable, Equatable { var uid: String; var name: String; var channels: Int; var sources: [SourceConfig] }` — `channels` defaults to 2, `sources` to `[]`.
  - `struct Config: Codable, Equatable { var devices: [DeviceConfig] }` with `static var defaultPath: String`, `static func load(_ path: String) throws -> Config` (decodes then validates), `func validate() throws`, `static let example: String`.

- [ ] Tests: `DecodesWithDefaults`, `ZeroDBIsUnityGain` (`WireConfig(from: 1, to: 2, gainDB: 0).wire == Wire(sourceChannel: 0, destChannel: 1, gain: 1)`), `MinusSixDBHalves` (gain within 0.001 of 0.501), `RejectsDuplicateUID`, `RejectsWireBeyondDeviceChannels`, `RejectsChannelZero`, `ExampleIsValid`.
- [ ] Implement; `swift test` passes.
- [ ] Commit.

### Task 2: `run` driven by the config

**Files:**
- Modify: `engine/Sources/patchbay/main.swift` (`run`, usage)

**Interfaces:**
- Consumes: `Config.load`, `Route`, `DriverControl`.
- Produces: `patchbay run [--config PATH]`. The `--source/--channel/--dest` form is removed.

Each device's sample rate follows its first connected source when that rate is supported; otherwise it keeps its current rate (48000 for a new device).

- [ ] Implement.
- [ ] Extend `selftest`: two temporary devices A and B, tone (amplitude 0.7) into A, `Route` A→B with one wire 1→1 at gain 0.5; B's input, metered over both channels, has RMS 0.175 ± 0.03.
- [ ] Run `patchbay selftest` → PASS.
- [ ] Commit.

### Task 3: Real devices

- [ ] Write the user's config: device `58A Mono (Patchbay)` (existing UID), source `SSL 12`, wires 1→1 and 1→2 at 0 dB.
- [ ] Stop the phase 1 route process, start `patchbay run`, check `patchbay meter "58A Mono (Patchbay)"` shows the SSL 12 noise floor, not digital silence.
- [ ] Update README with install steps and the config format. Commit, push.
