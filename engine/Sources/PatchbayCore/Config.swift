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

public struct SourceConfig: Codable, Equatable {
    /// UID, name, or unique name fragment of an input device.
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

    public init(uid: String, name: String, channels: Int = 2, sources: [SourceConfig] = []) {
        self.uid = uid
        self.name = name
        self.channels = channels
        self.sources = sources
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uid = try c.decode(String.self, forKey: .uid)
        name = try c.decode(String.self, forKey: .name)
        channels = try c.decodeIfPresent(Int.self, forKey: .channels) ?? 2
        sources = try c.decodeIfPresent([SourceConfig].self, forKey: .sources) ?? []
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
              "device": "SSL 12",
              "wires": [
                { "from": 1, "to": 1 },
                { "from": 1, "to": 2, "gainDB": -3 }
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

    public func validate() throws {
        if Set(devices.map(\.uid)).count != devices.count {
            throw AudioError("two devices in the config share the same UID")
        }
        for device in devices {
            try VirtualDevice(uid: device.uid, name: device.name, channels: device.channels).validate()
            for source in device.sources {
                if source.device.isEmpty {
                    throw AudioError("\(device.name): a source has no device")
                }
                for wire in source.wires {
                    let label = "\(device.name): wire \(wire.from) -> \(wire.to) from \(source.device)"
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
        }
    }
}
