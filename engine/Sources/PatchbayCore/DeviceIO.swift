import CoreAudio
import Foundation

/// Where one device channel lives inside the buffers of an IO cycle.
struct ChannelSlot {
    var buffer: Int
    var offset: Int
    var stride: Int
}

func channelSlots(bufferChannelCounts: [Int]) -> [ChannelSlot] {
    var slots: [ChannelSlot] = []
    for (buffer, count) in bufferChannelCounts.enumerated() {
        for offset in 0..<count {
            slots.append(ChannelSlot(buffer: buffer, offset: offset, stride: count))
        }
    }
    return slots
}

/// An IO callback registered on one device.
public final class DeviceIO {
    public let deviceID: AudioObjectID
    private var procID: AudioDeviceIOProcID?
    private var running = false

    /// `block` runs on the realtime IO thread: no allocation, locks or printing.
    public init(deviceID: AudioObjectID, block: @escaping AudioDeviceIOBlock) throws {
        self.deviceID = deviceID
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil, block),
                  "registering an IO callback")
    }

    public func start() throws {
        guard !running else { return }
        try check(AudioDeviceStart(deviceID, procID), "starting audio IO")
        running = true
    }

    public func stop() {
        if running {
            AudioDeviceStop(deviceID, procID)
            running = false
        }
    }

    deinit {
        stop()
        if let procID {
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }
    }
}

/// Peak and RMS of everything passed to `add` since the last `take`.
/// `add` is realtime-safe; an occasional lost sample at a `take` boundary is acceptable for metering.
public final class LevelMeter {
    private let sumSquares = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    private let count = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    private let peak = UnsafeMutablePointer<Float>.allocate(capacity: 1)

    public init() {
        sumSquares.initialize(to: 0)
        count.initialize(to: 0)
        peak.initialize(to: 0)
    }

    deinit {
        sumSquares.deallocate()
        count.deallocate()
        peak.deallocate()
    }

    @inline(__always)
    public func add(_ samples: UnsafePointer<Float>, stride: Int, frames: Int) {
        var p = samples
        var sum = 0.0
        var localPeak = peak.pointee
        for _ in 0..<frames {
            let v = p.pointee
            sum += Double(v) * Double(v)
            localPeak = max(localPeak, abs(v))
            p += stride
        }
        sumSquares.pointee += sum
        count.pointee += frames
        peak.pointee = localPeak
    }

    public func take() -> (rms: Double, peak: Float, frames: Int) {
        let n = count.pointee
        let result = (n > 0 ? (sumSquares.pointee / Double(n)).squareRoot() : 0, peak.pointee, n)
        sumSquares.pointee = 0
        count.pointee = 0
        peak.pointee = 0
        return result
    }
}

public enum Probe {
    /// Meters every input buffer of a device into `meter` (all channels together).
    public static func inputMeter(deviceID: AudioObjectID, meter: LevelMeter) throws -> DeviceIO {
        try DeviceIO(deviceID: deviceID) { _, input, _, output, _ in
            let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            for buffer in inList {
                guard let data = buffer.mData, buffer.mNumberChannels > 0 else { continue }
                let samples = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                meter.add(data.assumingMemoryBound(to: Float.self), stride: 1, frames: samples)
            }
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
        }
    }

    /// Plays a sine on every output channel of a device.
    public static func sineOutput(
        deviceID: AudioObjectID, sampleRate: Double, frequency: Double = 1000, amplitude: Float = 0.7
    ) throws -> DeviceIO {
        let phase = UnsafeMutablePointer<Double>.allocate(capacity: 1)
        phase.initialize(to: 0)
        let step = 2 * Double.pi * frequency / sampleRate
        return try DeviceIO(deviceID: deviceID) { _, _, _, output, _ in
            var endPhase = phase.pointee
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                guard let data = buffer.mData, buffer.mNumberChannels > 0 else { continue }
                let channels = Int(buffer.mNumberChannels)
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                let out = data.assumingMemoryBound(to: Float.self)
                var ph = phase.pointee
                for frame in 0..<frames {
                    let v = Float(sin(ph)) * amplitude
                    for ch in 0..<channels { out[frame * channels + ch] = v }
                    ph += step
                }
                endPhase = ph
            }
            phase.pointee = endPhase.truncatingRemainder(dividingBy: 2 * Double.pi)
        }
    }
}
