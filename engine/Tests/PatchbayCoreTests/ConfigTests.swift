import XCTest
@testable import PatchbayCore

final class ConfigTests: XCTestCase {
    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }

    func testDecodesWithDefaults() throws {
        let config = try decode("""
        {"devices":[{"uid":"a","name":"A","sources":[{"device":"SSL 12","wires":[{"from":1,"to":2}]}]},
                    {"uid":"b","name":"B","channels":4}]}
        """)
        XCTAssertEqual(config.devices[0].channels, 2)
        XCTAssertEqual(config.devices[0].sources[0].wires[0], WireConfig(from: 1, to: 2, gainDB: 0))
        XCTAssertEqual(config.devices[1].channels, 4)
        XCTAssertEqual(config.devices[1].sources, [])
        try config.validate()
    }

    func testFixedSampleRate() throws {
        let config = try decode("""
        {"devices":[{"uid":"a","name":"A","sampleRate":48000},{"uid":"b","name":"B"}]}
        """)
        XCTAssertEqual(config.devices[0].sampleRate, 48000)
        XCTAssertNil(config.devices[1].sampleRate)
        try config.validate()
        let back = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(back, config)
        XCTAssertThrowsError(try decode("""
        {"devices":[{"uid":"a","name":"A","sampleRate":88200}]}
        """).validate())
    }

    func testMessageKeepsWordingAndValuesApart() {
        let name = "SSL 12"
        let message: Message = "\(name) runs at \(88200) Hz, 100% wrong"
        XCTAssertEqual(message.format, "%@ runs at %@ Hz, 100%% wrong")
        XCTAssertEqual(message.arguments, ["SSL 12", "88200"])
        XCTAssertEqual(message.description, "SSL 12 runs at 88200 Hz, 100% wrong")
        XCTAssertEqual(AudioError("\(name) has no inputs").description, "SSL 12 has no inputs")
    }

    /// Every language has exactly the keys of the English table, with the same placeholders.
    func testStringTablesMatch() throws {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        func placeholders(_ text: String) -> [String] {
            let found = try! NSRegularExpression(pattern: "%(?:\\d+\\$)?(@|lld)")
                .matches(in: text, range: NSRange(text.startIndex..., in: text))
            return found.map { String(text[Range($0.range(at: 1), in: text)!]) }.sorted()
        }
        for file in ["Localizable", "InfoPlist"] {
            func table(_ language: String) throws -> [String: String] {
                let url = resources.appendingPathComponent("\(language).lproj/\(file).strings")
                return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], "\(language) \(file)")
            }
            let english = try table("en")
            for language in ["zh-Hans", "zh-Hant", "ja"] {
                let other = try table(language)
                XCTAssertEqual(Set(other.keys), Set(english.keys), "\(language) \(file)")
                for (key, value) in other where file == "Localizable" {
                    XCTAssertEqual(placeholders(value), placeholders(key), "\(language): \(key)")
                }
            }
        }
    }

    func testZeroDBIsUnityGain() {
        XCTAssertEqual(WireConfig(from: 1, to: 2, gainDB: 0).wire,
                       Wire(sourceChannel: 0, destChannel: 1, gain: 1))
    }

    func testMinusSixDBHalves() {
        XCTAssertEqual(WireConfig(from: 1, to: 1, gainDB: -6).wire.gain, 0.501, accuracy: 0.001)
    }

    func testRejectsDuplicateUID() {
        let config = Config(devices: [DeviceConfig(uid: "a", name: "A"), DeviceConfig(uid: "a", name: "B")])
        XCTAssertThrowsError(try config.validate())
    }

    func testRejectsEmptyName() {
        XCTAssertThrowsError(try Config(devices: [DeviceConfig(uid: "a", name: "")]).validate())
    }

    func testRejectsWireBeyondDeviceChannels() {
        let config = Config(devices: [DeviceConfig(uid: "a", name: "A", channels: 2, sources: [
            SourceConfig(device: "SSL 12", wires: [WireConfig(from: 1, to: 3)]),
        ])])
        XCTAssertThrowsError(try config.validate()) { error in
            XCTAssertTrue("\(error)".contains("A: wire 1 -> 3"))
        }
    }

    func testRejectsChannelZero() {
        let config = Config(devices: [DeviceConfig(uid: "a", name: "A", sources: [
            SourceConfig(device: "SSL 12", wires: [WireConfig(from: 0, to: 1)]),
        ])])
        XCTAssertThrowsError(try config.validate())
    }

    func testDecodesAppSource() throws {
        let config = try decode("""
        {"devices":[{"uid":"a","name":"A","sources":[
            {"app":"com.apple.Music","mute":true,"wires":[{"from":2,"to":1}]}]}]}
        """)
        XCTAssertEqual(config.devices[0].sources[0],
                       SourceConfig(app: "com.apple.Music", mute: true, wires: [WireConfig(from: 2, to: 1)]))
        try config.validate()
    }

    func testRejectsSourceWithBothOrNeither() throws {
        let both = try decode("""
        {"devices":[{"uid":"a","name":"A","sources":[{"device":"SSL 12","app":"x.y","wires":[]}]}]}
        """)
        XCTAssertThrowsError(try both.validate())
        let neither = try decode("""
        {"devices":[{"uid":"a","name":"A","sources":[{"wires":[]}]}]}
        """)
        XCTAssertThrowsError(try neither.validate())
    }

    func testRejectsAppWireBeyondStereo() {
        let config = Config(devices: [DeviceConfig(uid: "a", name: "A", sources: [
            SourceConfig(app: "x.y", wires: [WireConfig(from: 3, to: 1)]),
        ])])
        XCTAssertThrowsError(try config.validate())
    }

    func testAppMatchesItsHelpersOnly() {
        XCTAssertTrue(AudioHardware.matches(processBundleID: "com.google.Chrome", app: "com.google.Chrome"))
        XCTAssertTrue(AudioHardware.matches(processBundleID: "com.google.Chrome.helper", app: "com.google.Chrome"))
        XCTAssertFalse(AudioHardware.matches(processBundleID: "com.google.ChromeCanary", app: "com.google.Chrome"))
        XCTAssertFalse(AudioHardware.matches(processBundleID: "", app: "com.google.Chrome"))
    }

    func testDecodesMonitor() throws {
        let config = try decode("""
        {"devices":[{"uid":"a","name":"A","monitors":[
            {"device":"SSL 12","wires":[{"from":2,"to":7,"gainDB":-6}]}]}]}
        """)
        XCTAssertEqual(config.devices[0].monitors,
                       [MonitorConfig(device: "SSL 12", wires: [WireConfig(from: 2, to: 7, gainDB: -6)])])
        try config.validate()
    }

    func testMonitorsDefaultToEmpty() throws {
        XCTAssertEqual(try decode(#"{"devices":[{"uid":"a","name":"A"}]}"#).devices[0].monitors, [])
    }

    func testRejectsMonitorWireBeyondDeviceChannels() {
        let config = Config(devices: [DeviceConfig(uid: "a", name: "A", channels: 2, monitors: [
            MonitorConfig(device: "SSL 12", wires: [WireConfig(from: 3, to: 1)]),
        ])])
        XCTAssertThrowsError(try config.validate()) { error in
            XCTAssertTrue("\(error)".contains("A: monitor wire 3 -> 1"))
        }
    }

    func testRejectsMonitorWithoutDevice() {
        let config = Config(devices: [DeviceConfig(uid: "a", name: "A", monitors: [
            MonitorConfig(device: "", wires: []),
        ])])
        XCTAssertThrowsError(try config.validate())
    }

    func testSaveAndLoadRoundTrip() throws {
        let config = Config(devices: [DeviceConfig(uid: "a", name: "A", channels: 4, sources: [
            SourceConfig(device: "SSL 12", wires: [WireConfig(from: 1, to: 2, gainDB: -3)]),
            SourceConfig(app: "x.y", mute: true, wires: []),
        ], monitors: [MonitorConfig(device: "Out", wires: [WireConfig(from: 4, to: 1)])], enabled: false)])
        let path = NSTemporaryDirectory() + "patchbay-test-\(UUID().uuidString)/config.json"
        try config.save(path)
        XCTAssertEqual(try Config.load(path), config)
    }

    func testEnabledDefaultsToTrue() throws {
        XCTAssertTrue(try decode(#"{"devices":[{"uid":"a","name":"A"}]}"#).devices[0].enabled)
    }

    func testExampleIsValid() throws {
        try decode(Config.example).validate()
    }
}
