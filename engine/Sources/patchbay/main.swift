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
  patchbay run --source <device> --channel N --dest <device>
                                                   send one input channel to every channel of a virtual device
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
    try DriverControl.setDevices(before)
    try DriverControl.waitForDevice(uid: uid, present: false)
    if !ok { exit(1) }
    print("PASS")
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

func run(_ args: [String]) throws {
    guard let sourceQuery = option("--source", in: args),
          let destQuery = option("--dest", in: args),
          let channel = Int(option("--channel", in: args) ?? "")
    else { fail("run needs --source, --channel and --dest") }

    setvbuf(stdout, nil, _IOLBF, 0)
    var current: Route?
    var announcedWaiting = false
    let lock = NSLock()

    signal(SIGINT, SIG_IGN)
    let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    sigint.setEventHandler {
        lock.lock(); current?.stop(); lock.unlock()
        print("\nstopped")
        exit(0)
    }
    sigint.resume()

    while true {
        lock.lock()
        let running = current != nil
        lock.unlock()

        if !running {
            do {
                let source = try AudioHardware.find(sourceQuery)
                var dest = try AudioHardware.find(destQuery)

                // A virtual device has one fixed rate; follow the hardware.
                if dest.sampleRate != source.sampleRate,
                   var devices = try? DriverControl.devices(),
                   let i = devices.firstIndex(where: { $0.uid == dest.uid }) {
                    devices[i].sampleRate = Int(source.sampleRate)
                    try DriverControl.setDevices(devices)
                    Thread.sleep(forTimeInterval: 1)
                    try DriverControl.waitForDevice(uid: dest.uid, present: true)
                    dest = try AudioHardware.find(dest.uid)
                    print("\(dest.name) switched to \(Int(dest.sampleRate)) Hz to follow \(source.name)")
                }

                let wires = (0..<dest.outputChannels).map {
                    Wire(sourceChannel: channel - 1, destChannel: $0)
                }
                let route = Route(sourceUID: source.uid, destUID: dest.uid, wires: wires)
                route.onStopped = { reason in
                    print("route stopped: \(reason); will retry")
                    lock.lock(); current = nil; lock.unlock()
                }
                try route.start()
                lock.lock(); current = route; lock.unlock()
                announcedWaiting = false
                print("routing \(source.name) input \(channel) -> \(dest.name) at \(Int(source.sampleRate)) Hz (Ctrl-C to stop)")
            } catch let error as MixError {
                fail(error.description)
            } catch {
                if !announcedWaiting {
                    print("waiting: \(error)")
                    announcedWaiting = true
                }
            }
        }

        Thread.sleep(forTimeInterval: 2)
        lock.lock()
        if let route = current, isatty(STDOUT_FILENO) != 0 {
            let l = route.meter.take()
            print("level: peak \(db(Double(l.peak)))", terminator: "\r")
            fflush(stdout)
        }
        lock.unlock()
    }
}

let args = Array(CommandLine.arguments.dropFirst())
do {
    switch args.first {
    case "status": try status()
    case "list": try list()
    case "add": try add(Array(args.dropFirst()))
    case "remove": try remove(Array(args.dropFirst()))
    case "selftest": try selftest()
    case "meter": try meter(Array(args.dropFirst()))
    case "run": try run(Array(args.dropFirst()))
    default:
        print(usage)
        exit(args.isEmpty ? 0 : 1)
    }
} catch {
    fail("\(error)")
}
