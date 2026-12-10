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

    /// Every template is a config the engine accepts, with or without a microphone.
    func testTemplatesAreValid() throws {
        for template in DeviceTemplate.allCases {
            for microphone in ["Built-in Microphone", nil] {
                let device = template.device(uid: "local.patchbay.device.t", name: "T", microphone: microphone)
                XCTAssertNoThrow(try Config(devices: [device]).validate(), "\(template)")
                XCTAssertEqual(device.sources.contains { $0.device != nil }, microphone != nil && template != .blank)
            }
        }
        XCTAssertEqual(DeviceTemplate.recordingBus.device(uid: "u", name: "T", microphone: nil).channels, 4)
    }

    func testTemplateNamesStayUnique() throws {
        let path = NSTemporaryDirectory() + "patchbay-layout-\(UUID().uuidString)/config.json"
        try Config(devices: []).save(path)
        let model = AppModel(path: path, live: false)
        model.addDevice(.callMicrophone)
        model.addDevice(.callMicrophone)
        XCTAssertEqual(Set(model.config.devices.map(\.name)).count, 2)
        XCTAssertEqual(Set(model.config.devices.map(\.uid)).count, 2)
    }
}
