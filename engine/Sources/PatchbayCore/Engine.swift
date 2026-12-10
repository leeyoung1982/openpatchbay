import CoreAudio
import Foundation

/// Keeps the driver's devices and every route of a config running, retrying
/// what cannot start yet. `apply` can be called again at any time with a
/// changed config; routes whose definition did not change keep playing.
public final class Engine {
    /// One source or monitor of one device, by position in the config.
    public struct Link: Hashable {
        public var deviceUID: String
        public var monitor: Bool
        public var index: Int

        public init(deviceUID: String, monitor: Bool, index: Int) {
            self.deviceUID = deviceUID
            self.monitor = monitor
            self.index = index
        }
    }

    public struct Status {
        /// Why the link is not running; nil while it runs.
        public var problem: Message?
        /// Peak level sent since the last snapshot.
        public var peak: Float
    }

    public var log: (String) -> Void = { print($0) }

    private enum Definition: Equatable {
        case source(SourceConfig)
        case monitor(MonitorConfig)
    }

    private let queue = DispatchQueue(label: "local.patchbay.engine")
    private let lock = NSLock()
    // Guarded by `lock`.
    private var routes: [Link: Route] = [:]
    private var problems: [Link: Message] = [:]
    private var syncProblem: Message?
    // Only touched on `queue`.
    private var definitions: [Link: Definition] = [:]
    private var devices: [DeviceConfig] = []
    private var tapped: [Link: [AudioObjectID]] = [:]
    private var needsSync = false
    private var timer: DispatchSourceTimer?

    public init() {}

    public func apply(_ config: Config) {
        queue.async { [weak self] in
            guard let self else { return }
            let devices = config.devices.filter(\.enabled)
            var wanted: [Link: Definition] = [:]
            for device in devices {
                for (i, source) in device.sources.enumerated() {
                    wanted[Link(deviceUID: device.uid, monitor: false, index: i)] = .source(source)
                }
                for (i, monitor) in device.monitors.enumerated() {
                    wanted[Link(deviceUID: device.uid, monitor: true, index: i)] = .monitor(monitor)
                }
            }
            for (link, definition) in self.definitions where wanted[link] != definition {
                self.drop(link)
            }
            self.definitions = wanted
            self.devices = devices
            self.needsSync = true

            if self.timer == nil {
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now() + 2, repeating: 2)
                timer.setEventHandler { [weak self] in self?.tick() }
                timer.resume()
                self.timer = timer
            }
            self.tick()
        }
    }

    /// Stops every route. The driver's devices stay.
    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            for link in definitions.keys { drop(link) }
            definitions = [:]
        }
    }

    /// The state of every link that has been tried so far.
    public func snapshot() -> (links: [Link: Status], problem: Message?) {
        lock.lock()
        defer { lock.unlock() }
        var out: [Link: Status] = [:]
        for (link, problem) in problems { out[link] = Status(problem: problem, peak: 0) }
        for (link, route) in routes { out[link] = Status(problem: nil, peak: route.meter.take().peak) }
        return (out, syncProblem)
    }

    private func drop(_ link: Link) {
        lock.lock()
        let route = routes.removeValue(forKey: link)
        problems[link] = nil
        lock.unlock()
        route?.stop()
        tapped[link] = nil
    }

    private func tick() {
        // An app's audio processes come and go (helpers, relaunches). Only a new
        // process needs a new capture; one that left is simply silent. Dropped
        // here, the link is started again below, in the same pass.
        for (link, processes) in tapped {
            guard case let .source(source) = definitions[link], let app = source.app,
                  let now = try? AudioHardware.processObjects(bundleID: app),
                  now.isEmpty || !Set(now).isSubset(of: processes)
            else { continue }
            drop(link)
            log("\(app): its audio processes changed; reconnecting")
        }

        lock.lock()
        let missing = definitions.keys.filter { routes[$0] == nil }
        lock.unlock()

        if needsSync || !missing.isEmpty {
            do {
                try syncDevices()
                needsSync = false
                setSyncProblem(nil)
            } catch {
                setSyncProblem(Self.message(error))
                return
            }
        }
        for link in missing { start(link) }
    }

    private static func message(_ error: Error) -> Message {
        (error as? AudioError)?.message ?? Message(verbatim: "\(error)")
    }

    private func setSyncProblem(_ problem: Message?) {
        lock.lock()
        let changed = syncProblem != problem
        syncProblem = problem
        lock.unlock()
        if changed, let problem { log("waiting: \(problem)") }
    }

    /// Makes the driver's device list match the config. A device runs at its fixed
    /// sample rate if the config gives one. Otherwise it follows the rate of its
    /// first connected source, or without sources its first connected monitor, and
    /// failing that keeps the rate it has.
    private func syncDevices() throws {
        let existing = try DriverControl.devices()
        let wanted = devices.map { device -> VirtualDevice in
            if let fixed = device.sampleRate {
                return VirtualDevice(uid: device.uid, name: device.name, channels: device.channels, sampleRate: fixed)
            }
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
            log("removed \(device.name): not in the config")
        }
    }

    private func start(_ link: Link) {
        guard let device = devices.first(where: { $0.uid == link.deviceUID }),
              let definition = definitions[link]
        else { return }
        var label = ""
        do {
            let route: Route
            let name: String
            let started: String
            switch definition {
            case let .monitor(monitor):
                label = "\(device.name) -> \(monitor.device)"
                let output = try AudioHardware.find(monitor.device)
                if devices.contains(where: { $0.uid == output.uid }) {
                    throw AudioError("a monitor must be a hardware output, not a Patchbay device")
                }
                route = Route(source: .device(uid: device.uid), destUID: output.uid,
                              wires: monitor.wires.map(\.wire), clockIsDest: true)
                name = "\(device.name) -> \(output.name)"
                started = "monitoring \(name), \(monitor.wires.count) wire(s)"
            case let .source(source):
                label = "\(source.label) -> \(device.name)"
                let wires = source.wires.map(\.wire)
                if let query = source.device {
                    let found = try AudioHardware.find(query)
                    route = Route(source: .device(uid: found.uid), destUID: device.uid, wires: wires)
                    name = "\(found.name) -> \(device.name)"
                    started = "routing \(name), \(wires.count) wire(s)"
                } else {
                    let app = source.app ?? ""
                    let processes = try AudioHardware.processObjects(bundleID: app)
                    if processes.isEmpty { throw AudioError("the app is not running") }
                    route = Route(source: .app(name: app, processes: processes, mute: source.mute),
                                  destUID: device.uid, wires: wires)
                    tapped[link] = processes
                    name = "\(app) -> \(device.name)"
                    started = "routing \(name), \(wires.count) wire(s)"
                }
            }
            route.onStopped = { [weak self, weak route] reason in
                self?.queue.async {
                    guard let self, let route else { return }
                    self.lock.lock()
                    let current = self.routes[link] === route
                    if current {
                        self.routes[link] = nil
                        self.problems[link] = reason
                    }
                    self.lock.unlock()
                    if current { self.log("\(name) stopped: \(reason); will retry") }
                }
            }
            try route.start()
            lock.lock()
            routes[link] = route
            problems[link] = nil
            lock.unlock()
            log(started)
        } catch {
            tapped[link] = nil
            let problem = Self.message(error)
            lock.lock()
            let changed = problems[link] != problem
            problems[link] = problem
            lock.unlock()
            if changed { log("waiting: \(label): \(problem)") }
        }
    }
}
