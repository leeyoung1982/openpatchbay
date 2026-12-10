import PatchbayCore
import SwiftUI

/// A connection point. Channels are 1-based, like the config.
enum Port: Hashable {
    case source(Int, Int)
    case deviceIn(Int)
    case deviceOut(Int)
    case monitor(Int, Int)
}

struct PortKey: PreferenceKey {
    static var defaultValue: [Port: Anchor<CGPoint>] = [:]
    static func reduce(value: inout [Port: Anchor<CGPoint>], nextValue: () -> [Port: Anchor<CGPoint>]) {
        value.merge(nextValue()) { $1 }
    }
}

private let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .mint, .brown]
private let monitorColor = Color.gray
private let columnWidth: CGFloat = 210

struct PortDot: View {
    let port: Port
    let color: Color
    let connected: Bool

    var body: some View {
        Circle()
            .fill(connected ? color : Color(nsColor: .windowBackgroundColor))
            .overlay(Circle().stroke(color, lineWidth: 2))
            .frame(width: 12, height: 12)
            .anchorPreference(key: PortKey.self, value: .center) { [port: $0] }
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .padding(.vertical, 10)
            .frame(width: columnWidth)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.12)))
    }
}

struct BoardView: View {
    @EnvironmentObject var model: AppModel
    let d: Int

    private var device: DeviceConfig { model.config.devices[d] }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                BoardCanvas(d: d).frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
            .onTapGesture { model.selectedWire = nil }
            Divider()
            inspector
        }
        .onDeleteCommand {
            if let ref = model.selectedWire { model.removeWire(d, ref) }
        }
    }

    // MARK: Inspector

    private var inspector: some View {
        HStack(spacing: 12) {
            if let ref = model.selectedWire, let wire = model.wire(d, ref) {
                Text(describe(ref, wire)).lineLimit(1)
                Slider(value: Binding(
                    get: { max(-40, wire.gainDB) },
                    set: { model.setGain(d, ref, ($0 * 2).rounded() / 2) }),
                    in: -40...12,
                    onEditingChanged: { editing in if !editing { model.commit() } })
                    .frame(maxWidth: 260)
                Text(String(format: "%+.1f dB", wire.gainDB)).monospacedDigit().frame(width: 70, alignment: .trailing)
                Button("0 dB") { model.setGain(d, ref, 0); model.commit() }
                Button("Delete Wire", role: .destructive) { model.removeWire(d, ref) }
            } else {
                Text("Drag from the dot on the right of a source to a device channel to connect them; drag from the dot on the right of the device to a monitor output. Click a wire to change its gain or delete it.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            CraftedByButea()
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private func describe(_ ref: WireRef, _ wire: WireConfig) -> String {
        switch ref {
        case let .source(s, _):
            let source = device.sources[s]
            let name = source.app.map { model.appName($0) }
                ?? source.device.flatMap { model.hardware(matching: $0)?.name } ?? source.label
            return String(localized: "\(name) \(wire.from) → Channel \(wire.to)")
        case let .monitor(m, _):
            let monitor = device.monitors[m]
            return String(localized: "Channel \(wire.from) → \(model.hardware(matching: monitor.device)?.name ?? monitor.device) \(wire.to)")
        }
    }
}

/// The three columns and the wires between them.
struct BoardCanvas: View {
    @EnvironmentObject var model: AppModel
    let d: Int
    @State private var name = ""
    @State private var drag: (from: Port, to: CGPoint)?

    private var device: DeviceConfig { model.config.devices[d] }

    var body: some View {
        HStack(alignment: .top, spacing: 90) {
            sourcesColumn
            deviceColumn
            monitorsColumn
        }
        .padding(24)
        .overlayPreferenceValue(PortKey.self) { anchors in
            GeometryReader { geo in
                wireLayer(anchors.mapValues { geo[$0] })
            }
        }
        .onAppear { name = device.name }
    }

    // MARK: Columns

    private var sourcesColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sources").font(.headline)
                Spacer()
                Menu {
                    Section("Hardware Inputs") {
                        ForEach(model.hardware.filter { $0.inputs > 0 }) { hw in
                            Button("\(hw.name) (\(hw.inputs) ch)") { model.addSource(d, device: hw) }
                        }
                    }
                    Section("Running Apps") {
                        ForEach(model.apps) { app in
                            Button(app.name) { model.addSource(d, app: app) }
                        }
                    }
                } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            ForEach(device.sources.indices, id: \.self) { s in
                sourceCard(s)
            }
            if device.sources.isEmpty {
                Text("No sources yet. Sound also arrives when another app selects this device as its output.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: columnWidth)
    }

    private func sourceCard(_ s: Int) -> some View {
        let source = device.sources[s]
        let color = palette[s % palette.count]
        let hardware = source.device.flatMap { model.hardware(matching: $0) }
        let wired = source.wires.map(\.from).max() ?? 0
        let channels = source.app != nil ? 2 : max(hardware?.inputs ?? 2, wired)
        return Card {
            HStack {
                Image(systemName: source.app != nil ? "app.badge" : "mic")
                    .foregroundStyle(color)
                Text(source.app.map { model.appName($0) } ?? hardware?.name ?? source.label)
                    .fontWeight(.medium).lineLimit(1)
                Spacer()
                Button { model.removeSource(d, s) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Remove this source")
            }
            .padding(.horizontal, 12)
            LinkStatus(meters: model.meters,
                       link: Engine.Link(deviceUID: device.uid, monitor: false, index: s),
                       enabled: device.enabled)
                .padding(.horizontal, 12)
            if source.app != nil {
                Toggle("Silence on speakers while captured", isOn: Binding(
                    get: { source.mute },
                    set: { model.config.devices[d].sources[s].mute = $0; model.commit() }))
                    .font(.caption).controlSize(.small)
                    .padding(.horizontal, 12)
            }
            ForEach(1...channels, id: \.self) { ch in
                HStack {
                    Spacer()
                    Text(source.app != nil ? (ch == 1 ? LocalizedStringKey("Left") : "Right") : "Input \(ch)")
                        .font(.callout).foregroundStyle(.secondary)
                    PortDot(port: .source(s, ch), color: color,
                            connected: source.wires.contains { $0.from == ch })
                        .offset(x: 6)
                }
            }
        }
    }

    private var deviceColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Virtual Device").font(.headline)
            Card {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        model.rename(d, to: name)
                        name = device.name
                    }
                    .padding(.horizontal, 12)
                Stepper("Channels: \(device.channels)", value: Binding(
                    get: { device.channels }, set: { model.setChannels(d, $0) }), in: 1...16)
                    .font(.callout)
                    .padding(.horizontal, 12)
                Picker("Sample Rate", selection: Binding(
                    get: { device.sampleRate }, set: { model.setSampleRate(d, $0) })) {
                    Text("Follow Source").tag(Int?.none)
                    ForEach(VirtualDevice.supportedSampleRates, id: \.self) { rate in
                        Text(rate % 1000 == 0 ? "\(rate / 1000) kHz" : "\(Double(rate) / 1000, specifier: "%.1f") kHz")
                            .tag(Int?.some(rate))
                    }
                }
                .font(.callout)
                .padding(.horizontal, 12)
                ForEach(1...device.channels, id: \.self) { ch in
                    HStack {
                        PortDot(port: .deviceIn(ch), color: .primary,
                                connected: device.sources.contains { $0.wires.contains { $0.to == ch } })
                            .offset(x: -6)
                        Spacer()
                        Text("Channel \(ch)").font(.callout)
                        Spacer()
                        PortDot(port: .deviceOut(ch), color: monitorColor,
                                connected: device.monitors.contains { $0.wires.contains { $0.from == ch } })
                            .offset(x: 6)
                    }
                }
            }
            Text("Press Return to apply a new name. Renaming or changing the channel count makes the device disappear briefly and come back.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: columnWidth)
    }

    private var monitorsColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Monitors").font(.headline)
                Spacer()
                Menu {
                    ForEach(model.hardware.filter { $0.outputs > 0 }) { hw in
                        Button("\(hw.name) (\(hw.outputs) ch)") { model.addMonitor(d, device: hw) }
                    }
                } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            ForEach(device.monitors.indices, id: \.self) { m in
                monitorCard(m)
            }
            if device.monitors.isEmpty {
                Text("A monitor also plays this device's sound on speakers or headphones. Watch out for feedback when monitoring a microphone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: columnWidth)
    }

    private func monitorCard(_ m: Int) -> some View {
        let monitor = device.monitors[m]
        let hardware = model.hardware(matching: monitor.device)
        let channels = max(hardware?.outputs ?? 2, monitor.wires.map(\.to).max() ?? 0)
        return Card {
            HStack {
                Image(systemName: "hifispeaker").foregroundStyle(monitorColor)
                Text(hardware?.name ?? monitor.device).fontWeight(.medium).lineLimit(1)
                Spacer()
                Button { model.removeMonitor(d, m) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Remove this monitor")
            }
            .padding(.horizontal, 12)
            LinkStatus(meters: model.meters,
                       link: Engine.Link(deviceUID: device.uid, monitor: true, index: m),
                       enabled: device.enabled)
                .padding(.horizontal, 12)
            ForEach(1...channels, id: \.self) { ch in
                HStack {
                    PortDot(port: .monitor(m, ch), color: monitorColor,
                            connected: monitor.wires.contains { $0.to == ch })
                        .offset(x: -6)
                    Text("Output \(ch)").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }

    // MARK: Wires

    private func curve(_ a: CGPoint, _ b: CGPoint) -> Path {
        var path = Path()
        path.move(to: a)
        let reach = max(30, abs(b.x - a.x) / 2)
        path.addCurve(to: b, control1: CGPoint(x: a.x + reach, y: a.y), control2: CGPoint(x: b.x - reach, y: b.y))
        return path
    }

    private func wireView(_ ref: WireRef, _ a: CGPoint?, _ b: CGPoint?, _ color: Color) -> some View {
        Group {
            if let a, let b {
                let path = curve(a, b)
                let selected = model.selectedWire == ref
                path.stroke(color.opacity(selected ? 1 : 0.75),
                            style: StrokeStyle(lineWidth: selected ? 4 : 2, lineCap: .round))
                    .contentShape(path.strokedPath(StrokeStyle(lineWidth: 14)))
                    .onTapGesture { model.selectedWire = ref }
            }
        }
    }

    private func wireLayer(_ points: [Port: CGPoint]) -> some View {
        ZStack {
            ForEach(device.sources.indices, id: \.self) { s in
                ForEach(device.sources[s].wires.indices, id: \.self) { w in
                    let wire = device.sources[s].wires[w]
                    wireView(.source(s, w), points[.source(s, wire.from)], points[.deviceIn(wire.to)],
                             palette[s % palette.count])
                }
            }
            ForEach(device.monitors.indices, id: \.self) { m in
                ForEach(device.monitors[m].wires.indices, id: \.self) { w in
                    let wire = device.monitors[m].wires[w]
                    wireView(.monitor(m, w), points[.deviceOut(wire.from)], points[.monitor(m, wire.to)],
                             monitorColor)
                }
            }
            if let drag, let start = points[drag.from] {
                curve(start, drag.to)
                    .stroke(Brand.flame, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    .allowsHitTesting(false)
            }
            // Drag handles sit on top of the ports a wire can start from.
            ForEach(Array(points.keys), id: \.self) { port in
                if isOrigin(port), let point = points[port] {
                    Circle().fill(Color.white.opacity(0.001))
                        .frame(width: 24, height: 24)
                        .position(point)
                        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("wires"))
                            .onChanged { drag = (port, $0.location) }
                            .onEnded { value in
                                drag = nil
                                drop(port, at: value.location, points)
                            })
                }
            }
        }
        .coordinateSpace(name: "wires")
    }

    private func isOrigin(_ port: Port) -> Bool {
        switch port {
        case .source, .deviceOut: return true
        case .deviceIn, .monitor: return false
        }
    }

    private func drop(_ origin: Port, at location: CGPoint, _ points: [Port: CGPoint]) {
        let nearest = points
            .filter { target, _ in
                switch (origin, target) {
                case (.source, .deviceIn), (.deviceOut, .monitor): return true
                default: return false
                }
            }
            .min { hypot($0.value.x - location.x, $0.value.y - location.y)
                < hypot($1.value.x - location.x, $1.value.y - location.y) }
        guard let nearest, hypot(nearest.value.x - location.x, nearest.value.y - location.y) < 28 else { return }
        switch (origin, nearest.key) {
        case let (.source(s, from), .deviceIn(to)): model.connect(d, source: s, from: from, to: to)
        case let (.deviceOut(from), .monitor(m, to)): model.connect(d, monitor: m, from: from, to: to)
        default: break
        }
    }
}
