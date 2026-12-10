import AppKit
import PatchbayCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var engine: Engine?

    // The wiring keeps running from the menu bar after the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // In the Dock and the app switcher while an ordinary window is open, and
    // out of them once none is left (the menu bar item's own windows cannot
    // become main).
    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            if (note.object as? NSWindow)?.canBecomeMain == true {
                NSApp.setActivationPolicy(.regular)
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            DispatchQueue.main.async {
                if !NSApp.windows.contains(where: { $0 !== closing && $0.isVisible && $0.canBecomeMain }) {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.stop()
        print("stopped")
    }
}

@main
struct PatchbayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model: AppModel

    init() {
        let logs = NSHomeDirectory() + "/Library/Logs/Patchbay"
        try? FileManager.default.createDirectory(atPath: logs, withIntermediateDirectories: true)
        freopen(logs + "/patchbay.log", "a", stdout)
        freopen(logs + "/patchbay.log", "a", stderr)
        setvbuf(stdout, nil, _IOLBF, 0)
        print("--- started \(Date())")
        _model = StateObject(wrappedValue: AppModel())
    }

    var body: some Scene {
        Window("Patchbay", id: "main") {
            MainView()
                .environmentObject(model)
                .onAppear {
                    delegate.engine = model.engine
                    // In the Dock and the app switcher only while the window is open.
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
                .tint(Brand.flame)
        }
        .defaultSize(width: 1040, height: 640)

        MenuBarExtra {
            MenuContent().environmentObject(model)
        } label: {
            if let icon = Brand.menuBarIcon {
                Image(nsImage: icon)
            } else {
                Image(systemName: "cable.connector.horizontal")
            }
        }
    }
}

struct LanguagePicker: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Picker("Language", selection: Binding(
            get: { model.language }, set: { model.setLanguage($0) })) {
            Text("Follow System").tag(String?.none)
            Text(verbatim: "English").tag(String?.some("en"))
            Text(verbatim: "简体中文").tag(String?.some("zh-Hans"))
            Text(verbatim: "繁體中文").tag(String?.some("zh-Hant"))
            Text(verbatim: "日本語").tag(String?.some("ja"))
        }
    }
}

struct MenuContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Patchbay Window") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        ForEach(model.config.devices.indices, id: \.self) { d in
            Toggle(model.config.devices[d].name, isOn: Binding(
                get: { model.config.devices[d].enabled },
                set: { model.config.devices[d].enabled = $0; model.commit() }))
        }
        Divider()
        LanguagePicker()
        Toggle("Launch at Login", isOn: Binding(
            get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
        Button("Quit Patchbay (stops all wiring)") { NSApp.terminate(nil) }
    }
}
