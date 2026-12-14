import FourDVKit
import SwiftUI

/// QuickTime-style floating transport controls over the video.
///
/// Shown while paused, while the pointer is over the panel, and briefly after
/// the mouse moves; fades out during playback once the mouse is idle.
struct PlaybackHUD: View {
    @ObservedObject var engine: PlaybackEngine
    /// Space kept free below the panel (for the parameter bar).
    var bottomInset: CGFloat = 24
    @State private var visible = true
    @State private var overPanel = false
    @State private var hideTask: Task<Void, Never>?
    @State private var resumeAfterScrub = false
    /// Where the user has dragged the panel to, relative to its home position.
    @State private var offset = CGSize.zero
    @State private var dragStart: CGSize?

    private static let idleSeconds = 2.5
    /// Width of the slots either side of the transport buttons (keeps play centred).
    private static let sideWidth: CGFloat = 34
    /// Size of the panel (its height is approximate), used to keep it inside the video.
    private static let panelSize = CGSize(width: 360, height: 92)

    private var rateLabel: String {
        guard engine.isPlaying, engine.rate != 1 else { return "" }
        return (engine.rate < 0 ? "−" : "") + "\(Int(abs(engine.rate)))×"
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                // Transparent layer over the whole video, used only to track the mouse
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active: reveal()
                        case .ended: if engine.isPlaying { hide() }
                        }
                    }
                panel
                    .onHover { overPanel = $0; if $0 { reveal() } else { scheduleHide() } }
                    .opacity(visible ? 1 : 0)
                    .allowsHitTesting(visible)
                    .padding(.bottom, bottomInset)
                    .offset(clamped(offset, in: geo.size))
                    .gesture(drag(in: geo.size))
            }
        }
        .onChange(of: engine.isPlaying) { _, playing in playing ? scheduleHide() : reveal() }
    }

    /// Dragging the panel by its background moves it, as in QuickTime Player (the buttons
    /// and the timeline keep their own clicks and drags).
    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                let start = dragStart ?? clamped(offset, in: size)
                dragStart = start
                offset = clamped(CGSize(width: start.width + value.translation.width,
                                        height: start.height + value.translation.height), in: size)
            }
            .onEnded { _ in dragStart = nil }
    }

    /// The panel's displacement from its home at the bottom centre, kept inside the video.
    private func clamped(_ offset: CGSize, in size: CGSize) -> CGSize {
        let reachX = max(0, (size.width - Self.panelSize.width) / 2)
        let reachUp = max(0, size.height - bottomInset - Self.panelSize.height)
        return CGSize(width: min(max(offset.width, -reachX), reachX),
                      height: min(max(offset.height, -reachUp), 0))
    }

    private var panel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 22) {
                hudButton(engine.loop ? "repeat.circle.fill" : "repeat", size: 15,
                          help: "Loop", active: engine.loop) { engine.loop.toggle() }
                    .frame(width: Self.sideWidth)
                hudButton("backward.fill", size: 19, help: "Rewind (J)", action: engine.rewind)
                PlayButton(isPlaying: engine.isPlaying, action: engine.togglePlay)
                hudButton("forward.fill", size: 19, help: "Fast forward (L)", action: engine.fastForward)
                // scan speed, shown while rewinding or fast-forwarding
                Text(rateLabel)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Self.sideWidth)
            }
            HStack(spacing: 8) {
                Text(physicalTime?.now ?? clock(elapsed))
                Timeline(fraction: progress, onScrub: scrub, onScrubEnd: endScrub)
                Text(physicalTime?.end ?? "-" + clock(duration - elapsed))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(width: Self.panelSize.width)
        .modifier(HUDSurface(cornerRadius: 24))
        .environment(\.colorScheme, .dark)
    }

    private func hudButton(_ symbol: String, size: CGFloat, help: String, active: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : .white)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: timing

    private var fps: Double { engine.manifest.time.frameRate }
    private var elapsed: Double { Double(engine.frameIndex) / fps }
    private var duration: Double { Double(engine.frameCount) / fps }
    private var progress: Double {
        engine.frameCount > 1 ? Double(engine.frameIndex) / Double(engine.frameCount - 1) : 0
    }

    /// Physical time of the current and last frames, when the manifest gives time values
    /// (e.g. "-42,100 yr" and "+100,000 yr"), shown in place of the playback clock.
    private var physicalTime: (now: String, end: String)? {
        let time = engine.manifest.time
        guard let values = time.values, let last = values.last else { return nil }
        let now = values[min(max(engine.frameIndex, 0), values.count - 1)]
        return (physical(now, time.units), physical(last, time.units))
    }

    /// A time value to three significant figures, signed, with its units.
    private func physical(_ x: Double, _ units: String) -> String {
        let s = x.formatted(.number.precision(.significantDigits(3))
            .sign(strategy: .always(includingZero: false)))
        return units.isEmpty ? s : "\(s) \(units)"
    }

    /// m:ss.d, as used for elapsed and remaining time.
    private func clock(_ t: Double) -> String {
        let t = max(t, 0)
        return String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }

    // MARK: scrubbing

    /// Seek to a timeline fraction; playback pauses while the user drags.
    private func scrub(_ fraction: Double) {
        if engine.isPlaying {
            resumeAfterScrub = true
            engine.pause()
        }
        engine.seek(to: Int((fraction * Double(engine.frameCount - 1)).rounded()))
    }

    private func endScrub() {
        if resumeAfterScrub { engine.play() }
        resumeAfterScrub = false
    }

    // MARK: show / hide

    private func reveal() {
        withAnimation(.easeOut(duration: 0.15)) { visible = true }
        scheduleHide()
    }

    private func hide() {
        hideTask?.cancel()
        withAnimation(.easeIn(duration: 0.4)) { visible = false }
    }

    /// Hide after the mouse has been idle, unless paused or the pointer is on the panel.
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleSeconds))
            if !Task.isCancelled && engine.isPlaying && !overPanel { hide() }
        }
    }
}

/// Panel background: Liquid Glass on macOS 26+, frosted material before that.
struct HUDSurface: ViewModifier {
    let cornerRadius: CGFloat
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }

    // The compiler check lets the package build with an SDK older than macOS 26,
    // which has no Liquid Glass; the result then always uses the frosted material.
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            GlassEffectContainer {
                content.glassEffect(.regular, in: shape)
            }
        } else {
            frosted(content)
        }
        #else
        frosted(content)
        #endif
    }

    private func frosted(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.12)))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
}

/// Large round play/pause button: interactive Liquid Glass on macOS 26+.
struct PlayButton: View {
    let isPlaying: Bool
    let action: () -> Void
    private let diameter: CGFloat = 46

    var body: some View {
        let icon = Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(.white)
            // optical centring: the play triangle looks left-heavy when centred exactly
            .offset(x: isPlaying ? 0 : 1.5)
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
            .contentTransition(.symbolEffect(.replace))
        let button = Button(action: action) { icon }.buttonStyle(.plain)
        Group {
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                button.glassEffect(.regular.interactive(), in: Circle())
            } else {
                tinted(button)
            }
            #else
            tinted(button)
            #endif
        }
        .help("Play / pause (space)")
    }

    /// Plain translucent disc, used where Liquid Glass is unavailable.
    private func tinted(_ button: some View) -> some View {
        button.background(.white.opacity(0.18), in: Circle())
    }
}

/// QuickTime-style timeline: a thin bar that thickens and shows a playhead on hover;
/// click to jump, drag to scrub.
struct Timeline: View {
    let fraction: Double
    let onScrub: (Double) -> Void
    let onScrubEnd: () -> Void
    @State private var hovering = false
    /// Position under the pointer while dragging, shown ahead of the decoded frame.
    @State private var dragFraction: Double?

    var body: some View {
        GeometryReader { geo in
            let f = min(max(dragFraction ?? fraction, 0), 1)
            let active = hovering || dragFraction != nil
            let thickness: CGFloat = active ? 6 : 3
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                    .frame(height: thickness)
                Capsule().fill(.white.opacity(0.85))
                    .frame(width: max(thickness, geo.size.width * f), height: thickness)
                if active {
                    Circle().fill(.white)
                        .frame(width: 12, height: 12)
                        .shadow(color: .black.opacity(0.3), radius: 2)
                        .offset(x: geo.size.width * f - 6)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let x = min(max(g.location.x / max(geo.size.width, 1), 0), 1)
                    dragFraction = x
                    onScrub(x)
                }
                .onEnded { _ in
                    dragFraction = nil
                    onScrubEnd()
                })
            .animation(.easeOut(duration: 0.12), value: active)
        }
        .frame(height: 16)   // generous hit area around the thin bar
        .onHover { hovering = $0 }
        .help("Drag to scrub")
    }
}
