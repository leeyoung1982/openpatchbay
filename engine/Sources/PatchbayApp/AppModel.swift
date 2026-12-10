import AppKit
import PatchbayCore
import ServiceManagement
import SwiftUI

struct HardwareDevice: Equatable, Identifiable {
    var uid: String
    var name: String
    var inputs: Int
    var outputs: Int
    var id: String { uid }
}

/// What the + button can create.
enum DeviceTemplate: CaseIterable {
    case blank, callMicrophone, microphoneAndMusic, recordingBus

    var title: LocalizedStringResource {
        switch self {
        case .blank: "Blank Device"
        case .callMicrophone: "Call Microphone"
        case .microphoneAndMusic: "Microphone + Music"
        case .recordingBus: "Call Recording Bus"
        }
    }

    /// `microphone` is how the config refers to the input to use, if the Mac has one.
    func device(uid: String, name: String, microphone: String?) -> DeviceConfig {
        let mic = microphone.map { SourceConfig(device: $0, wires: [WireConfig(from: 1, to: 1), WireConfig(from: 1, to: 2)]) }
        switch self {
        case .blank:
            return DeviceConfig(uid: uid, name: name)
        case .callMicrophone:
            return DeviceConfig(uid: uid, name: name, channels: 2, sources: [mic].compactMap { $0 })
        case .microphoneAndMusic:
            let music = SourceConfig(app: "com.apple.Music", wires: [
                WireConfig(from: 1, to: 1, gainDB: -12), WireConfig(from: 2, to: 2, gainDB: -12)])
            return DeviceConfig(uid: uid, name: name, channels: 2, sources: [mic, music].compactMap { $0 })
        case .recordingBus:
            // Channels 3-4 are for the app whose sound is recorded; the user adds it.
            return DeviceConfig(uid: uid, name: name, channels: 4, sources: [mic].compactMap { $0 })
        }
    }
}

struct AppChoice: Equatable, Identifiable {
    var bundleID: String
    var name: String
    var id: String { bundleID }
}

enum WireRef: Hashable {
    case source(Int, Int)
    case monitor(Int, Int)
}

/// Link states and levels, refreshed ten times a second. Kept apart from
/// `AppModel` so that only the small status views redraw at that rate.
final class Meters: ObservableObject {
    @Published var links: [Engine.Link: Engine.Status] = [:]
}

@MainActor
final class AppModel: ObservableObject {
    @Published var config = Config(devices: [])
    @Published var selection: String?
    @Published var selectedWire: WireRef?
    @Published var hardware: [HardwareDevice] = []
    private var defaultInput: String?
    @Published var apps: [AppChoice] = []
    @Published var message: String?
    @Published var engineProblem: String?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    /// The language chosen for this app alone; nil follows the system.
    @Published var language = (UserDefaults.standard
        .persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String])?.first

    let meters = Meters()
    let engine = Engine()
    private let path: String
    private var appNames: [String: String] = [:]
    private var timers: [Timer] = []

    /// `live` is false in layout tests: nothing is routed and no timers run.
    init(path: String = Config.defaultPath, live: Bool = true) {
        self.path = path
        var readable = true
        if FileManager.default.fileExists(atPath: path) {
            do {
                config = try Config.load(path)
            } catch {
                readable = false
                // Keep the unreadable file: the first save would otherwise replace it.
                try? FileManager.default.copyItem(atPath: path, toPath: path + ".unreadable")
                let detail = (error as? AudioError)?.message.localized() ?? "\(error)"
                message = String(localized: "The config file could not be read; a copy was saved as config.json.unreadable. Existing virtual devices are left alone and no wiring was started: \(detail)")
            }
        }
        selection = config.devices.first?.uid
        guard live else { return }
        // An empty config would remove every virtual device from the apps using them.
        if readable { engine.apply(config) }
        refreshHardware()

        timers.append(Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshHardware() }
        })
    }

    var deviceIndex: Int? {
        config.devices.firstIndex { $0.uid == selection }
    }

    /// Validates, saves and applies the config. On a validation error nothing is saved.
    func commit() {
        do {
            try config.save(path)
            engine.apply(config)
            message = nil
        } catch {
            message = (error as? AudioError)?.message.localized() ?? "\(error)"
        }
    }

    private func refreshStatus() {
        let snapshot = engine.snapshot()
        meters.links = snapshot.links
        let problem = snapshot.problem?.localized()
        if engineProblem != problem { engineProblem = problem }
    }

    private func refreshHardware() {
        DispatchQueue.global(qos: .utility).async {
            let found = ((try? AudioHardware.allDevices()) ?? [])
                .filter { !$0.uid.hasPrefix("local.patchbay.") }
                .map { HardwareDevice(uid: $0.uid, name: $0.name, inputs: $0.inputChannels, outputs: $0.outputChannels) }
                .sorted { $0.name < $1.name }
            let defaultInput = AudioHardware.defaultInputUID()
            DispatchQueue.main.async {
                if self.hardware != found { self.hardware = found }
                self.defaultInput = defaultInput
            }
        }
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in app.bundleIdentifier.map { AppChoice(bundleID: $0, name: app.localizedName ?? $0) } }
            .filter { $0.bundleID != Bundle.main.bundleIdentifier }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if apps != running { apps = running }
    }

    /// The connected device a config entry refers to, with the engine's matching rules.
    func hardware(matching query: String) -> HardwareDevice? {
        if let exact = hardware.first(where: { $0.uid == query }) { return exact }
        let sameName = hardware.filter { $0.name == query }
        if sameName.count == 1 { return sameName[0] }
        let matches = hardware.filter { $0.name.localizedCaseInsensitiveContains(query) }
        return matches.count == 1 ? matches[0] : nil
    }

    func appName(_ bundleID: String) -> String {
        if let name = appNames[bundleID] { return name }
        var name = bundleID
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        appNames[bundleID] = name
        return name
    }

    /// Names are easier to read in the config; the UID is used when a name is ambiguous.
    private func reference(_ device: HardwareDevice) -> String {
        hardware.filter { $0.name.localizedCaseInsensitiveContains(device.name) }.count == 1 ? device.name : device.uid
    }

    // MARK: Editing

    func addDevice(_ template: DeviceTemplate = .blank) {
        var number = config.devices.count + 1
        while config.devices.contains(where: { $0.name == String(localized: "Virtual Device \(number)") }) { number += 1 }
        var name = template == .blank ? String(localized: "Virtual Device \(number)") : String(localized: template.title)
        var copy = 2
        while config.devices.contains(where: { $0.name == name }) {
            name = "\(String(localized: template.title)) \(copy)"
            copy += 1
        }
        // The default input, or failing that any hardware input.
        let microphone = hardware.first { $0.uid == defaultInput && $0.inputs > 0 } ?? hardware.first { $0.inputs > 0 }
        let device = template.device(uid: "local.patchbay.device." + UUID().uuidString.lowercased(),
                                     name: name, microphone: microphone.map { reference($0) })
        config.devices.append(device)
        selection = device.uid
        selectedWire = nil
        commit()
    }

    /// The device a view is showing. SwiftUI can still ask a view about a
    /// device for a moment after it was deleted; it then gets an empty one.
    func device(_ d: Int) -> DeviceConfig {
        config.devices.indices.contains(d) ? config.devices[d] : DeviceConfig(uid: "", name: "", channels: 1)
    }

    func removeDevice(uid: String) {
        config.devices.removeAll { $0.uid == uid }
        if selection == uid { selection = config.devices.first?.uid }
        selectedWire = nil
        commit()
    }

    func rename(_ d: Int, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != config.devices[d].name else { return }
        config.devices[d].name = trimmed
        commit()
    }

    func setSampleRate(_ d: Int, _ rate: Int?) {
        config.devices[d].sampleRate = rate
        commit()
    }

    func setChannels(_ d: Int, _ channels: Int) {
        config.devices[d].channels = channels
        for s in config.devices[d].sources.indices {
            config.devices[d].sources[s].wires.removeAll { $0.to > channels }
        }
        for m in config.devices[d].monitors.indices {
            config.devices[d].monitors[m].wires.removeAll { $0.from > channels }
        }
        selectedWire = nil
        commit()
    }

    func addSource(_ d: Int, device: HardwareDevice) {
        config.devices[d].sources.append(SourceConfig(device: reference(device), wires: []))
        commit()
    }

    func addSource(_ d: Int, app: AppChoice) {
        let wires = (1...min(2, config.devices[d].channels)).map { WireConfig(from: $0, to: $0) }
        config.devices[d].sources.append(SourceConfig(app: app.bundleID, wires: wires))
        commit()
    }

    func removeSource(_ d: Int, _ s: Int) {
        config.devices[d].sources.remove(at: s)
        selectedWire = nil
        commit()
    }

    /// A new monitor starts without wires, so nothing reaches the speakers until the user connects it.
    func addMonitor(_ d: Int, device: HardwareDevice) {
        config.devices[d].monitors.append(MonitorConfig(device: reference(device), wires: []))
        commit()
    }

    func removeMonitor(_ d: Int, _ m: Int) {
        config.devices[d].monitors.remove(at: m)
        selectedWire = nil
        commit()
    }

    func connect(_ d: Int, source s: Int, from: Int, to: Int) {
        guard !config.devices[d].sources[s].wires.contains(where: { $0.from == from && $0.to == to }) else { return }
        config.devices[d].sources[s].wires.append(WireConfig(from: from, to: to))
        selectedWire = .source(s, config.devices[d].sources[s].wires.count - 1)
        commit()
    }

    func connect(_ d: Int, monitor m: Int, from: Int, to: Int) {
        guard !config.devices[d].monitors[m].wires.contains(where: { $0.from == from && $0.to == to }) else { return }
        config.devices[d].monitors[m].wires.append(WireConfig(from: from, to: to))
        selectedWire = .monitor(m, config.devices[d].monitors[m].wires.count - 1)
        commit()
    }

    func wire(_ d: Int, _ ref: WireRef) -> WireConfig? {
        let device = config.devices[d]
        switch ref {
        case let .source(s, w):
            return device.sources.indices.contains(s) && device.sources[s].wires.indices.contains(w)
                ? device.sources[s].wires[w] : nil
        case let .monitor(m, w):
            return device.monitors.indices.contains(m) && device.monitors[m].wires.indices.contains(w)
                ? device.monitors[m].wires[w] : nil
        }
    }

    /// Changes the gain in memory; `commit` applies it.
    func setGain(_ d: Int, _ ref: WireRef, _ gainDB: Double) {
        guard wire(d, ref) != nil else { return }
        switch ref {
        case let .source(s, w): config.devices[d].sources[s].wires[w].gainDB = gainDB
        case let .monitor(m, w): config.devices[d].monitors[m].wires[w].gainDB = gainDB
        }
    }

    func removeWire(_ d: Int, _ ref: WireRef) {
        guard wire(d, ref) != nil else { return }
        switch ref {
        case let .source(s, w): config.devices[d].sources[s].wires.remove(at: w)
        case let .monitor(m, w): config.devices[d].monitors[m].wires.remove(at: w)
        }
        selectedWire = nil
        commit()
    }

    /// macOS reads this when the app starts, so the change needs a restart; offers one.
    func setLanguage(_ code: String?) {
        guard code != language else { return }
        if let code {
            UserDefaults.standard.set([code], forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        language = code
        // After the menu that made the choice has closed.
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = String(localized: "Restart OpenPatchbay to change the language?")
            alert.informativeText = String(localized: "All wiring stops for a few seconds while it restarts. If you choose Later, the language changes the next time OpenPatchbay starts.")
            alert.addButton(withTitle: String(localized: "Restart Now"))
            alert.addButton(withTitle: String(localized: "Later"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn { self.restart() }
        }
    }

    private func restart() {
        let again = Process()
        again.executableURL = URL(fileURLWithPath: "/bin/sh")
        again.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? again.run()
        NSApp.terminate(nil)
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            message = nil
        } catch {
            message = String(localized: "Could not change launch at login: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
