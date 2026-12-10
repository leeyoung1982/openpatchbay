import Foundation

/// One connection from a source channel to a device channel. Channels are 1-based.
public struct WireConfig: Codable, Equatable {
    public var from: Int
    public var to: Int
    public var gainDB: Double

    public init(from: Int, to: Int, gainDB: Double = 0) {
        self.from = from
        self.to = to
        self.gainDB = gainDB
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = try c.decode(Int.self, forKey: .from)
        to = try c.decode(Int.self, forKey: .to)
        gainDB = try c.decodeIfPresent(Double.self, forKey: .gainDB) ?? 0
    }

    public var wire: Wire {
        Wire(sourceChannel: from - 1, destChannel: to - 1,
             gain: gainDB == 0 ? 1 : Float(pow(10, gainDB / 20)))
    }
}

/// One source feeding a device: a hardware input (`device`) or the sound of an app (`app`).
public struct SourceConfig: Codable, Equatable {
    /// UID, name, or unique name fragment of an input device.
    public var device: String?
    /// Bundle identifier of an app, for example "com.apple.Music".
    public var app: String?
    /// App sources only: silence the app on the speakers while it is being captured.
    public var mute: Bool
    public var wires: [WireConfig]

    public init(device: String, wires: [WireConfig]) {
        self.device = device
        self.app = nil
        self.mute = false
        self.wires = wires
    }

    public init(app: String, mute: Bool = false, wires: [WireConfig]) {
        self.device = nil
        self.app = app
        self.mute = mute
        self.wires = wires
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decodeIfPresent(String.self, forKey: .device)
        app = try c.decodeIfPresent(String.self, forKey: .app)
        mute = try c.decodeIfPresent(Bool.self, forKey: .mute) ?? false
        wires = try c.decode([WireConfig].self, forKey: .wires)
    }

    public var label: String { device ?? app ?? "" }
}

/// A hardware output that also plays what reaches the device.
/// A wire's `from` is a channel of the virtual device, `to` a channel of the output.
public struct MonitorConfig: Codable, Equatable {
    /// UID, name, or unique name fragment of an output device.
    public var device: String
    public var wires: [WireConfig]

    public init(device: String, wires: [WireConfig]) {
        self.device = device
        self.wires = wires
    }
}

public struct DeviceConfig: Codable, Equatable {
    public var uid: String
    public var name: String
    public var channels: Int
    public var sources: [SourceConfig]
    public var monitors: [MonitorConfig]
    /// A disabled device is not created and none of its wiring runs.
    public var enabled: Bool
    /// A fixed sample rate in Hz. Without one the device follows its first source.
    public var sampleRate: Int?

    public init(uid: String, name: String, channels: Int = 2, sources: [SourceConfig] = [],
                monitors: [MonitorConfig] = [], enabled: Bool = true, sampleRate: Int? = nil) {
        self.enabled = enabled
        self.sampleRate = sampleRate
        self.uid = uid
        self.name = name
        self.channels = channels
        self.sources = sources
        self.monitors = monitors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uid = try c.decode(String.self, forKey: .uid)
        name = try c.decode(String.self, forKey: .name)
        channels = try c.decodeIfPresent(Int.self, forKey: .channels) ?? 2
        sources = try c.decodeIfPresent([SourceConfig].self, forKey: .sources) ?? []
        monitors = try c.decodeIfPresent([MonitorConfig].self, forKey: .monitors) ?? []
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        sampleRate = try c.decodeIfPresent(Int.self, forKey: .sampleRate)
    }
}

public struct Config: Codable, Equatable {
    public var devices: [DeviceConfig]

    public init(devices: [DeviceConfig]) {
        self.devices = devices
    }

    public static var defaultPath: String {
        NSHomeDirectory() + "/Library/Application Support/Patchbay/config.json"
    }

    public static let example = """
    {
      "devices": [
        {
          "uid": "local.patchbay.device.mic",
          "name": "My Mic",
          "channels": 2,
          "sources": [
            {
              "device": "USB Audio Interface",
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
          ]
        }
      ]
    }
    """

    public static func load(_ path: String) throws -> Config {
        guard let data = FileManager.default.contents(atPath: path) else {
            throw AudioError("no config file at \(path)")
        }
        let config: Config
        do {
            config = try JSONDecoder().decode(Config.self, from: data)
        } catch {
            throw AudioError("\(path) is not a valid config: \(error)")
        }
        try config.validate()
        return config
    }

    public func save(_ path: String) throws {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try encoder.encode(self).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    public func validate() throws {
        if Set(devices.map(\.uid)).count != devices.count {
            throw AudioError("two devices in the config share the same UID")
        }
        for device in devices {
            try VirtualDevice(uid: device.uid, name: device.name, channels: device.channels,
                              sampleRate: device.sampleRate ?? 48000).validate()
            for source in device.sources {
                let named = [source.device, source.app].compactMap { $0 }
                if named.count != 1 || named[0].isEmpty {
                    throw AudioError("\(device.name): each source needs exactly one of \"device\" or \"app\"")
                }
                if source.mute && source.app == nil {
                    throw AudioError("\(device.name): \"mute\" only applies to app sources")
                }
                for wire in source.wires {
                    let label = "\(device.name): wire \(wire.from) -> \(wire.to) from \(source.label)"
                    if source.app != nil && wire.from > 2 {
                        throw AudioError("\(label): an app source has 2 channels")
                    }
                    if wire.from < 1 {
                        throw AudioError("\(label): channels start at 1")
                    }
                    if !(1...device.channels).contains(wire.to) {
                        throw AudioError("\(label): the device has \(device.channels) channel(s)")
                    }
                    if !wire.gainDB.isFinite || wire.gainDB > 24 {
                        throw AudioError("\(label): gain must be at most +24 dB")
                    }
                }
            }
            for monitor in device.monitors {
                if monitor.device.isEmpty {
                    throw AudioError("\(device.name): each monitor needs a \"device\"")
                }
                for wire in monitor.wires {
                    let label = "\(device.name): monitor wire \(wire.from) -> \(wire.to) to \(monitor.device)"
                    if !(1...device.channels).contains(wire.from) {
                        throw AudioError("\(label): the device has \(device.channels) channel(s)")
                    }
                    if wire.to < 1 {
                        throw AudioError("\(label): channels start at 1")
                    }
                    if !wire.gainDB.isFinite || wire.gainDB > 24 {
                        throw AudioError("\(label): gain must be at most +24 dB")
                    }
                }
            }
        }
    }
}
