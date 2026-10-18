import FourDVKit
import MetalKit
import SwiftUI

/// The 4DV player surface: video with floating transport controls and parameter slider.
/// Used by the app window and the Quick Look preview.
public struct PlayerView: View {
    @ObservedObject var engine: PlaybackEngine
    private let onViewCreated: ((MTKView) -> Void)?

    /// onViewCreated receives the Metal view once it exists (e.g. to find its window).
    public init(engine: PlaybackEngine, onViewCreated: ((MTKView) -> Void)? = nil) {
        self.engine = engine
        self.onViewCreated = onViewCreated
    }

    public var body: some View {
        // Everything floats over the video, so a window can keep the movie's aspect ratio.
        ZStack(alignment: .bottom) {
            MetalView(engine: engine, onCreate: onViewCreated)
            PlaybackHUD(engine: engine, bottomInset: ParameterBar.height + 2 * ParameterBar.margin)
            ParameterBar(engine: engine)
                .padding(ParameterBar.margin)
        }
        .background(Color.black)
    }
}

/// Parameter name, slider and current value, floating along the bottom of the video.
struct ParameterBar: View {
    @ObservedObject var engine: PlaybackEngine
    static let height: CGFloat = 36
    static let margin: CGFloat = 10

    /// "12 µm", but "30°" (no space before angle symbols).
    static func withUnits(_ v: String, _ u: String) -> String {
        u.isEmpty ? v : ["°", "′", "″"].contains(where: u.hasPrefix) ? v + u : "\(v) \(u)"
    }

    var body: some View {
        let p = engine.manifest.parameter
        HStack(spacing: 10) {
            Text(p.name)
            if engine.axis.us.count > 1 {
                Slider(value: $engine.paramU, in: engine.axis.uRange)
            }
            Text(Self.withUnits(String(format: "%.3g", engine.paramValue), p.units))
                .frame(minWidth: 70, alignment: .leading)
        }
        .monospacedDigit()
        .font(.callout)
        .padding(.horizontal, 16)
        .frame(height: Self.height)
        .modifier(HUDSurface(cornerRadius: Self.height / 2))
        .environment(\.colorScheme, .dark)
    }
}

/// Hosts the MTKView that the engine's BlendRenderer draws into.
struct MetalView: NSViewRepresentable {
    let engine: PlaybackEngine
    let onCreate: ((MTKView) -> Void)?

    final class Coordinator { var hooked: ObjectIdentifier? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        hook(view, context.coordinator)
        onCreate?(view)
        return view
    }

    /// Re-hook only when a different engine (file) is shown.
    func updateNSView(_ view: MTKView, context: Context) { hook(view, context.coordinator) }

    /// Draw explicitly whenever the engine has new frames: setNeedsDisplay alone never
    /// triggers a draw when the window was created before launch finished (Finder open).
    private func hook(_ view: MTKView, _ c: Coordinator) {
        guard c.hooked != ObjectIdentifier(engine) else { return }
        c.hooked = ObjectIdentifier(engine)
        engine.renderer.attach(to: view)
        engine.onDisplay = { [weak view] in view?.draw() }
        view.draw()
    }
}
