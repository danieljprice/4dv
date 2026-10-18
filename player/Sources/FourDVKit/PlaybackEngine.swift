import AVFoundation
import Combine
import CoreVideo
import QuartzCore
import Foundation

/// Playback state for one .4dv file: time position, parameter position and the
/// play clock. Every stream is decoded in lockstep, so moving the parameter
/// only re-blends frames that are already decoded. At normal speed the audio
/// track (if any) is the clock, keeping lips in sync.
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
    /// Playback speed while playing: 1 is normal, negative plays backwards.
    @Published public private(set) var rate = 1.0
    /// Wall-clock time of the last decode, for diagnostics.
    @Published public private(set) var decodeMillis = 0.0

    /// Called after new frames are handed to the renderer (the view redraws).
    public var onDisplay: (() -> Void)?

    private let decoder: FrameDecoder
    /// Sound track, played at normal speed only.
    let audio: AVAudioPlayer?
    /// True once the audio has been started for the current normal-speed run.
    private var audioStarted = false
    private var buffers: [CVPixelBuffer?] = []
    private var timer: Timer?
    /// Play clock: frame shown at a host time; the frame due later follows from rate and fps.
    private var anchor: (frame: Int, time: CFTimeInterval) = (0, 0)
    /// Most recently requested frame (frameIndex catches up when it is decoded).
    private var requested = 0
    private let logTiming = ProcessInfo.processInfo.environment["FOURDV_TIMING"] != nil

    public static func open(_ url: URL, renderer: BlendRenderer) async throws -> PlaybackEngine {
        let bundle = try Bundle4DV(url: url)
        let fps = bundle.manifest.time.frameRate
        var streams: [StreamDecoder] = []
        for u in try bundle.allStreamURLs() { streams.append(try await StreamDecoder(url: u, fps: fps)) }
        let audio = try bundle.audioURL().map { try AVAudioPlayer(contentsOf: $0) }
        audio?.prepareToPlay()
        return PlaybackEngine(bundle: bundle, streams: streams, renderer: renderer, audio: audio)
    }

    private init(bundle: Bundle4DV, streams: [StreamDecoder], renderer: BlendRenderer,
                 audio: AVAudioPlayer?) {
        self.bundle = bundle
        self.audio = audio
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

    /// Scan speeds stepped through by repeated fast-forward / rewind (as in QuickTime).
    public static let scanRates: [Double] = [2, 5, 10, 30, 60]

    public func togglePlay() { isPlaying ? pause() : play() }

    /// Play at `rate` times normal speed; negative rates play backwards.
    public func play(rate r: Double = 1) {
        if !isPlaying && r > 0 && requested >= frameCount - 1 && !loop { requestFrame(0) }
        rate = r
        anchor = (requested, CACurrentMediaTime())
        isPlaying = true
        if timer == nil {
            // Tick faster than the frame rate; the clock decides which frame is due.
            let t = Timer(timeInterval: 1 / max(60, manifest.time.frameRate), repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        requestFrame(requested)
        syncAudio()
    }

    public func pause() {
        isPlaying = false
        rate = 1
        timer?.invalidate()
        timer = nil
        syncAudio()
    }

    /// Whether the file has a sound track.
    public var hasAudio: Bool { audio != nil }

    /// Scan forward, faster with each call: 2x, 5x, 10x, 30x, 60x.
    public func fastForward() {
        play(rate: Self.nextScanRate(after: isPlaying && rate > 1 ? rate : nil))
    }

    /// Scan backwards, faster with each call.
    public func rewind() {
        play(rate: -Self.nextScanRate(after: isPlaying && rate < 0 ? -rate : nil))
    }

    static func nextScanRate(after r: Double?) -> Double {
        guard let r else { return scanRates[0] }
        return scanRates.first { $0 > r } ?? scanRates.last!
    }

    public func seek(to index: Int) {
        let i = min(max(index, 0), frameCount - 1)
        requestFrame(i)
        if isPlaying { anchor = (i, CACurrentMediaTime()) }
        syncAudio()
    }

    /// Step the time axis by `delta` frames (pauses playback).
    public func step(frames delta: Int) {
        pause()
        seek(to: requested + delta)
    }

    /// Move the parameter to the neighbouring keyframe stream.
    public func step(streams delta: Int) {
        let k = axis.nearestIndex(u: paramU) + delta
        paramU = axis.us[min(max(k, 0), axis.us.count - 1)]
    }

    // MARK: internals

    /// Show the frame due now according to the play clock (frames are dropped if
    /// decoding falls behind, rather than slowing playback down).
    private func tick() {
        let elapsed = CACurrentMediaTime() - anchor.time
        let fps = manifest.time.frameRate
        var target = anchor.frame + Int((elapsed * fps * rate).rounded(.down))
        if let audio, audioStarted {
            // the audio clock leads at normal speed; when it has finished, we are at the end
            target = audio.isPlaying ? Int((audio.currentTime * fps).rounded(.down)) : frameCount
        }
        if target >= frameCount || target < 0 {
            guard loop else {
                requestFrame(min(max(target, 0), frameCount - 1))
                pause()
                return
            }
            target = target < 0 ? frameCount - 1 : 0
            anchor = (target, CACurrentMediaTime())
            requested = target
            syncAudio()
        }
        if target != requested { requestFrame(target) }
    }

    /// Play the audio from the requested frame at normal speed; silence it otherwise.
    private func syncAudio() {
        guard let audio else { return }
        if isPlaying && rate == 1 {
            audio.currentTime = Double(requested) / manifest.time.frameRate
            audioStarted = audio.play()
        } else {
            audio.pause()
            audioStarted = false
        }
    }

    /// Ask the decoder for frame i; prefetch the next frame during normal playback.
    private func requestFrame(_ i: Int) {
        requested = i
        decoder.request(i, prefetch: isPlaying && rate == 1)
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
