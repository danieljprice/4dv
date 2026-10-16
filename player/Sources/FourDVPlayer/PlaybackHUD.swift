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

    private static let idleSeconds = 2.5

    var body: some View {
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
        }
        .onChange(of: engine.isPlaying) { _, playing in playing ? scheduleHide() : reveal() }
    }

    private var panel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 22) {
                hudButton(engine.loop ? "repeat.circle.fill" : "repeat", size: 15,
                          help: "Loop", active: engine.loop) { engine.loop.toggle() }
                hudButton("backward.frame.fill", size: 17, help: "Previous frame (←)") {
                    engine.step(frames: -1)
                }
                PlayButton(isPlaying: engine.isPlaying, action: engine.togglePlay)
                hudButton("forward.frame.fill", size: 17, help: "Next frame (→)") {
                    engine.step(frames: 1)
                }
                Text("\(engine.frameIndex + 1)/\(engine.frameCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
                    .help("Frame")
            }
            HStack(spacing: 8) {
                Text(clock(elapsed))
                ProgressLine(fraction: progress)
                Text("-" + clock(duration - elapsed))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(width: 360)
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

    /// m:ss.d, as used for elapsed and remaining time.
    private func clock(_ t: Double) -> String {
        let t = max(t, 0)
        return String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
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

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            GlassEffectContainer {
                content.glassEffect(.regular, in: shape)
            }
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.12)))
                .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        }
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
        Group {
            if #available(macOS 26, *) {
                Button(action: action) { icon }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
            } else {
                Button(action: action) { icon }
                    .buttonStyle(.plain)
                    .background(.white.opacity(0.18), in: Circle())
            }
        }
        .help("Play / pause (space)")
    }
}

/// Thin, display-only playback position line (QuickTime style).
struct ProgressLine: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white.opacity(0.85))
                    .frame(width: max(3, geo.size.width * fraction))
            }
        }
        .frame(height: 3)
    }
}
