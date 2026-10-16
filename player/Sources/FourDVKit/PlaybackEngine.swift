import Combine
import CoreVideo
import Foundation

/// Playback state for one .4dv file: time position, parameter position and the
/// play clock. Every stream is decoded in lockstep, so moving the parameter
/// only re-blends frames that are already decoded.
@MainActor
public final class PlaybackEngine: ObservableObject {
    public let bundle: Bundle4DV
    public let renderer: BlendRenderer
    public var manifest: Manifest { bundle.manifest }
    public var axis: ParameterAxis { bundle.axis }
    public var frameCount: Int { manifest.time.frameCount }

    /// Index of the frame on screen.
    @Published public private(set) var frameIndex = 0
    /// Parameter position in scale space (see ParameterAxis).
    @Published public var paramU: Double { didSet { redraw() } }
    @Published public private(set) var isPlaying = false
    @Published public var loop = true
    /// Wall-clock time of the last decode, for diagnostics.
    @Published public private(set) var decodeMillis = 0.0

    /// Called after new frames are handed to the renderer (the view redraws).
    public var onDisplay: (() -> Void)?

    private let decoder: FrameDecoder
    private var buffers: [CVPixelBuffer?] = []
    private var timer: Timer?
    private let logTiming = ProcessInfo.processInfo.environment["FOURDV_TIMING"] != nil

    public static func open(_ url: URL, renderer: BlendRenderer) async throws -> PlaybackEngine {
        let bundle = try Bundle4DV(url: url)
        let fps = bundle.manifest.time.frameRate
        var streams: [StreamDecoder] = []
        for u in bundle.streamURLs { streams.append(try await StreamDecoder(url: u, fps: fps)) }
        return PlaybackEngine(bundle: bundle, streams: streams, renderer: renderer)
    }

    private init(bundle: Bundle4DV, streams: [StreamDecoder], renderer: BlendRenderer) {
        self.bundle = bundle
        self.renderer = renderer
        self.paramU = bundle.axis.uRange.lowerBound
        decoder = FrameDecoder(streams: streams)
        decoder.onFrames = { [weak self] set in
            MainActor.assumeIsolated { self?.received(set) }
        }
        decoder.request(0)
    }

    // MARK: derived values for display

    public var paramValue: Double { axis.value(atU: paramU) }
    public var bracket: ParameterAxis.Bracket { axis.bracket(u: paramU) }

    /// Physical time of the current frame (time.values if given, else index / fps).
    public var timeValue: Double {
        manifest.time.values?[safe: frameIndex] ?? Double(frameIndex) / manifest.time.frameRate
    }

    // MARK: controls

    public func togglePlay() { isPlaying ? pause() : play() }

    public func play() {
        guard !isPlaying else { return }
        if frameIndex >= frameCount - 1 && !loop { seek(to: 0) }
        isPlaying = true
        let t = Timer(timeInterval: 1 / manifest.time.frameRate, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        decoder.request(frameIndex, prefetch: true)
    }

    public func pause() {
        isPlaying = false
        timer?.invalidate()
        timer = nil
    }

    public func seek(to index: Int) {
        decoder.request(min(max(index, 0), frameCount - 1), prefetch: isPlaying)
    }

    /// Step the time axis by `delta` frames (pauses playback).
    public func step(frames delta: Int) {
        pause()
        seek(to: frameIndex + delta)
    }

    /// Move the parameter to the neighbouring keyframe stream.
    public func step(streams delta: Int) {
        let k = axis.nearestIndex(u: paramU) + delta
        paramU = axis.us[min(max(k, 0), axis.us.count - 1)]
    }

    // MARK: internals

    private func tick() {
        var next = frameIndex + 1
        if next >= frameCount {
            guard loop else { pause(); return }
            next = 0
        }
        decoder.request(next, prefetch: true)
    }

    private func received(_ set: FrameDecoder.FrameSet) {
        frameIndex = set.index
        buffers = set.buffers
        decodeMillis = set.decodeMillis
        if logTiming { NSLog("4DV: frame %d decoded in %.1f ms", set.index, set.decodeMillis) }
        redraw()
    }

    private func redraw() {
        guard !buffers.isEmpty else { return }
        let b = bracket
        renderer.show(buffers[b.lower], buffers[b.upper], t: b.t,
                      linearLight: manifest.parameter.blendSpace == "linear")
        onDisplay?()
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
