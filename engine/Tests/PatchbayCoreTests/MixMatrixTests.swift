import XCTest
@testable import PatchbayCore

final class MixMatrixTests: XCTestCase {
    /// Runs the matrix over non-interleaved test data and returns the destination channels.
    private func run(_ matrix: MixMatrix, source: [[Float]]) -> [[Float]] {
        let frames = source[0].count
        let srcBufs = source.map { ch -> UnsafeMutablePointer<Float> in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: frames)
            p.initialize(from: ch, count: frames)
            return p
        }
        let dstBufs = (0..<matrix.destChannels).map { _ -> UnsafeMutablePointer<Float> in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: frames)
            p.initialize(repeating: 0, count: frames)
            return p
        }
        defer { (srcBufs + dstBufs).forEach { $0.deallocate() } }

        let srcRefs = srcBufs.map { ChannelRef(samples: $0, stride: 1) }
        let dstRefs = dstBufs.map { ChannelRef(samples: $0, stride: 1) }
        matrix.mix(source: srcRefs, dest: dstRefs, frames: frames)

        return dstBufs.map { Array(UnsafeBufferPointer(start: $0, count: frames)) }
    }

    func testOneSourceToTwoDests() throws {
        let m = try MixMatrix(sourceChannels: 16, destChannels: 2, wires: [
            Wire(sourceChannel: 0, destChannel: 0),
            Wire(sourceChannel: 0, destChannel: 1),
        ])
        var source = [[Float]](repeating: [0, 0, 0], count: 16)
        source[0] = [0.1, -0.2, 0.3]
        source[1] = [0.9, 0.9, 0.9]
        let out = run(m, source: source)
        XCTAssertEqual(out[0], [0.1, -0.2, 0.3])
        XCTAssertEqual(out[1], [0.1, -0.2, 0.3])
    }

    func testGainApplied() throws {
        let m = try MixMatrix(sourceChannels: 1, destChannels: 1, wires: [
            Wire(sourceChannel: 0, destChannel: 0, gain: 0.5),
        ])
        XCTAssertEqual(run(m, source: [[0.5, -1]]), [[0.25, -0.5]])
    }

    func testTwoSourcesSummed() throws {
        let m = try MixMatrix(sourceChannels: 2, destChannels: 1, wires: [
            Wire(sourceChannel: 0, destChannel: 0),
            Wire(sourceChannel: 1, destChannel: 0),
        ])
        XCTAssertEqual(run(m, source: [[0.25, 0.5], [0.25, -0.5]]), [[0.5, 0]])
    }

    func testUnwiredDestIsSilent() throws {
        let m = try MixMatrix(sourceChannels: 1, destChannels: 2, wires: [
            Wire(sourceChannel: 0, destChannel: 0),
        ])
        XCTAssertEqual(run(m, source: [[1, 1]])[1], [0, 0])
    }

    func testInterleavedStride() throws {
        let m = try MixMatrix(sourceChannels: 2, destChannels: 2, wires: [
            Wire(sourceChannel: 1, destChannel: 0),
        ])
        var src: [Float] = [1, 10, 2, 20, 3, 30]
        var dst = [Float](repeating: 0, count: 6)
        src.withUnsafeMutableBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                let sRefs = [ChannelRef(samples: s.baseAddress!, stride: 2),
                             ChannelRef(samples: s.baseAddress! + 1, stride: 2)]
                let dRefs = [ChannelRef(samples: d.baseAddress!, stride: 2),
                             ChannelRef(samples: d.baseAddress! + 1, stride: 2)]
                m.mix(source: sRefs, dest: dRefs, frames: 3)
            }
        }
        XCTAssertEqual(dst, [10, 0, 20, 0, 30, 0])
    }

    func testSourceChannelOutOfRangeThrows() {
        let wire = Wire(sourceChannel: 16, destChannel: 0)
        XCTAssertThrowsError(try MixMatrix(sourceChannels: 16, destChannels: 2, wires: [wire])) {
            XCTAssertEqual($0 as? MixError,
                .channelOutOfRange(wire: wire, sourceChannels: 16, destChannels: 2))
        }
    }

    func testDestChannelOutOfRangeThrows() {
        XCTAssertThrowsError(try MixMatrix(sourceChannels: 1, destChannels: 2, wires: [
            Wire(sourceChannel: 0, destChannel: 2),
        ]))
    }

    func testNegativeChannelThrows() {
        XCTAssertThrowsError(try MixMatrix(sourceChannels: 1, destChannels: 2, wires: [
            Wire(sourceChannel: -1, destChannel: 0),
        ]))
    }
}
