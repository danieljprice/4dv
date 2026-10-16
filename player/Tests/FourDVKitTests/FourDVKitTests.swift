import CoreVideo
import XCTest
@testable import FourDVKit

/// Fixture: synth.4dv from `python3 -m fourdv synth` (60 frames at 10 fps, 640x360,
/// 5 streams at log-spaced values 1...100; frame (t, p) shows "F<t>" and "P<p>").
final class FourDVKitTests: XCTestCase {
    var fixture: URL { Bundle.module.url(forResource: "Fixtures/synth", withExtension: "4dv")! }

    func testZipIndexFindsAlignedStoredEntries() throws {
        let zip = try ZipIndex(data: Data(contentsOf: fixture))
        XCTAssertEqual(zip.entries.map(\.name).prefix(2), ["mimetype", "manifest.json"])
        for e in zip.entries where e.name.hasPrefix("streams/") {
            XCTAssertEqual(e.method, 0)
            XCTAssertEqual(e.dataOffset % 64, 0, e.name)
        }
    }

    func testBundleManifest() throws {
        let b = try Bundle4DV(url: fixture)
        XCTAssertEqual(b.manifest.time.frameCount, 60)
        XCTAssertEqual(b.manifest.video.width, 640)
        XCTAssertEqual(b.manifest.parameter.scale, .log)
        XCTAssertEqual(b.streamURLs.count, 5)
        XCTAssertTrue(b.streamURLs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testManifestRejectsUnknownEncodingAndVersion() {
        func manifest(version: String, encoding: String) -> Data {
            Data("""
            {"format":"4dv","version":"\(version)","time":{"frame_rate":10,"frame_count":2},
             "parameter":{"name":"p"},"video":{"width":2,"height":2,"codec":"avc1"},
             "streams":[{"path":"a","value":1,"encoding":"\(encoding)"}]}
            """.utf8)
        }
        XCTAssertNoThrow(try Manifest.parse(manifest(version: "0.1", encoding: "full")))
        XCTAssertNoThrow(try Manifest.parse(manifest(version: "0.7", encoding: "full")))
        XCTAssertThrowsError(try Manifest.parse(manifest(version: "1.0", encoding: "full")))
        XCTAssertThrowsError(try Manifest.parse(manifest(version: "0.1", encoding: "residual")))
    }

    func testParameterAxisBrackets() {
        let lin = ParameterAxis(values: [0, 10, 20], scale: .linear)
        XCTAssertEqual(lin.bracket(u: -5), .init(lower: 0, upper: 1, t: 0))
        XCTAssertEqual(lin.bracket(u: 15), .init(lower: 1, upper: 2, t: 0.5))
        XCTAssertEqual(lin.bracket(u: 99), .init(lower: 1, upper: 2, t: 1))

        let log = ParameterAxis(values: [1, 10, 100], scale: .log)
        let b = log.bracket(u: log.u(ofValue: sqrt(10)))
        XCTAssertEqual(b.lower, 0)
        XCTAssertEqual(b.t, 0.5, accuracy: 1e-12)
        XCTAssertEqual(log.value(atU: log.uRange.upperBound), 100, accuracy: 1e-9)

        let near = ParameterAxis(values: [0, 1], scale: .linear, interpolation: .nearest)
        XCTAssertEqual(near.bracket(u: 0.4).t, 0)
        XCTAssertEqual(near.bracket(u: 0.6).t, 1)

        XCTAssertEqual(ParameterAxis(values: [5], scale: .linear).bracket(u: 9),
                       .init(lower: 0, upper: 0, t: 0))
    }

    func testDecoderSeeksToExactFrames() async throws {
        let b = try Bundle4DV(url: fixture)
        let d = try await StreamDecoder(url: b.streamURLs[2], fps: 10)
        // forward, backwards across a keyframe boundary, small forward skip, then far jump
        for i in [0, 1, 37, 5, 8, 59] {
            let f = try XCTUnwrap(d.frame(i), "frame \(i)")
            XCTAssertEqual(f.index, i)
            XCTAssertEqual(CVPixelBufferGetWidth(f.buffer), 640)
        }
        XCTAssertNil(d.frame(60))
    }

    // Background colour identifies the stream: hsv(p/5, 0.6, 0.55) in RGB
    static let background: [Int: [Double]] = [1: [123, 140, 56], 2: [56, 140, 89]]

    func testDecodedPixelsMatchStream() async throws {
        let b = try Bundle4DV(url: fixture)
        let d = try await StreamDecoder(url: b.streamURLs[2], fps: 10)
        let buf = try XCTUnwrap(d.frame(37)).buffer
        CVPixelBufferLockBaseAddress(buf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        let row = CVPixelBufferGetBaseAddress(buf)!.advanced(by: 300 * CVPixelBufferGetBytesPerRow(buf))
        let px = row.assumingMemoryBound(to: UInt8.self).advanced(by: 600 * 4)  // BGRA
        assertRGB([px[2], px[1], px[0]], Self.background[2]!)
    }

    func testGPUBlendIsHalfwayBetweenStreams() async throws {
        let b = try Bundle4DV(url: fixture)
        let d1 = try await StreamDecoder(url: b.streamURLs[1], fps: 10)
        let d2 = try await StreamDecoder(url: b.streamURLs[2], fps: 10)
        let r = try XCTUnwrap(BlendRenderer())
        r.show(d1.frame(37)?.buffer, d2.frame(37)?.buffer, t: 0.5, linearLight: false)
        let tex = try XCTUnwrap(r.renderOffscreen(width: 640, height: 360))
        var px = [UInt8](repeating: 0, count: 4)
        tex.getBytes(&px, bytesPerRow: 640 * 4, from: MTLRegionMake2D(600, 300, 1, 1), mipmapLevel: 0)
        let mid = zip(Self.background[1]!, Self.background[2]!).map { ($0 + $1) / 2 }
        assertRGB([px[2], px[1], px[0]], mid)
    }

    private func assertRGB(_ got: [UInt8], _ want: [Double], line: UInt = #line) {
        for (g, w) in zip(got, want) { XCTAssertEqual(Double(g), w, accuracy: 8, line: line) }
    }
}

/// Decode timing on a real file: FOURDV_BENCH=/path/to/file.4dv swift test --filter Benchmark
final class BenchmarkTests: XCTestCase {
    func testLockstepDecodeTiming() async throws {
        guard let path = ProcessInfo.processInfo.environment["FOURDV_BENCH"] else {
            throw XCTSkip("set FOURDV_BENCH to a .4dv file to run")
        }
        let b = try Bundle4DV(url: URL(fileURLWithPath: path))
        let fps = b.manifest.time.frameRate, n = b.manifest.time.frameCount
        var streams: [StreamDecoder] = []
        for u in b.streamURLs { streams.append(try await StreamDecoder(url: u, fps: fps)) }
        let decoder = FrameDecoder(streams: streams)

        // Request one frame and return its decode time, checking every stream delivered it.
        func time(_ i: Int) async -> Double {
            let done = expectation(description: "frame \(i)")
            var ms = 0.0
            decoder.onFrames = { set in
                XCTAssertEqual(set.index, i)
                XCTAssertTrue(set.buffers.allSatisfy { $0 != nil })
                ms = set.decodeMillis
                done.fulfill()
            }
            decoder.request(i)
            await fulfillment(of: [done], timeout: 10)
            return ms
        }
        let first = await time(0)
        var sequential: [Double] = [], seeks: [Double] = []
        for i in 1..<n { sequential.append(await time(i)) }
        for i in [n / 2, 3, n - 1, n / 3, 7] { seeks.append(await time(i)) }
        print(String(format: "BENCH %d streams: first %.0f ms; sequential mean %.1f max %.1f ms "
                     + "(budget %.0f ms); seeks %@ ms", streams.count, first,
                     sequential.reduce(0, +) / Double(sequential.count), sequential.max()!,
                     1000 / fps, seeks.map { String(format: "%.0f", $0) }.joined(separator: " ")))
        XCTAssertLessThan(sequential.reduce(0, +) / Double(sequential.count), 1000 / fps)
    }
}
