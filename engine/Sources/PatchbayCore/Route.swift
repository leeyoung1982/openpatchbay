import CoreAudio
import Foundation

/// Carries channels of one source into a virtual device.
///
/// A hardware source is joined with the destination in a private aggregate
/// device, the source as clock master and drift compensation on the
/// destination. An app source is a process tap joined with the destination,
/// which is then the clock master. Either way one IO callback sees both sides.
///
/// With `clockIsDest` the roles of a hardware route are swapped: the source is
/// a virtual device and the destination, a hardware output, is the clock master.
public final class Route {
    public enum Source {
        case device(uid: String)
        /// The mixed-down stereo output of these audio process objects.
        case app(name: String, processes: [AudioObjectID], mute: Bool)
    }

    public let source: Source
    public let destUID: String
    public let wires: [Wire]
    public let clockIsDest: Bool

    /// Level of what is being sent to the destination.
    public let meter = LevelMeter()

    /// Called once, off the realtime thread, when the route stops because a device went away.
    public var onStopped: ((Message) -> Void)?

    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var io: DeviceIO?
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private let queue = DispatchQueue(label: "local.patchbay.route")
    private var stopped = false

    public init(source: Source, destUID: String, wires: [Wire], clockIsDest: Bool = false) {
        self.source = source
        self.destUID = destUID
        self.wires = wires
        self.clockIsDest = clockIsDest
    }

    public convenience init(sourceUID: String, destUID: String, wires: [Wire]) {
        self.init(source: .device(uid: sourceUID), destUID: destUID, wires: wires)
    }

    deinit {
        teardown()
    }

    public func start() throws {
        guard let dest = try AudioHardware.device(uid: destUID) else {
            throw AudioError("destination device \(destUID) does not exist")
        }
        guard dest.outputChannels > 0 else {
            throw AudioError("\(dest.name) has no outputs")
        }
        do {
            switch source {
            case let .device(uid):
                try startDevice(uid: uid, dest: dest)
            case let .app(name, processes, mute):
                try startApp(name: name, processes: processes, mute: mute, dest: dest)
            }
            watch(dest.id, kAudioDevicePropertyDeviceIsAlive, reason: "\(dest.name) was removed")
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

    private static var lastRateChange: [String: Date] = [:]

    private func startDevice(uid: String, dest: AudioDeviceInfo) throws {
        guard var source = try AudioHardware.device(uid: uid) else {
            throw AudioError("source device \(uid) is not connected")
        }
        // A hardware input feeding a Patchbay device is put at that device's rate
        // (an interface can come back from a reconnect at another one). At most
        // once in 30 seconds, so as not to fight whatever else sets its rate.
        if !clockIsDest, source.sampleRate != dest.sampleRate,
           Route.lastRateChange[uid].map({ Date().timeIntervalSince($0) > 30 }) ?? true {
            Route.lastRateChange[uid] = Date()
            if AudioHardware.setSampleRate(source.id, dest.sampleRate) {
                source = try AudioHardware.device(uid: uid) ?? source
            }
        }
        guard source.inputChannels > 0 else {
            throw AudioError("\(source.name) has no inputs")
        }
        guard source.sampleRate == dest.sampleRate else {
            throw AudioError(
                "\(source.name) runs at \(Int(source.sampleRate)) Hz but \(dest.name) is \(Int(dest.sampleRate)) Hz")
        }
        let matrix = try MixMatrix(
            sourceChannels: source.inputChannels, destChannels: dest.outputChannels, wires: wires)

        try createAggregate(
            [
                kAudioAggregateDeviceMainSubDeviceKey: clockIsDest ? dest.uid : source.uid,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: source.uid, kAudioSubDeviceDriftCompensationKey: clockIsDest ? 1 : 0],
                    [kAudioSubDeviceUIDKey: dest.uid, kAudioSubDeviceDriftCompensationKey: clockIsDest ? 0 : 1],
                ],
            ],
            wantIn: source.inputChannels + dest.inputChannels,
            wantOut: source.outputChannels + dest.outputChannels,
            what: "joining \(source.name) and \(dest.name)")
        // Sub-devices appear in list order: the source's channels first, then the destination's.
        try startIO(matrix: matrix, firstSourceSlot: 0, firstDestSlot: source.outputChannels)

        watch(source.id, kAudioDevicePropertyDeviceIsAlive, reason: "\(source.name) was disconnected")
        // The destination has one fixed rate, so the route must be rebuilt at the new one.
        watch(source.id, kAudioDevicePropertyNominalSampleRate,
              reason: "\(source.name) changed sample rate")
        if clockIsDest {
            watch(dest.id, kAudioDevicePropertyNominalSampleRate, reason: "\(dest.name) changed sample rate")
        }
    }

    private func startApp(name: String, processes: [AudioObjectID], mute: Bool, dest: AudioDeviceInfo) throws {
        let tap = CATapDescription(stereoMixdownOfProcesses: processes)
        tap.uuid = UUID()
        tap.isPrivate = true
        tap.muteBehavior = mute ? .mutedWhenTapped : .unmuted
        try check(AudioHardwareCreateProcessTap(tap, &tapID), "capturing the sound of \(name)")

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioHardware.address(kAudioTapPropertyFormat)
        try check(AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &format),
                  "reading the audio format of \(name)")
        guard format.mSampleRate == dest.sampleRate else {
            throw AudioError(
                "\(name) plays at \(Int(format.mSampleRate)) Hz but \(dest.name) is \(Int(dest.sampleRate)) Hz")
        }
        let channels = Int(format.mChannelsPerFrame)
        let matrix = try MixMatrix(
            sourceChannels: channels, destChannels: dest.outputChannels, wires: wires)

        try createAggregate(
            [
                kAudioAggregateDeviceMainSubDeviceKey: dest.uid,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: dest.uid]],
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: tap.uuid.uuidString, kAudioSubTapDriftCompensationKey: true],
                ],
            ],
            wantIn: dest.inputChannels + channels,
            wantOut: dest.outputChannels,
            what: "joining \(name) and \(dest.name)")
        // The tap's channels come after the destination's own inputs.
        try startIO(matrix: matrix, firstSourceSlot: dest.inputChannels, firstDestSlot: 0)
    }

    private func createAggregate(_ members: [String: Any], wantIn: Int, wantOut: Int, what: String) throws {
        var description = members
        description[kAudioAggregateDeviceNameKey] = "Patchbay Route"
        description[kAudioAggregateDeviceUIDKey] = "local.patchbay.route." + UUID().uuidString
        description[kAudioAggregateDeviceIsPrivateKey] = 1
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID), what)

        // The aggregate takes a moment to pick up its members.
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

    private func startIO(matrix: MixMatrix, firstSourceSlot: Int, firstDestSlot: Int) throws {
        let inSlots = channelSlots(bufferChannelCounts:
            try AudioHardware.bufferChannelCounts(aggregateID, kAudioObjectPropertyScopeInput))
        let outSlots = channelSlots(bufferChannelCounts:
            try AudioHardware.bufferChannelCounts(aggregateID, kAudioObjectPropertyScopeOutput))

        let srcCount = matrix.sourceChannels
        let dstCount = matrix.destChannels
        let srcSlots = UnsafeMutablePointer<ChannelSlot>.allocate(capacity: srcCount)
        let dstSlots = UnsafeMutablePointer<ChannelSlot>.allocate(capacity: dstCount)
        for c in 0..<srcCount { srcSlots[c] = inSlots[firstSourceSlot + c] }
        for c in 0..<dstCount { dstSlots[c] = outSlots[firstDestSlot + c] }

        let srcRefs = UnsafeMutablePointer<ChannelRef>.allocate(capacity: srcCount)
        let dstRefs = UnsafeMutablePointer<ChannelRef>.allocate(capacity: dstCount)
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
            for c in 0..<dstCount {
                meter.add(dstRefs[c].samples, stride: dstRefs[c].stride, frames: frames)
            }
        }
        try io?.start()
    }

    private func watch(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, reason: Message) {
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
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }
}
