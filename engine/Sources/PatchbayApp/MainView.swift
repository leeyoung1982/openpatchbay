import PatchbayCore
import SwiftUI

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @State private var deleting: String?

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $model.selection) {
                    ForEach(model.config.devices.indices, id: \.self) { d in
                        HStack {
                            Text(model.config.devices[d].name).lineLimit(1)
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { model.config.devices[d].enabled },
                                set: { model.config.devices[d].enabled = $0; model.commit() }))
                                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                        }
                        .tag(model.config.devices[d].uid)
                    }
                }
                .onChange(of: model.selection) { model.selectedWire = nil }
                Divider()
                HStack {
                    Menu {
                        Button(DeviceTemplate.blank.title) { model.addDevice(.blank) }
                        Divider()
                        ForEach(DeviceTemplate.allCases.filter { $0 != .blank }, id: \.self) { template in
                            Button(template.title) { model.addDevice(template) }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("New virtual device")
                    Button { deleting = model.selection } label: { Image(systemName: "minus") }
                        .disabled(model.deviceIndex == nil)
                        .help("Delete the selected virtual device")
                    Spacer()
                    Menu {
                        LanguagePicker().pickerStyle(.inline)
                    } label: {
                        Image(systemName: "globe")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Language")
                }
                .buttonStyle(.borderless)
                .padding(8)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            VStack(spacing: 0) {
                if let problem = model.message ?? model.engineProblem {
                    Text(problem)
                        .font(.callout).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8).background(Color.orange)
                }
                if let d = model.deviceIndex {
                    BoardView(d: d).id(model.config.devices[d].uid)
                } else {
                    Text("Click + at the bottom left to create a virtual device")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .confirmationDialog(
            "Delete “\(model.config.devices.first { $0.uid == deleting }?.name ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let deleting { model.removeDevice(uid: deleting) }
                deleting = nil
            }
        } message: {
            Text("Apps using it will lose this device.")
        }
    }
}

/// A dot for the link's state and a bar for its level.
struct LinkStatus: View {
    @ObservedObject var meters: Meters
    let link: Engine.Link
    let enabled: Bool

    var body: some View {
        let status = meters.links[link]
        let running = enabled && status != nil && status?.problem == nil
        let peak = Double(status?.peak ?? 0)
        let level = running && peak > 0.001 ? min(1, max(0, (20 * log10(peak) + 60) / 60)) : 0
        VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
            Circle()
                .fill(!enabled ? Color.gray : running ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(level > 0.9 ? Color.red : Color.green)
                        .frame(width: geo.size.width * level)
                }
            }
            .frame(height: 4)
        }
        if enabled, let problem = status?.problem {
            Text(problem.localized()).font(.caption2).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        }
    }
}
