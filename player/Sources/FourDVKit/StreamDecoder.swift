import AVFoundation
import CoreVideo

/// A decoded video frame and its index in the stream.
public struct DecodedFrame {
    public let index: Int
    public let buffer: CVPixelBuffer
}

/// Frame-accurate sequential decoder for one MP4 stream (hardware decode via AVAssetReader).
///
/// Reading forward is cheap; jumping backwards (or far ahead) restarts the
/// reader at the requested time, which decodes from the preceding keyframe.
/// Not thread-safe: use each instance from one thread at a time.
public final class StreamDecoder {
    public let fps: Double
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    /// Index the next sample from `output` is expected to have.
    private var nextIndex = Int.max
    /// Forward gaps up to this many frames are skipped by decoding instead of seeking.
    private let maxSkip = 12

    public init(url: URL, fps: Double) async throws {
        self.fps = fps
        asset = AVURLAsset(url: url)
        guard let t = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "4DV", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "no video track in \(url.lastPathComponent)"])
        }
        track = t
    }

    /// Decode frame `index`; returns nil past the end of the stream.
    public func frame(_ index: Int) -> DecodedFrame? {
        if index < nextIndex || index - nextIndex > maxSkip { restart(at: index) }
        while let sample = output?.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let i = Int((pts * fps).rounded())
            nextIndex = i + 1
            guard i >= index, let buf = CMSampleBufferGetImageBuffer(sample) else { continue }
            return DecodedFrame(index: i, buffer: buf)
        }
        nextIndex = Int.max  // reader exhausted: force a restart next time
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
        // Start a quarter frame into the requested frame. Starting earlier would include
        // the tail of the previous frame, whose timestamp AVAssetReader clips to the
        // range start, so it would be mistaken for the requested frame.
        let start = (Double(index) + 0.25) / fps
        r.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600_000),
                                  duration: .positiveInfinity)
        guard r.startReading() else { return }
        reader = r
        output = out
        nextIndex = index
    }
}
