import PatchbayCore
import SwiftUI
import XCTest
@testable import PatchbayApp

@MainActor
final class LayoutTests: XCTestCase {
    /// Renders the wiring board off screen. Set PATCHBAY_SNAPSHOT to a file path to keep the image.
    func testBoardRenders() throws {
        let dir = NSTemporaryDirectory() + "patchbay-layout-\(UUID().uuidString)"
        let path = dir + "/config.json"
        try Config(devices: [DeviceConfig(uid: "a", name: "播客话筒", channels: 2, sources: [
            SourceConfig(device: "调音台", wires: [WireConfig(from: 1, to: 1), WireConfig(from: 1, to: 2, gainDB: -3)]),
            SourceConfig(app: "com.apple.Music", wires: [WireConfig(from: 1, to: 1), WireConfig(from: 2, to: 2)]),
        ], monitors: [MonitorConfig(device: "耳机", wires: [WireConfig(from: 1, to: 1), WireConfig(from: 2, to: 2)])])])
            .save(path)
        let model = AppModel(path: path, live: false)
        model.hardware = [
            HardwareDevice(uid: "mixer", name: "调音台", inputs: 4, outputs: 2),
            HardwareDevice(uid: "phones", name: "耳机", inputs: 0, outputs: 2),
        ]
        model.selectedWire = .source(0, 1)

        let renderer = ImageRenderer(content:
            BoardCanvas(d: 0).environmentObject(model).background(Color.white))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertGreaterThan(image.size.width, 600)
        if let out = ProcessInfo.processInfo.environment["PATCHBAY_SNAPSHOT"] {
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out))
        }
    }

    /// A board that is still on screen when its device is deleted must not crash.
    func testBoardSurvivesDeletedDevice() throws {
        let path = NSTemporaryDirectory() + "patchbay-layout-\(UUID().uuidString)/config.json"
        try Config(devices: [DeviceConfig(uid: "a", name: "A", channels: 2)]).save(path)
        let model = AppModel(path: path, live: false)
        model.removeDevice(uid: "a")
        XCTAssertNotNil(ImageRenderer(content: BoardCanvas(d: 0).environmentObject(model)).nsImage)
        XCTAssertNotNil(ImageRenderer(content: BoardView(d: 0).environmentObject(model)).nsImage)
    }
}
