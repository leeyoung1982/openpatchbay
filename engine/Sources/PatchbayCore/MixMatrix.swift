import Foundation

public struct Wire: Codable, Equatable {
    public var sourceChannel: Int
    public var destChannel: Int
    public var gain: Float

    public init(sourceChannel: Int, destChannel: Int, gain: Float = 1) {
        self.sourceChannel = sourceChannel
        self.destChannel = destChannel
        self.gain = gain
    }
}

public enum MixError: Error, Equatable, CustomStringConvertible {
    case channelOutOfRange(wire: Wire, sourceChannels: Int, destChannels: Int)

    public var description: String {
        switch self {
        case let .channelOutOfRange(wire, sources, dests):
            return "wire \(wire.sourceChannel + 1) -> \(wire.destChannel + 1) is out of range: "
                + "the source has \(sources) channel(s) and the destination has \(dests)"
        }
    }
}

/// One channel inside an audio buffer: first sample and distance between samples.
public struct ChannelRef {
    public var samples: UnsafeMutablePointer<Float>
    public var stride: Int

    public init(samples: UnsafeMutablePointer<Float>, stride: Int) {
        self.samples = samples
        self.stride = stride
    }
}

/// Channel numbers are zero-based.
public struct MixMatrix {
    public let sourceChannels: Int
    public let destChannels: Int
    private let wires: ContiguousArray<Wire>

    public init(sourceChannels: Int, destChannels: Int, wires: [Wire]) throws {
        for wire in wires {
            guard (0..<sourceChannels).contains(wire.sourceChannel),
                  (0..<destChannels).contains(wire.destChannel)
            else {
                throw MixError.channelOutOfRange(
                    wire: wire, sourceChannels: sourceChannels, destChannels: destChannels)
            }
        }
        self.sourceChannels = sourceChannels
        self.destChannels = destChannels
        self.wires = ContiguousArray(wires)
    }

    /// Adds every wire's signal into `dest`. The caller clears `dest` first.
    /// Does not allocate; safe on a realtime thread.
    public func mix(source: UnsafePointer<ChannelRef>, dest: UnsafePointer<ChannelRef>, frames: Int) {
        for wire in wires {
            let src = source[wire.sourceChannel]
            let dst = dest[wire.destChannel]
            var s = src.samples
            var d = dst.samples
            for _ in 0..<frames {
                d.pointee += s.pointee * wire.gain
                s += src.stride
                d += dst.stride
            }
        }
    }
}
