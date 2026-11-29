import CoreAudio
import Foundation

/// A virtual device as the driver knows it.
public struct VirtualDevice: Codable, Equatable {
    public var uid: String
    public var name: String
    public var channels: Int
    public var sampleRate: Int

    public init(uid: String, name: String, channels: Int = 2, sampleRate: Int = 48000) {
        self.uid = uid
        self.name = name
        self.channels = channels
        self.sampleRate = sampleRate
    }

    public static let supportedSampleRates = [44100, 48000, 96000]

    public func validate() throws {
        if uid.isEmpty || uid.contains("\t") || uid.contains("\n") {
            throw AudioError("device UID must be non-empty and contain no tabs or line breaks")
        }
        if name.isEmpty || name.contains("\t") || name.contains("\n") {
            throw AudioError("device name must be non-empty and contain no tabs or line breaks")
        }
        if !(1...16).contains(channels) {
            throw AudioError("channel count must be between 1 and 16, got \(channels)")
        }
        if !Self.supportedSampleRates.contains(sampleRate) {
            throw AudioError("sample rate must be 44100, 48000 or 96000, got \(sampleRate)")
        }
    }
}

/// Text form shared with the driver: one device per line, tab-separated.
public enum DeviceListCodec {
    public static func encode(_ devices: [VirtualDevice]) -> String {
        devices.map { "\($0.uid)\t\($0.name)\t\($0.channels)\t\($0.sampleRate)\n" }.joined()
    }

    public static func decode(_ text: String) -> [VirtualDevice] {
        text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 4, let channels = Int(f[2]), let rate = Int(f[3]) else { return nil }
            return VirtualDevice(uid: f[0], name: f[1], channels: channels, sampleRate: rate)
        }
    }
}

public enum DriverControl {
    public static let bundleID = "local.patchbay.driver"
    static let deviceListSelector: AudioObjectPropertySelector = 0x7062_646C  // 'pbdl'

    /// The driver's plugin object, or nil when the driver is not loaded.
    public static func pluginID() throws -> AudioObjectID? {
        var addr = AudioHardware.address(kAudioHardwarePropertyTranslateBundleIDToPlugIn)
        var bundle = bundleID as CFString
        var plugin = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &bundle) {
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &addr,
                UInt32(MemoryLayout<CFString>.size), $0, &size, &plugin)
        }
        try check(status, "looking up the Patchbay driver")
        return plugin == kAudioObjectUnknown ? nil : plugin
    }

    static func requirePlugin() throws -> AudioObjectID {
        guard let plugin = try pluginID() else {
            throw AudioError("the Patchbay driver is not loaded; run: sudo scripts/install.sh")
        }
        return plugin
    }

    public static func devices() throws -> [VirtualDevice] {
        let plugin = try requirePlugin()
        var addr = AudioHardware.address(deviceListSelector)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check(AudioObjectGetPropertyData(plugin, &addr, 0, nil, &size, &ref),
                  "reading the virtual device list")
        return DeviceListCodec.decode((ref?.takeRetainedValue() as String?) ?? "")
    }

    /// Replaces the whole list. The driver applies it shortly after this returns.
    public static func setDevices(_ devices: [VirtualDevice]) throws {
        try devices.forEach { try $0.validate() }
        if Set(devices.map(\.uid)).count != devices.count {
            throw AudioError("two virtual devices share the same UID")
        }
        let plugin = try requirePlugin()
        var addr = AudioHardware.address(deviceListSelector)
        var text = DeviceListCodec.encode(devices) as CFString
        let status = withUnsafeMutablePointer(to: &text) {
            AudioObjectSetPropertyData(
                plugin, &addr, 0, nil, UInt32(MemoryLayout<CFString>.size), $0)
        }
        try check(status, "writing the virtual device list")
    }

    /// Waits until the system shows (or no longer shows) the device.
    public static func waitForDevice(uid: String, present: Bool, timeout: TimeInterval = 5) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (try AudioHardware.device(uid: uid) != nil) == present { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw AudioError("device \(uid) did not \(present ? "appear" : "disappear") within \(Int(timeout)) s")
    }
}
