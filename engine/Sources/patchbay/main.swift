import CoreAudio
import Foundation
import PatchbayCore

let usage = """
usage:
  patchbay status                                  driver state and its virtual devices
  patchbay list                                    every audio device on this Mac
  patchbay add <name> [--channels N] [--rate HZ] [--uid UID]
  patchbay remove <uid or name>
  patchbay selftest                                loop a tone through a temporary virtual device
  patchbay meter <device> [seconds]                show the input level of a device
  patchbay run [--config PATH]                     create the devices in the config and keep their wiring running
  patchbay example                                 print an example config
  patchbay apps                                    apps that can be used as a source, by bundle identifier
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
    exit(1)
}

func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func db(_ value: Double) -> String {
    value <= 0.000_001 ? "-inf dB" : String(format: "%6.1f dB", 20 * log10(value))
}

func status() throws {
    guard try DriverControl.pluginID() != nil else {
        print("driver: NOT LOADED")
        return
    }
    print("driver: loaded")
    let devices = try DriverControl.devices()
    if devices.isEmpty { print("virtual devices: none") }
    for d in devices {
        print("  \(d.name)  [\(d.uid)]  \(d.channels) ch, \(d.sampleRate) Hz")
    }
}

func list() throws {
    for d in try AudioHardware.allDevices() {
        print("\(d.name)  [\(d.uid)]  in \(d.inputChannels), out \(d.outputChannels), \(Int(d.sampleRate)) Hz")
    }
}

func add(_ args: [String]) throws {
    guard let name = args.first, !name.hasPrefix("--") else { fail("add needs a device name") }
    guard let channels = Int(option("--channels", in: args) ?? "2"),
          let rate = Int(option("--rate", in: args) ?? "48000")
    else { fail("--channels and --rate must be numbers") }
    let uid = option("--uid", in: args) ?? "local.patchbay.device." + UUID().uuidString
    var devices = try DriverControl.devices()
    if devices.contains(where: { $0.uid == uid }) { fail("a virtual device with UID \(uid) already exists") }
    devices.append(VirtualDevice(uid: uid, name: name, channels: channels, sampleRate: rate))
    try DriverControl.setDevices(devices)
    try DriverControl.waitForDevice(uid: uid, present: true)
    print("added \(name)  [\(uid)]")
}

func remove(_ args: [String]) throws {
    guard let query = args.first else { fail("remove needs a UID or name") }
    var devices = try DriverControl.devices()
    let matches = devices.filter { $0.uid == query || $0.name == query }
    guard matches.count == 1 else {
        fail(matches.isEmpty ? "no virtual device matches \"\(query)\""
                             : "several virtual devices are named \"\(query)\", use the UID")
    }
    devices.removeAll { $0.uid == matches[0].uid }
    try DriverControl.setDevices(devices)
    try DriverControl.waitForDevice(uid: matches[0].uid, present: false)
    print("removed \(matches[0].name)")
}

func selftest() throws {
    let uid = "local.patchbay.selftest"
    let spec = VirtualDevice(uid: uid, name: "Patchbay Selftest", channels: 2, sampleRate: 48000)
    let before = try DriverControl.devices().filter { $0.uid != uid }
    try DriverControl.setDevices(before + [spec])
    defer {
        try? DriverControl.setDevices(before)
    }
    try DriverControl.waitForDevice(uid: uid, present: true)
    guard let device = try AudioHardware.device(uid: uid) else { fail("selftest device vanished") }
    guard device.inputChannels == 2, device.outputChannels == 2 else {
        fail("selftest device has \(device.inputChannels) in / \(device.outputChannels) out, expected 2 / 2")
    }

    let meterA = LevelMeter(), meterB = LevelMeter()
    let readerA = try Probe.inputMeter(deviceID: device.id, meter: meterA)
    let readerB = try Probe.inputMeter(deviceID: device.id, meter: meterB)
    let tone = try Probe.sineOutput(deviceID: device.id, sampleRate: device.sampleRate)
    try readerA.start()
    try readerB.start()
    try tone.start()

    Thread.sleep(forTimeInterval: 0.5)
    _ = meterA.take(); _ = meterB.take()
    Thread.sleep(forTimeInterval: 1.5)
    let a = meterA.take(), b = meterB.take()

    tone.stop()
    Thread.sleep(forTimeInterval: 0.3)
    _ = meterB.take()
    Thread.sleep(forTimeInterval: 0.5)
    let silent = meterB.take()
    readerA.stop()
    readerB.stop()

    print(String(format: "reader A rms %.3f, reader B rms %.3f (expect about 0.495), after tone stops %.5f",
                 a.rms, b.rms, silent.rms))
    var ok = true
    if !(0.3...0.8).contains(a.rms) || !(0.3...0.8).contains(b.rms) {
        print("FAIL: tone did not come back on both readers")
        ok = false
    }
    if silent.frames == 0 || silent.rms >= 0.001 {
        print("FAIL: input is not silent after the writer stopped")
        ok = false
    }
    if try !wiringSelftest(before: before + [spec], sourceUID: uid, clockIsDest: false) { ok = false }
    if try !wiringSelftest(before: before + [spec], sourceUID: uid, clockIsDest: true) { ok = false }
    try inUseSelftest(before: before, spec: spec)
    try DriverControl.setDevices(before)
    try DriverControl.waitForDevice(uid: uid, present: false)
    if !ok { exit(1) }
    print("PASS")
}

/// Tone into one virtual device, a Route with a single half-gain wire into a second one.
/// With `clockIsDest` the route is built the way a monitor output is.
func wiringSelftest(before: [VirtualDevice], sourceUID: String, clockIsDest: Bool) throws -> Bool {
    let destUID = "local.patchbay.selftest.dest"
    try DriverControl.setDevices(before + [
        VirtualDevice(uid: destUID, name: "Patchbay Selftest Dest", channels: 2, sampleRate: 48000),
    ])
    try DriverControl.waitForDevice(uid: destUID, present: true)
    guard let source = try AudioHardware.device(uid: sourceUID),
          let dest = try AudioHardware.device(uid: destUID)
    else { fail("selftest devices vanished") }

    let level = LevelMeter()
    let reader = try Probe.inputMeter(deviceID: dest.id, meter: level)
    let tone = try Probe.sineOutput(deviceID: source.id, sampleRate: source.sampleRate)
    let route = Route(source: .device(uid: sourceUID), destUID: destUID,
                      wires: [Wire(sourceChannel: 0, destChannel: 0, gain: 0.5)], clockIsDest: clockIsDest)
    try reader.start()
    try tone.start()
    try route.start()
    Thread.sleep(forTimeInterval: 1)
    _ = level.take()
    Thread.sleep(forTimeInterval: 1.5)
    let result = level.take()
    route.stop()
    tone.stop()
    reader.stop()

    print(String(format: "\(clockIsDest ? "monitor" : "wiring"): rms %.3f (expect about 0.175)", result.rms))
    if abs(result.rms - 0.175) > 0.03 {
        print("FAIL: one half-gain wire did not arrive at the expected level")
        return false
    }
    return true
}

/// Recreates a device at another rate, then removes it, while a client is still
/// doing IO on it. A driver that handles this badly hangs the audio service, so
/// run selftest under a timeout.
func inUseSelftest(before: [VirtualDevice], spec: VirtualDevice) throws {
    guard let device = try AudioHardware.device(uid: spec.uid) else { fail("selftest device vanished") }
    let reader = try Probe.inputMeter(deviceID: device.id, meter: LevelMeter())
    try reader.start()
    Thread.sleep(forTimeInterval: 0.5)

    var changed = spec
    changed.sampleRate = 44100
    try DriverControl.setDevices(before + [changed])
    Thread.sleep(forTimeInterval: 1)
    try DriverControl.waitForDevice(uid: spec.uid, present: true)
    guard let recreated = try AudioHardware.device(uid: spec.uid), recreated.sampleRate == 44100 else {
        fail("device did not come back at 44100 Hz")
    }
    let second = try Probe.inputMeter(deviceID: recreated.id, meter: LevelMeter())
    try second.start()
    Thread.sleep(forTimeInterval: 0.5)
    try DriverControl.setDevices(before)
    try DriverControl.waitForDevice(uid: spec.uid, present: false)
    reader.stop()
    second.stop()
    _ = try DriverControl.devices()
    print("in-use: device recreated and removed while a client was reading it")
}

func apps() throws {
    for p in try AudioHardware.processes().sorted(by: { $0.bundleID < $1.bundleID }) where !p.bundleID.isEmpty {
        print("\(p.isPlaying ? "playing" : "       ")  \(p.bundleID)  (pid \(p.pid))")
    }
}

func meter(_ args: [String]) throws {
    guard let query = args.first else { fail("meter needs a device") }
    let seconds = args.count > 1 ? (Double(args[1]) ?? 10) : 10
    let device = try AudioHardware.find(query)
    guard device.inputChannels > 0 else { fail("\(device.name) has no inputs") }
    let level = LevelMeter()
    let io = try Probe.inputMeter(deviceID: device.id, meter: level)
    try io.start()
    print("metering \(device.name) for \(Int(seconds)) s")
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        Thread.sleep(forTimeInterval: 0.5)
        let l = level.take()
        print("peak \(db(Double(l.peak)))   rms \(db(l.rms))")
    }
    io.stop()
}

/// Makes the driver's device list match the config. A device follows the sample
/// rate of its first connected source, or without sources its first connected
/// monitor; otherwise it keeps the rate it has.
func syncDevices(_ config: Config) throws {
    let existing = try DriverControl.devices()
    let wanted = config.devices.map { device -> VirtualDevice in
        var rate = existing.first { $0.uid == device.uid }?.sampleRate ?? 48000
        let rates = device.sources.isEmpty
            ? device.monitors.map { try? AudioHardware.find($0.device).sampleRate }
            // An app plays at the rate of the output device, normally the default one.
            : device.sources.map { source in
                source.device.map { try? AudioHardware.find($0).sampleRate }
                    ?? (try? AudioHardware.defaultOutputSampleRate())
            }
        if let found = rates.compactMap({ $0 }).first,
           VirtualDevice.supportedSampleRates.contains(Int(found)) {
            rate = Int(found)
        }
        return VirtualDevice(uid: device.uid, name: device.name, channels: device.channels, sampleRate: rate)
    }
    if wanted == existing { return }
    try DriverControl.setDevices(wanted)
    Thread.sleep(forTimeInterval: 1)
    for device in wanted {
        try DriverControl.waitForDevice(uid: device.uid, present: true)
    }
    for device in existing where !wanted.contains(where: { $0.uid == device.uid }) {
        print("removed \(device.name): not in the config")
    }
}

func run(_ args: [String]) throws {
    let path = option("--config", in: args) ?? Config.defaultPath
    let config = try Config.load(path)

    /// `source` indexes the device's sources, or its monitors when `monitor` is set.
    struct Key: Hashable {
        var device: Int
        var source: Int
        var monitor = false
    }
    var keys: [Key] = []
    for (d, device) in config.devices.enumerated() {
        for s in device.sources.indices { keys.append(Key(device: d, source: s)) }
        for m in device.monitors.indices { keys.append(Key(device: d, source: m, monitor: true)) }
    }

    setvbuf(stdout, nil, _IOLBF, 0)
    var routes: [Key: Route] = [:]
    var lastProblem: [Key: String] = [:]
    var tapped: [Key: [AudioObjectID]] = [:]
    let lock = NSLock()

    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let signals = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler {
            lock.lock(); routes.values.forEach { $0.stop() }; lock.unlock()
            print("\nstopped")
            exit(0)
        }
        source.resume()
        return source
    }
    _ = signals

    print("config: \(path)")
    while true {
        lock.lock()
        let missing = keys.filter { routes[$0] == nil }
        lock.unlock()

        if !missing.isEmpty {
            do {
                try syncDevices(config)
            } catch {
                print("waiting: \(error)")
                Thread.sleep(forTimeInterval: 2)
                continue
            }
        }

        for key in missing where key.monitor {
            let device = config.devices[key.device]
            let monitor = device.monitors[key.source]
            do {
                let output = try AudioHardware.find(monitor.device)
                if config.devices.contains(where: { $0.uid == output.uid }) {
                    throw AudioError("a monitor must be a hardware output, not a Patchbay device")
                }
                let route = Route(source: .device(uid: device.uid), destUID: output.uid,
                                  wires: monitor.wires.map(\.wire), clockIsDest: true)
                route.onStopped = { reason in
                    print("\(device.name) -> \(output.name) stopped: \(reason); will retry")
                    lock.lock(); routes[key] = nil; lock.unlock()
                }
                try route.start()
                lock.lock(); routes[key] = route; lock.unlock()
                lastProblem[key] = nil
                print("monitoring \(device.name) -> \(output.name), \(monitor.wires.count) wire(s)")
            } catch {
                let problem = "\(device.name) -> \(monitor.device): \(error)"
                if lastProblem[key] != problem {
                    print("waiting: \(problem)")
                    lastProblem[key] = problem
                }
            }
        }

        for key in missing where !key.monitor {
            let device = config.devices[key.device]
            let sourceConfig = device.sources[key.source]
            do {
                let source: Route.Source
                let name: String
                var rate = ""
                if let query = sourceConfig.device {
                    let found = try AudioHardware.find(query)
                    source = .device(uid: found.uid)
                    name = found.name
                    rate = " at \(Int(found.sampleRate)) Hz"
                } else {
                    let app = sourceConfig.app ?? ""
                    let processes = try AudioHardware.processObjects(bundleID: app)
                    if processes.isEmpty { throw AudioError("the app is not running") }
                    source = .app(name: app, processes: processes, mute: sourceConfig.mute)
                    name = app
                    tapped[key] = processes
                }
                let route = Route(source: source, destUID: device.uid, wires: sourceConfig.wires.map(\.wire))
                route.onStopped = { reason in
                    print("\(name) -> \(device.name) stopped: \(reason); will retry")
                    lock.lock(); routes[key] = nil; lock.unlock()
                }
                try route.start()
                lock.lock(); routes[key] = route; lock.unlock()
                lastProblem[key] = nil
                print("routing \(name) -> \(device.name)\(rate), \(sourceConfig.wires.count) wire(s)")
            } catch {
                let problem = "\(sourceConfig.label) -> \(device.name): \(error)"
                if lastProblem[key] != problem {
                    print("waiting: \(problem)")
                    lastProblem[key] = problem
                }
            }
        }

        Thread.sleep(forTimeInterval: 2)

        // An app's audio processes come and go (helpers, relaunches); follow them.
        for key in keys where !key.monitor {
            guard let app = config.devices[key.device].sources[key.source].app else { continue }
            lock.lock()
            let route = routes[key]
            lock.unlock()
            guard let route, let now = try? AudioHardware.processObjects(bundleID: app),
                  now != tapped[key]
            else { continue }
            route.stop()
            lock.lock(); routes[key] = nil; lock.unlock()
            print("\(app): its audio processes changed; reconnecting")
        }
    }
}

var args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty && Bundle.main.bundlePath.hasSuffix(".app") {
    let logs = NSHomeDirectory() + "/Library/Logs/Patchbay"
    try? FileManager.default.createDirectory(atPath: logs, withIntermediateDirectories: true)
    freopen(logs + "/patchbay.log", "a", stdout)
    freopen(logs + "/patchbay.log", "a", stderr)
    print("--- started \(Date())")
    args = ["run"]
}
do {
    switch args.first {
    case "status": try status()
    case "list": try list()
    case "add": try add(Array(args.dropFirst()))
    case "remove": try remove(Array(args.dropFirst()))
    case "selftest": try selftest()
    case "meter": try meter(Array(args.dropFirst()))
    case "run": try run(Array(args.dropFirst()))
    case "apps": try apps()
    case "example": print(Config.example); print("\ndefault location: \(Config.defaultPath)")
    default:
        print(usage)
        exit(args.isEmpty ? 0 : 1)
    }
} catch {
    fail("\(error)")
}
