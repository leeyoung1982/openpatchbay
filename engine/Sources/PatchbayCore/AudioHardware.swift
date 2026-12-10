import CoreAudio
import Foundation

/// Text whose wording and inserted values are kept apart: logs print it in
/// English, the app looks the wording up in its string tables.
public struct Message: ExpressibleByStringInterpolation, Equatable, CustomStringConvertible {
    /// The English wording, with `%@` where each value goes.
    public var format: String
    public var arguments: [String]

    public struct StringInterpolation: StringInterpolationProtocol {
        var format = ""
        var arguments: [String] = []

        public init(literalCapacity: Int, interpolationCount: Int) {}

        public mutating func appendLiteral(_ literal: String) {
            format += literal.replacingOccurrences(of: "%", with: "%%")
        }

        public mutating func appendInterpolation<T>(_ value: T) {
            format += "%@"
            arguments.append("\(value)")
        }
    }

    public init(stringLiteral value: String) {
        format = value.replacingOccurrences(of: "%", with: "%%")
        arguments = []
    }

    public init(stringInterpolation: StringInterpolation) {
        format = stringInterpolation.format
        arguments = stringInterpolation.arguments
    }

    /// Text that has no translation, such as a system error.
    public init(verbatim text: String) {
        format = "%@"
        arguments = [text]
    }

    public var description: String { String(format: format, arguments: arguments) }

    public func localized(in bundle: Bundle = .main) -> String {
        String(format: bundle.localizedString(forKey: format, value: format, table: nil), arguments: arguments)
    }
}

public struct AudioError: Error, CustomStringConvertible {
    public let message: Message
    public var description: String { message.description }
    public init(_ message: Message) { self.message = message }
}

func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr {
        throw AudioError("\(what) failed (error \(status))")
    }
}

public struct AudioDeviceInfo {
    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let inputChannels: Int
    public let outputChannels: Int
    public let sampleRate: Double
}

public enum AudioHardware {
    static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        var addr = address(selector)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check(AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ref), "reading a device name")
        return (ref?.takeRetainedValue() as String?) ?? ""
    }

    static func objectIDs(
        _ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) throws -> [AudioObjectID] {
        var addr = address(selector, scope)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size), "reading a list size")
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        if ids.isEmpty { return [] }
        try check(AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ids), "reading a list")
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Channel count of each buffer the device delivers in one direction.
    static func bufferChannelCounts(
        _ id: AudioObjectID, _ scope: AudioObjectPropertyScope
    ) throws -> [Int] {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size), "reading channel layout size")
        if size == 0 { return [] }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        try check(AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw), "reading channel layout")
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { Int($0.mNumberChannels) }
    }

    static func sampleRate(_ id: AudioObjectID) throws -> Double {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        try check(AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate), "reading sample rate")
        return rate
    }

    /// Asks a device to run at `rate` and waits for it to get there. False when
    /// the device refuses, or something else puts the rate back.
    static func setSampleRate(_ id: AudioObjectID, _ rate: Double) -> Bool {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var wanted = rate
        guard AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float64>.size), &wanted) == noErr
        else { return false }
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 0.1)
            if (try? sampleRate(id)) == rate { return true }
        }
        return false
    }

    static func info(_ id: AudioObjectID) throws -> AudioDeviceInfo {
        AudioDeviceInfo(
            id: id,
            uid: try string(id, kAudioDevicePropertyDeviceUID),
            name: try string(id, kAudioObjectPropertyName),
            inputChannels: try bufferChannelCounts(id, kAudioObjectPropertyScopeInput).reduce(0, +),
            outputChannels: try bufferChannelCounts(id, kAudioObjectPropertyScopeOutput).reduce(0, +),
            sampleRate: try sampleRate(id))
    }

    public static func allDevices() throws -> [AudioDeviceInfo] {
        try objectIDs(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
            .compactMap { try? info($0) }
    }

    public static func device(uid: String) throws -> AudioDeviceInfo? {
        try allDevices().first { $0.uid == uid }
    }

    /// Finds a device by exact UID, exact name, or a unique name fragment (case-insensitive).
    public static func find(_ query: String) throws -> AudioDeviceInfo {
        let devices = try allDevices()
        if let exact = devices.first(where: { $0.uid == query }) { return exact }
        let sameName = devices.filter { $0.name == query }
        if sameName.count == 1 { return sameName[0] }
        let matches = devices.filter { $0.name.localizedCaseInsensitiveContains(query) }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty && sameName.isEmpty {
            throw AudioError("no audio device matches \"\(query)\"")
        }
        let names = (sameName.isEmpty ? matches : sameName).map { "\($0.name) [\($0.uid)]" }
        throw AudioError("\"\(query)\" matches several devices, use the UID: \(names.joined(separator: ", "))")
    }
}

public struct AudioProcessInfo {
    public let id: AudioObjectID
    public let pid: pid_t
    public let bundleID: String
    public let isPlaying: Bool
}

extension AudioHardware {
    /// Every process the system audio service currently knows.
    public static func processes() throws -> [AudioProcessInfo] {
        try objectIDs(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
            .map { id in
                var pid: pid_t = 0
                var size = UInt32(MemoryLayout<pid_t>.size)
                var addr = address(kAudioProcessPropertyPID)
                AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &pid)
                var playing: UInt32 = 0
                size = UInt32(MemoryLayout<UInt32>.size)
                addr = address(kAudioProcessPropertyIsRunningOutput)
                AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &playing)
                return AudioProcessInfo(
                    id: id, pid: pid,
                    bundleID: (try? string(id, kAudioProcessPropertyBundleID)) ?? "",
                    isPlaying: playing != 0)
            }
    }

    /// Audio processes of an app: its own bundle ID and its helpers ("<id>.helper" and the like).
    public static func processObjects(bundleID: String) throws -> [AudioObjectID] {
        try processes()
            .filter { matches(processBundleID: $0.bundleID, app: bundleID) }
            .map(\.id)
            .sorted()
    }

    static func matches(processBundleID: String, app: String) -> Bool {
        processBundleID == app || processBundleID.hasPrefix(app + ".")
    }

    public static func defaultInputUID() -> String? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr
        else { return nil }
        return try? string(id, kAudioDevicePropertyDeviceUID)
    }

    public static func defaultOutputSampleRate() throws -> Double {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id),
                  "finding the default output device")
        return try sampleRate(id)
    }
}
