import CoreAudio
import Foundation

/// Carries channels of one hardware input device into a virtual device.
///
/// The two devices are joined in a private aggregate device with the source as
/// clock master and drift compensation on the destination, so one IO callback
/// sees both and the system keeps them in sync.
public final class Route {
    public let sourceUID: String
    public let destUID: String
    public let wires: [Wire]

    /// Level of what is being sent to the destination.
    public let meter = LevelMeter()

    /// Called once, off the realtime thread, when the route stops because a device went away.
    public var onStopped: ((String) -> Void)?

    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var io: DeviceIO?
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private let queue = DispatchQueue(label: "local.patchbay.route")
    private var stopped = false

    private var srcRefs: UnsafeMutablePointer<ChannelRef>?
    private var dstRefs: UnsafeMutablePointer<ChannelRef>?

    public init(sourceUID: String, destUID: String, wires: [Wire]) {
        self.sourceUID = sourceUID
        self.destUID = destUID
        self.wires = wires
    }

    deinit {
        teardown()
    }

    public func start() throws {
        guard let source = try AudioHardware.device(uid: sourceUID) else {
            throw AudioError("source device \(sourceUID) is not connected")
        }
        guard let dest = try AudioHardware.device(uid: destUID) else {
            throw AudioError("destination device \(destUID) does not exist")
        }
        guard source.inputChannels > 0 else {
            throw AudioError("\(source.name) has no inputs")
        }
        guard dest.outputChannels > 0 else {
            throw AudioError("\(dest.name) has no outputs")
        }
        guard source.sampleRate == dest.sampleRate else {
            throw AudioError("\(source.name) runs at \(Int(source.sampleRate)) Hz but "
                + "\(dest.name) is \(Int(dest.sampleRate)) Hz")
        }

        let matrix = try MixMatrix(
            sourceChannels: source.inputChannels, destChannels: dest.outputChannels, wires: wires)

        do {
            try createAggregate(source: source, dest: dest)
            try startIO(source: source, dest: dest, matrix: matrix)
            watch(source.id, kAudioDevicePropertyDeviceIsAlive, reason: "\(source.name) was disconnected")
            watch(dest.id, kAudioDevicePropertyDeviceIsAlive, reason: "\(dest.name) was removed")
            // The destination has one fixed rate, so the route must be rebuilt at the new one.
            watch(source.id, kAudioDevicePropertyNominalSampleRate,
                  reason: "\(source.name) changed sample rate")
            watch(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyServiceRestarted,
                  reason: "the system audio service restarted")
        } catch {
            teardown()
            throw error
        }
    }

    public func stop() {
        queue.sync { stopped = true }
        teardown()
    }

    private func createAggregate(source: AudioDeviceInfo, dest: AudioDeviceInfo) throws {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Patchbay Route",
            kAudioAggregateDeviceUIDKey: "local.patchbay.route." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceMainSubDeviceKey: source.uid,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: source.uid],
                [kAudioSubDeviceUIDKey: dest.uid, kAudioSubDeviceDriftCompensationKey: 1],
            ],
        ]
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID),
                  "joining \(source.name) and \(dest.name)")

        // The aggregate takes a moment to pick up its sub-devices.
        let wantIn = source.inputChannels + dest.inputChannels
        let wantOut = source.outputChannels + dest.outputChannels
        let deadline = Date().addingTimeInterval(3)
        while true {
            let haveIn = try AudioHardware.bufferChannelCounts(aggregateID, kAudioObjectPropertyScopeInput).reduce(0, +)
            let haveOut = try AudioHardware.bufferChannelCounts(aggregateID, kAudioObjectPropertyScopeOutput).reduce(0, +)
            if haveIn == wantIn && haveOut == wantOut { return }
            if Date() > deadline {
                throw AudioError("joined device has \(haveIn) in / \(haveOut) out, expected \(wantIn) / \(wantOut)")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func startIO(source: AudioDeviceInfo, dest: AudioDeviceInfo, matrix: MixMatrix) throws {
        // Sub-devices appear in list order: source channels first, then the destination's.
        let inSlots = channelSlots(bufferChannelCounts:
            try AudioHardware.bufferChannelCounts(aggregateID, kAudioObjectPropertyScopeInput))
        let outSlots = channelSlots(bufferChannelCounts:
            try AudioHardware.bufferChannelCounts(aggregateID, kAudioObjectPropertyScopeOutput))

        let srcCount = source.inputChannels
        let dstCount = dest.outputChannels
        let srcSlots = UnsafeMutablePointer<ChannelSlot>.allocate(capacity: srcCount)
        let dstSlots = UnsafeMutablePointer<ChannelSlot>.allocate(capacity: dstCount)
        for c in 0..<srcCount { srcSlots[c] = inSlots[c] }
        for c in 0..<dstCount { dstSlots[c] = outSlots[source.outputChannels + c] }

        let srcRefs = UnsafeMutablePointer<ChannelRef>.allocate(capacity: srcCount)
        let dstRefs = UnsafeMutablePointer<ChannelRef>.allocate(capacity: dstCount)
        self.srcRefs = srcRefs
        self.dstRefs = dstRefs

        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        scratch.initialize(to: 0)
        let meter = self.meter

        io = try DeviceIO(deviceID: aggregateID) { _, input, _, output, _ in
            let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            let outList = UnsafeMutableAudioBufferListPointer(output)

            for buffer in outList {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }

            var frames = Int.max
            for c in 0..<srcCount {
                let slot = srcSlots[c]
                guard slot.buffer < inList.count, let data = inList[slot.buffer].mData else { return }
                frames = min(frames, Int(inList[slot.buffer].mDataByteSize) / (MemoryLayout<Float>.size * slot.stride))
                srcRefs[c] = ChannelRef(
                    samples: data.assumingMemoryBound(to: Float.self) + slot.offset, stride: slot.stride)
            }
            for c in 0..<dstCount {
                let slot = dstSlots[c]
                guard slot.buffer < outList.count, let data = outList[slot.buffer].mData else { return }
                frames = min(frames, Int(outList[slot.buffer].mDataByteSize) / (MemoryLayout<Float>.size * slot.stride))
                dstRefs[c] = ChannelRef(
                    samples: data.assumingMemoryBound(to: Float.self) + slot.offset, stride: slot.stride)
            }
            guard frames != Int.max, frames > 0 else { return }

            matrix.mix(source: srcRefs, dest: dstRefs, frames: frames)
            meter.add(dstRefs[0].samples, stride: dstRefs[0].stride, frames: frames)
        }
        try io?.start()
    }

    private func watch(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, reason: String) {
        var addr = AudioHardware.address(selector)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, !self.stopped else { return }
            if selector == kAudioDevicePropertyDeviceIsAlive {
                var alive: UInt32 = 1
                var size = UInt32(MemoryLayout<UInt32>.size)
                var a = AudioHardware.address(selector)
                if AudioObjectGetPropertyData(object, &a, 0, nil, &size, &alive) == noErr, alive != 0 {
                    return
                }
            }
            self.stopped = true
            self.teardown()
            self.onStopped?(reason)
        }
        if AudioObjectAddPropertyListenerBlock(object, &addr, queue, block) == noErr {
            listeners.append((object, addr, block))
        }
    }

    private func teardown() {
        for (object, addr, block) in listeners {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(object, &a, queue, block)
        }
        listeners = []
        io?.stop()
        io = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
    }
}
