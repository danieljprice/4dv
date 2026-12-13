import FourDVKit
import FourDVUI
import SwiftUI

/// One player window. `url` is the window's file: setting it (open request, drop) loads it.
struct ContentView: View {
    @Binding var url: URL?
    @StateObject private var model = PlayerModel()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if let engine = model.engine {
                PlayerView(engine: engine) { model.metalView = $0 }
            } else {
                Text("Open a .4dv file (⌘O) or drop one here")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
            }
        }
        .frame(minWidth: 400, minHeight: 225)
        .navigationTitle(model.title)
        .dropDestination(for: URL.self) { urls, _ in
            guard let first = urls.first else { return false }
            url = first.standardizedFileURL
            return true
        }
        .onAppear {
            OpenRouter.shared.register(model)
            sync()
            OpenRouter.shared.openWindow = { openWindow(id: "player", value: $0) }
        }
        .onChange(of: url) { sync() }
        .onDisappear {
            OpenRouter.shared.unregister(model)
            model.close()
        }
        .alert("Error", isPresented: Binding(get: { model.errorMessage != nil },
                                             set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    /// Load the window's file, or offer the window to the next open request if it has none.
    private func sync() {
        if let url { model.open(url) }
        OpenRouter.shared.setEmpty(model, adopt: url == nil ? { url = $0 } : nil)
    }
}
