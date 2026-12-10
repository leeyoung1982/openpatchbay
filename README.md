<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/butea-readme-banner-dark.png">
  <img alt="Butea Studio" src="docs/brand/butea-readme-banner-light.png" width="100%">
</picture>

# OpenPatchbay

OpenPatchbay was called Patchbay until v0.6.0. The driver, the command-line tool and the folders it uses keep the name Patchbay, so existing settings carry over. `install-app.sh` replaces an app installed as `/Applications/Patchbay.app`.

[中文说明](README.zh-CN.md)

A virtual audio patching tool for macOS, crafted by Butea Studio. It combines hardware input channels and the sound of individual apps into named virtual devices that meeting and recording software can use as a microphone.

Typical use: take input 1 of a 16-input USB interface, present it as a stereo "microphone" for a video-call app, mix in the sound of a music player, and listen to the result on headphones, while a DAW keeps recording the interface directly.

## Read this first

- **Build it yourself.** There is no signed, notarized download. You compile the driver and the app on your own Mac and install the driver with your admin password.
- **It installs a system audio driver.** A faulty audio driver can disturb sound for the whole Mac. Two scripts get you out: `sudo scripts/recover.sh` restarts the audio service, `sudo scripts/uninstall.sh` removes the driver.
- **macOS only.** Windows and Linux are not supported and not planned: the driver, the engine and the app are all built on macOS-only frameworks.
- **Supported versions**: built for macOS 14.4 or later (process taps need it), so macOS 14.4+ (Sonoma), 15 (Sequoia) and 26 (Tahoe) are expected to work. Only macOS 26 on Apple silicon with Xcode 27 has actually been tested; older versions in that range and Intel Macs are untried. macOS 14.3 and earlier cannot run it.
- See [Known limitations](#known-limitations) before relying on it.

## What it does

- Virtual devices you can create, rename, resize (1 to 16 channels) and delete at runtime, without a password and without interrupting other devices. They survive restarts.
- Sources: any channel of any hardware input; the sound of any running app, optionally silenced on the speakers while captured.
- Wires from any source channel to any device channel, each with its own gain.
- Monitors: send what reaches a virtual device to hardware outputs as well.
- Pass-Thru: an app that plays into a virtual device is heard by apps that read from it, even when OpenPatchbay is not running.
- A menu bar app with a wiring window; changes apply immediately and unchanged wires keep playing.
- Recovers by itself when a device is unplugged, a sample rate changes, or a captured app quits and relaunches.
- Interface in English, Simplified Chinese, Traditional Chinese and Japanese, following the system language (or the language set for the app in System Settings). The log file is always English. To add a language, copy `engine/Resources/en.lproj`, translate the right-hand sides, and list it in `engine/Info.plist`.

## Install

Requires the Xcode command-line tools and `cmake`.

```bash
scripts/signing-setup.sh
```

```bash
scripts/build.sh
```

```bash
sudo scripts/install.sh
```

```bash
scripts/install-app.sh
```

- `signing-setup.sh` is optional but recommended, and needs no password. It creates a self-signed code-signing certificate in its own keychain under `~/Library/Application Support/Patchbay/signing/` and adds that keychain to your search list. `build.sh` then signs the app with it, so macOS keeps the permissions you granted across rebuilds. Without it the app is ad-hoc signed and macOS asks again after every build.
- `build.sh` fetches [libASPL](https://github.com/gavv/libASPL) v3.1.2, builds the driver and its tests, the command-line tool and `build/app.noindex/OpenPatchbay.app`.
- `install.sh` copies the driver to `/Library/Audio/Plug-Ins/HAL/` and restarts the system audio service; all sound stops for a second or two.
- `install-app.sh` copies the app to `/Applications` and starts it. Run it again after each rebuild.

The first launch asks for microphone access, and for system audio recording when you first add an app as a source. Until such a dialog is answered, the wiring does not start and newly opened audio streams elsewhere on the Mac wait too, so answer it promptly.

To remove everything: `sudo scripts/uninstall.sh`, delete `/Applications/OpenPatchbay.app` and `~/Library/Application Support/Patchbay`, and remove the `patchbay-signing` keychain in Keychain Access if you created it.

## Using the app

OpenPatchbay has no Dock icon. It lives in the menu bar; closing the window leaves the wiring running. The menu bar icon reopens the window, switches devices on and off, sets launch at login, and quits.

The window lists your virtual devices on the left. On the right is the wiring board for the selected device, in three columns: sources, the virtual device, monitors.

- Add sources and monitors with the + next to each heading.
- Drag from the dot on the right of a source channel to the dot on the left of a device channel to connect them. Drag from the dot on the right of a device channel to a monitor output to listen to it.
- Click a wire to change its gain or delete it at the bottom of the window.
- Each source and monitor shows a status dot (green: running; orange: waiting, with the reason underneath) and a level bar.
- Renaming a device or changing its channel count makes it disappear briefly and come back.

A new monitor starts without wires, so nothing reaches your speakers until you connect it. Monitoring a microphone through loudspeakers can howl.

The log is at `~/Library/Logs/Patchbay/patchbay.log`.

## Recording a call: notes from use

Setup these come from: a meeting app takes an OpenPatchbay device as its microphone, and a DAW records the audio interface directly (the microphone input on one track, the interface's loopback of computer playback on another).

- **Let the DAW use the interface, not a virtual device.** It then records every input and does not depend on OpenPatchbay running.
- **"They hear me fine" says nothing about your recorded level.** Meeting apps raise a quiet microphone automatically; the DAW records the raw preamp level. Set the preamp on the interface while watching the DAW's meter: speech peaking mostly around -18 dBFS, loudest moments under -6 dBFS. Control software for an interface usually changes only the monitor mix, not the recorded level.
- **A voice with wide dynamics will still average low** at a safe peak level. Make up the difference when mixing rather than with more preamp gain.
- **A digital loopback track needs no headroom.** It is a copy of what the apps played, so recording it lower gains nothing; turn it down in the mix. Samples at full scale in it usually left the app that way.
- **Two apps playing into the same loopback are summed** and can clip for real. Lower one of them in its own player, or capture them separately.
- **An app's output volume slider may be greyed out.** That happens when the output device is an interface without computer-controlled volume; use the interface's monitor knob.
- **After deleting a virtual device, an app that had it selected can fail to start audio** (a DAW may report a missing driver and lock its device menus). Quit and reopen that app, then pick a device.

## Config file

The app stores everything in `~/Library/Application Support/Patchbay/config.json`. You can edit it by hand while the app is not running.

```json
{
  "devices": [
    {
      "uid": "local.patchbay.device.mic",
      "name": "My Mic",
      "channels": 2,
      "sources": [
        {
          "device": "USB Interface",
          "wires": [
            { "from": 1, "to": 1 },
            { "from": 1, "to": 2, "gainDB": -3 }
          ]
        },
        {
          "app": "com.apple.Music",
          "mute": false,
          "wires": [
            { "from": 1, "to": 1, "gainDB": -6 },
            { "from": 2, "to": 2, "gainDB": -6 }
          ]
        }
      ],
      "monitors": [
        {
          "device": "MacBook Pro Speakers",
          "wires": [
            { "from": 1, "to": 1 },
            { "from": 2, "to": 2 }
          ]
        }
      ]
    }
  ]
}
```

- A source has either `device` (a hardware input: its UID, its name, or a unique part of its name) or `app` (a bundle identifier). An app's helper processes are captured with it. An app source has 2 channels.
- `mute: true` silences the captured app on the speakers.
- Channels are numbered from 1. `gainDB` defaults to 0 and may be at most +24.
- Several sources into one device are summed.
- In `monitors`, `from` is a channel of the virtual device and `to` a channel of the hardware output.
- `"enabled": false` keeps a device from being created.
- A virtual device runs at the sample rate of its first source (44100, 48000 or 96000 Hz); an app source counts as the default output device's rate; a device without sources follows its first monitor. Hardware at a different rate is reported and waited for, never pitch-shifted.
- `sampleRate` on a device (44100, 48000 or 96000; "采样率" in the app) fixes its rate instead: the device no longer follows anything and is not recreated when a source changes rate. A hardware input feeding it is set to that rate. An app playing at another rate is reported and waited for.
- The config is the complete device list: virtual devices not in it are removed.

## Command-line tool

`engine/.build/release/patchbay`:

| Command | Purpose |
|---|---|
| `status` | Whether the driver is loaded, and its virtual devices |
| `list` | Every audio device on the Mac |
| `apps` | Apps that can be used as a source, by bundle identifier |
| `meter <device> [seconds]` | Input level of a device |
| `selftest` | Loops a tone through temporary virtual devices and checks levels |
| `run [--config PATH]` | Runs a config in the foreground without the app |
| `add`, `remove` | Add or remove a virtual device directly |

Do not use `run` while the app is running. Started from a terminal, app sources may read silence because macOS attributes the capture permission to the terminal.

## How it works

- **Driver** (`driver/`, C++17, libASPL): an AudioServerPlugIn. Each virtual device is a loopback: what clients play into its output comes back on its input through a ring buffer. The device list is a custom property on the plug-in object, set by the app and persisted by the driver.
- **Engine** (`engine/Sources/PatchbayCore`, Swift): one route per source or monitor. A route joins both ends in a private aggregate device, with the hardware as clock master and drift compensation on the other side, and mixes in a single IO callback. App sources use Core Audio process taps.
- **App** (`engine/Sources/PatchbayApp`, SwiftUI): owns the config file and one engine.

Design notes and per-phase plans are in [docs/development](docs/development) (mostly Chinese).

## Known limitations

- The driver's control property does not check who is calling: any process running as you can add or remove OpenPatchbay's virtual devices.
- Renaming a device, changing its channel count, or a source changing sample rate recreates the device under the same UID. Apps using it may need to reselect it.
- Changing a wire or its gain restarts that one source's route, with a short gap in its sound.
- A hardware monitor must run at the virtual device's sample rate; there is no resampling.
- Only 44.1, 48 and 96 kHz; at most 16 channels per device and 32 devices.
- Level meters show the first destination channel only.
- Not verified yet: runs longer than a few minutes under measurement, monitors on devices other than the one it was built with, Pass-Thru with third-party apps.
- No effects, no recording, no notarized build.

## License

The code is [MIT](LICENSE). The Butea Studio name and the oOps artwork (the app icon, the menu bar icon, `engine/Resources/favicon.png` and `docs/brand/`) are not covered by that license; replace them if you publish a modified version. Built on [libASPL](https://github.com/gavv/libASPL) (MIT), which is downloaded at build time and not included in this repository.
