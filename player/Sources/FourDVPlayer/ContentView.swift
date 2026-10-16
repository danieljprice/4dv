import FourDVKit
import MetalKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        // Everything floats over the video, so the window can keep the movie's aspect ratio.
        ZStack(alignment: .bottom) {
            MetalView(model: model)
            if let engine = model.engine {
                PlaybackHUD(engine: engine, bottomInset: ParameterBar.height + 2 * ParameterBar.margin)
                ParameterBar(engine: engine)
                    .padding(ParameterBar.margin)
            } else {
                Text("Open a .4dv file (⌘O) or drop one here")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 400, minHeight: 225)
        .background(Color.black)
        .navigationTitle(model.title)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url)
            return true
        }
        .alert("Error", isPresented: Binding(get: { model.errorMessage != nil },
                                             set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

/// Parameter slider floating along the bottom of the video.
struct ParameterBar: View {
    @ObservedObject var engine: PlaybackEngine
    static let height: CGFloat = 36
    static let margin: CGFloat = 10

    var body: some View {
        let p = engine.manifest.parameter
        HStack(spacing: 10) {
            Text(p.name)
            if engine.axis.us.count > 1 {
                Slider(value: $engine.paramU, in: engine.axis.uRange)
            }
            Text("\(String(format: "%.3g", engine.paramValue)) \(p.units)")
                .frame(minWidth: 90, alignment: .leading)
            Text(streamLabel)
                .foregroundStyle(.secondary)
                .help("Streams being blended; decode time of the last frame")
        }
        .monospacedDigit()
        .font(.callout)
        .padding(.horizontal, 16)
        .frame(height: Self.height)
        .modifier(HUDSurface(cornerRadius: Self.height / 2))
        .environment(\.colorScheme, .dark)
    }

    private var streamLabel: String {
        let b = engine.bracket
        return String(format: "streams %d–%d · %.0f%% · %.0f ms", b.lower, b.upper,
                      b.t * 100, engine.decodeMillis)
    }
}

/// Hosts the MTKView that the BlendRenderer draws into.
struct MetalView: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        dbg("makeNSView renderer=\(model.renderer != nil)")
        model.renderer?.attach(to: view)
        model.metalView = view
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {}
}
