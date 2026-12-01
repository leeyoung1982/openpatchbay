import AppKit
import PatchbayCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var engine: Engine?

    // The wiring keeps running from the menu bar after the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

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
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
        }
        .defaultSize(width: 1040, height: 640)

        MenuBarExtra("Patchbay", systemImage: "cable.connector.horizontal") {
            MenuContent().environmentObject(model)
        }
    }
}

struct MenuContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("打开 Patchbay 窗口") {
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
        Toggle("登录时启动", isOn: Binding(
            get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
        Button("退出 Patchbay（停止所有接线）") { NSApp.terminate(nil) }
    }
}
