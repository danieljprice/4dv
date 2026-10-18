import CoreVideo
import VideoToolbox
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
        XCTAssertNil(b.manifest.poster)
    }

    func testStreamsAreExtractedLazily() throws {
        let b = try Bundle4DV(url: fixture)
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.tempDir.path))
        let u = try b.streamURL(3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: b.tempDir.path), ["003.mp4"])
        XCTAssertEqual(try b.streamURL(3), u)
        XCTAssertEqual(try b.allStreamURLs().count, 5)
        b.removeTemporaryFiles()
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.tempDir.path))
    }

    func testPosterDefaultsToMiddleFrameOfMiddleStream() async throws {
        let b = try Bundle4DV(url: fixture)
        XCTAssertEqual(Poster.frame(of: b.manifest), 30)
        XCTAssertEqual(b.axis.bracket(u: Poster.u(of: b)).lower, 2)
        let image = try await Poster.image(of: b)
        XCTAssertEqual([image.width, image.height], [640, 360])
        assertRGB(pixel(image, 600, 300), Self.background[2]!)
    }

    func testPosterBetweenStreamsIsBlended() async throws {
        let b = try Bundle4DV(url: fixture)
        let image = try await Poster.image(of: b, frame: 37, u: (b.axis.us[1] + b.axis.us[2]) / 2)
        assertRGB(pixel(image, 600, 300), zip(Self.background[1]!, Self.background[2]!).map { ($0 + $1) / 2 })
    }

    func testManifestDecodesPoster() throws {
        let json = """
        {"format":"4dv","version":"0.1","time":{"frame_rate":10,"frame_count":20},
         "parameter":{"name":"p"},"video":{"width":2,"height":2,"codec":"avc1"},
         "streams":[{"path":"a","value":1,"encoding":"full"},{"path":"b","value":2,"encoding":"full"}],
         "poster":{"frame":7,"value":1.5}}
        """
        let m = try Manifest.parse(Data(json.utf8))
        XCTAssertEqual(m.poster?.frame, 7)
        XCTAssertEqual(Poster.frame(of: m), 7)
    }

    /// RGB of one pixel of a CGImage (rendered into a known RGBA layout).
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return Array(px[0..<3])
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
        let d = try await StreamDecoder(url: b.streamURL(2), fps: 10)
        // forward, backwards across a keyframe boundary, small forward skip, then far jump
        for i in [0, 1, 37, 5, 8, 59] {
            let f = try XCTUnwrap(d.frame(i), "frame \(i)")
            XCTAssertEqual(f.index, i)
            XCTAssertEqual(CVPixelBufferGetWidth(f.buffer), 640)
        }
        XCTAssertNil(d.frame(60))
    }

    func testSeekReturnsTheRequestedPicture() async throws {
        // The white bar sweeps right with time: frame t covers x in [t*624/59, +16).
        // Pixels just inside each frame's bar and just inside the previous frame's
        // bar tell neighbouring frames apart.
        let b = try Bundle4DV(url: fixture)
        for i in [1, 30, 37, 8] {
            let d = try await StreamDecoder(url: b.streamURL(2), fps: 10)   // fresh: forces a seek
            let buf = try XCTUnwrap(d.frame(i)).buffer
            let x0 = i * 624 / 59
            XCTAssertEqual(bgra(buf, x0 + 14, 300)[1], 255, accuracy: 30, "frame \(i) bar")
            XCTAssertNotEqual(bgra(buf, x0 - 4, 300)[1], 255, "frame \(i) shows previous frame")
        }
    }

    func testAV1StreamsDecode() async throws {
        guard VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) else {
            throw XCTSkip("no AV1 decoder on this Mac")
        }
        let url = Bundle.module.url(forResource: "Fixtures/synth-av1", withExtension: "4dv")!
        let b = try Bundle4DV(url: url)
        XCTAssertEqual(b.manifest.video.codec, "av01")
        let d = try await StreamDecoder(url: b.streamURL(2), fps: 10)
        let buf = try XCTUnwrap(d.frame(37)).buffer
        XCTAssertEqual(bgra(buf, 37 * 624 / 59 + 14, 300)[1], 255, accuracy: 30)
        assertRGB(bgra(buf, 600, 300).prefix(3).reversed().map { UInt8($0) }, Self.background[2]!)
    }

    /// BGRA bytes of one pixel of a decoded frame.
    private func bgra(_ buf: CVPixelBuffer, _ x: Int, _ y: Int) -> [Double] {
        CVPixelBufferLockBaseAddress(buf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        let p = CVPixelBufferGetBaseAddress(buf)!.assumingMemoryBound(to: UInt8.self)
            .advanced(by: y * CVPixelBufferGetBytesPerRow(buf) + x * 4)
        return (0..<4).map { Double(p[$0]) }
    }

    func testAudioTrackExtracts() throws {
        let url = Bundle.module.url(forResource: "Fixtures/synth-audio", withExtension: "4dv")!
        let b = try Bundle4DV(url: url)
        XCTAssertEqual(b.manifest.audio?.codec, "mp4a")
        let audio = try XCTUnwrap(b.audioURL())
        XCTAssertTrue(FileManager.default.fileExists(atPath: audio.path))
        XCTAssertNil(try Bundle4DV(url: fixture).audioURL())
    }

    @MainActor
    func testAudioDrivesTheClock() async throws {
        let url = Bundle.module.url(forResource: "Fixtures/synth-audio", withExtension: "4dv")!
        let e = try await PlaybackEngine.open(url, renderer: XCTUnwrap(BlendRenderer()))
        let audio = try XCTUnwrap(e.audio)
        e.seek(to: 20)
        e.play()
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(audio.isPlaying)
        XCTAssertEqual(audio.currentTime, 3, accuracy: 0.4)          // started at frame 20 = 2 s
        XCTAssertEqual(Double(e.frameIndex), audio.currentTime * 10, accuracy: 2)
        e.fastForward()
        XCTAssertFalse(audio.isPlaying, "audio is silenced while scanning")
        e.pause()
        XCTAssertFalse(audio.isPlaying)
    }

    @MainActor
    func testScanRatesAndClockPlayback() async throws {
        let e = try await PlaybackEngine.open(fixture, renderer: XCTUnwrap(BlendRenderer()))
        // repeated fast-forward / rewind step through the QuickTime scan speeds
        e.fastForward(); XCTAssertEqual(e.rate, 2)
        e.fastForward(); XCTAssertEqual(e.rate, 5)
        e.rewind(); XCTAssertEqual(e.rate, -2)
        e.togglePlay(); XCTAssertFalse(e.isPlaying); XCTAssertEqual(e.rate, 1)

        // 10 fps at 1x: about 10 frames per second of wall-clock time
        e.seek(to: 0)
        e.play()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(Double(e.frameIndex), 10, accuracy: 3)
        // 5x for 0.6 s: about 30 more frames
        e.fastForward(); e.fastForward()
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertEqual(Double(e.frameIndex), 40, accuracy: 8)
        e.pause()
    }

    // Background colour identifies the stream: hsv(p/5, 0.6, 0.55) in RGB
    static let background: [Int: [Double]] = [1: [123, 140, 56], 2: [56, 140, 89]]

    func testDecodedPixelsMatchStream() async throws {
        let b = try Bundle4DV(url: fixture)
        let d = try await StreamDecoder(url: b.streamURL(2), fps: 10)
        let buf = try XCTUnwrap(d.frame(37)).buffer
        CVPixelBufferLockBaseAddress(buf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        let row = CVPixelBufferGetBaseAddress(buf)!.advanced(by: 300 * CVPixelBufferGetBytesPerRow(buf))
        let px = row.assumingMemoryBound(to: UInt8.self).advanced(by: 600 * 4)  // BGRA
        assertRGB([px[2], px[1], px[0]], Self.background[2]!)
    }

    func testGPUBlendIsHalfwayBetweenStreams() async throws {
        let b = try Bundle4DV(url: fixture)
        let d1 = try await StreamDecoder(url: b.streamURL(1), fps: 10)
        let d2 = try await StreamDecoder(url: b.streamURL(2), fps: 10)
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
        for u in try b.allStreamURLs() { streams.append(try await StreamDecoder(url: u, fps: fps)) }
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
