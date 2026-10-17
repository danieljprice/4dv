import AVFoundation
import CoreVideo

/// A decoded video frame and its index in the stream.
public struct DecodedFrame {
    public let index: Int
    public let buffer: CVPixelBuffer
}

/// Frame-accurate sequential decoder for one MP4 stream (hardware decode via AVAssetReader).
///
/// Reading forward is cheap; jumping backwards (or far ahead) restarts the reader
/// at the requested time. Where the decoder cannot start between keyframes
/// (AVFoundation's AV1 decoder), restarts begin at the preceding keyframe instead.
/// Not thread-safe: use each instance from one thread at a time.
public final class StreamDecoder {
    public let fps: Double
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    /// Index the next sample from `output` is expected to have.
    private var nextIndex = Int.max
    /// Indices of keyframes (sync samples), ascending; empty if the file does not say.
    private var keyframes: [Int] = []
    /// Set once a restart between keyframes has failed; later restarts use keyframes.
    private var startAtKeyframes = false
    /// Forward gaps up to this many frames are decoded through: cheaper than
    /// restarting the reader, which costs of order 100 ms.
    private let maxSkip = 12

    public init(url: URL, fps: Double) async throws {
        self.fps = fps
        asset = AVURLAsset(url: url)
        guard let t = try await asset.loadTracks(withMediaType: .video).first else {
            throw Self.error("no video track in \(url.lastPathComponent)")
        }
        track = t
        keyframes = try await Self.keyframeIndices(of: t, fps: fps)
        // Fail early, with the codec named, if this Mac cannot decode the stream
        // (e.g. AV1 on Macs without AV1 hardware).
        guard frame(0) != nil else {
            let codec = try await t.load(.formatDescriptions).first
                .map { Self.fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? "unknown"
            throw Self.error("this Mac cannot decode the '\(codec)' video in \(url.lastPathComponent)"
                             + (reader?.error.map { " (\($0.localizedDescription))" } ?? ""))
        }
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "4DV", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .ascii) ?? "\(code)"
    }

    /// Frame indices of the track's sync samples, from its sample table.
    private static func keyframeIndices(of track: AVAssetTrack, fps: Double) async throws -> [Int] {
        guard try await track.load(.canProvideSampleCursors),
              let c = track.makeSampleCursorAtFirstSampleInDecodeOrder() else { return [] }
        var frames: [Int] = []
        repeat {
            if c.currentSampleSyncInfo.sampleIsFullSync.boolValue {
                frames.append(Int((c.presentationTimeStamp.seconds * fps).rounded()))
            }
        } while c.stepInDecodeOrder(byCount: 1) == 1
        return frames.sorted()
    }

    /// The keyframe at or before frame i (nil if unknown).
    private func keyframe(before i: Int) -> Int? {
        keyframes.isEmpty ? nil : (keyframes.last { $0 <= i } ?? 0)
    }

    /// Decode frame `index`; returns nil past the end of the stream.
    public func frame(_ index: Int) -> DecodedFrame? {
        if index < nextIndex || index - nextIndex > maxSkip { restart(at: index) }
        if let f = readForward(to: index) { return f }
        // A restart between keyframes the decoder rejects fails at once: retry from a keyframe
        if reader?.status == .failed, !startAtKeyframes, !keyframes.isEmpty {
            startAtKeyframes = true
            restart(at: index)
            return readForward(to: index)
        }
        return nil
    }

    /// Read samples until frame `index` (or a later one) arrives.
    private func readForward(to index: Int) -> DecodedFrame? {
        while let sample = output?.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let i = Int((pts * fps).rounded())
            nextIndex = i + 1
            guard i >= index, let buf = CMSampleBufferGetImageBuffer(sample) else { continue }
            return DecodedFrame(index: i, buffer: buf)
        }
        nextIndex = Int.max  // reader exhausted or failed: force a restart next time
        return nil
    }

    private func restart(at index: Int) {
        reader?.cancelReading()
        reader = nil
        output = nil
        guard let r = try? AVAssetReader(asset: asset) else { return }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        out.alwaysCopiesSampleData = false
        guard r.canAdd(out) else { return }
        r.add(out)
        // Start a quarter frame into the first frame wanted. Starting earlier would include
        // the tail of the previous frame, whose timestamp AVAssetReader clips to the range
        // start, so it would be mistaken for the frame wanted.
        let first = startAtKeyframes ? keyframe(before: index) ?? index : index
        let start = (Double(first) + 0.25) / fps
        r.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600_000),
                                  duration: .positiveInfinity)
        guard r.startReading() else { return }
        reader = r
        output = out
        nextIndex = first
    }
}
