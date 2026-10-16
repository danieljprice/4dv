import CoreVideo
import Foundation

/// Decodes frame i of every stream in lockstep on a background queue.
///
/// Requests are coalesced: while a decode is running only the most recent
/// request is kept, so fast scrubbing never builds a backlog. During playback
/// the following frame is prefetched so it is ready when the clock ticks.
public final class FrameDecoder {
    /// All streams' buffers for one time index (nil where a stream ended early).
    public struct FrameSet {
        public let index: Int
        public let buffers: [CVPixelBuffer?]
        public let decodeMillis: Double
    }

    /// Called on the main queue with each completed request.
    public var onFrames: ((FrameSet) -> Void)?

    private let streams: [StreamDecoder]
    private let queue = DispatchQueue(label: "4dv.decode", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: (index: Int, prefetch: Bool)?   // guarded by lock
    private var busy = false                             // guarded by lock
    private var prefetched: FrameSet?                    // used only on queue

    public init(streams: [StreamDecoder]) { self.streams = streams }

    /// Ask for frame `index`; with `prefetch`, frame index+1 is decoded afterwards.
    public func request(_ index: Int, prefetch: Bool = false) {
        lock.lock()
        pending = (index, prefetch)
        let start = !busy
        busy = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    private func drain() {
        while let job = takePending() {
            let set = prefetched?.index == job.index ? prefetched! : decodeAll(job.index)
            prefetched = nil
            DispatchQueue.main.async { self.onFrames?(set) }
            if job.prefetch && !hasPending() { prefetched = decodeAll(job.index + 1) }
        }
    }

    private func takePending() -> (index: Int, prefetch: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard let job = pending else { busy = false; return nil }
        pending = nil
        return job
    }

    private func hasPending() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pending != nil
    }

    /// Decode one frame from every stream concurrently.
    private func decodeAll(_ index: Int) -> FrameSet {
        let t0 = CFAbsoluteTimeGetCurrent()
        var out = [CVPixelBuffer?](repeating: nil, count: streams.count)
        out.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: streams.count) { k in
                base[k] = streams[k].frame(index)?.buffer
            }
        }
        return FrameSet(index: index, buffers: out,
                        decodeMillis: (CFAbsoluteTimeGetCurrent() - t0) * 1000)
    }
}
