# Phase 4: Monitor Outputs and Pass-Thru Implementation Plan

**Goal:** A virtual device's sound can also be sent to one or more hardware outputs; an app that plays into a virtual device is heard by apps that read from it, with or without the engine running.

**Architecture:** A monitor is a `Route` in the other direction: the virtual device's input (which carries everything that reaches the device, engine sources and Pass-Thru apps alike) is the source, a hardware output is the destination, and the hardware is the clock master with drift compensation on the virtual device. Pass-Thru needs no new code: every Patchbay device is already a loopback inside the driver with mixing enabled, so this phase only verifies and documents it. The driver is not changed, so no reinstall.

**Spec:** `docs/development/specs/2026-11-29-patchbay-design.md` (phase 4).

## Global Constraints

- Config: `DeviceConfig.monitors: [MonitorConfig]`, default empty. `MonitorConfig { device: String, wires: [WireConfig] }`; a wire's `from` is a channel of the virtual device, `to` a channel of the hardware output.
- A monitor's device must not be one of the config's own virtual devices (no digital feedback loop).
- The hardware output must run at the virtual device's rate, otherwise a clear error and retry (no pitch shift).
- A device without sources takes the rate of its first monitor.
- No driver change; nothing in this phase needs sudo.

## Review Focus

- Monitor hardware unplugged or its rate changed → route stops and retries.
- Virtual device recreated (source rate change) → monitor route reconnects.
- Monitor wire to a channel the hardware does not have → clear error naming the wire.
- Monitor pointing at a virtual device from the config → rejected.
- Not covered by automation: audible check on real speakers (acoustic feedback is the user's to manage, as with any monitor).

## Tasks

1. `MonitorConfig`, `DeviceConfig.monitors`, validation; tests `testDecodesMonitor`, `testMonitorsDefaultToEmpty`, `testRejectsMonitorWireBeyondDeviceChannels`; example config gains a monitor.
2. `Route.init(source:destUID:wires:clockIsDest:)`: with `clockIsDest` the destination is the aggregate's main sub-device and the source is drift-compensated; also watch the destination's sample rate.
3. Runner: one route per monitor, `monitoring A -> B` log line; `syncDevices` falls back to the first monitor's rate.
4. `selftest`: second wiring pass with `clockIsDest: true` (tone → device A → monitor route → device B).
5. Real machine: `selftest` under a watchdog; a temporary silent device monitored to SSL 12 to confirm the hardware-clocked aggregate starts; README.
