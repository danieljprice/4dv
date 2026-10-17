import AppKit
import FourDVKit
import MetalKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct FourDVPlayerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("4DV Player", id: "player") {
            ContentView()
                .environmentObject(AppModel.shared)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { AppModel.shared.showOpenPanel() }
                    .keyboardShortcut("o")
            }
        }
    }
}

/// Owns the open file and routes open requests (menu, Finder, drag and drop, command line).
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var engine: PlaybackEngine?
    @Published var errorMessage: String?
    let renderer = BlendRenderer()
    /// The player's Metal view; once it is in its window, size the window to the movie.
    weak var metalView: MTKView? {
        didSet { DispatchQueue.main.async { self.fitWindowToVideo() } }
    }

    var title: String { engine?.bundle.url.lastPathComponent ?? "4DV Player" }

    func open(_ url: URL) {
        dbg("open \(url.path)")
        guard let renderer else { errorMessage = "Metal is not available on this Mac"; return }
        engine?.pause()
        Task {
            do {
                let old = engine
                engine = try await PlaybackEngine.open(url, renderer: renderer)
                old?.bundle.removeTemporaryFiles()
                fitWindowToVideo()
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
            } catch {
                errorMessage = "Could not open \(url.lastPathComponent): \(error)"
            }
        }
    }

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "4dv") ?? .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    /// Size the window to the movie, as QuickTime does: actual size (1 pixel per
    /// point) unless that does not fit the screen, keeping the top-left corner
    /// fixed. Resizing then preserves the movie's aspect ratio.
    private func fitWindowToVideo() {
        guard let v = engine?.manifest.video, let window = metalView?.window else { return }
        let video = CGSize(width: v.width, height: v.height)
        window.contentAspectRatio = video
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(origin: .zero, size: video)
        let titleBar = window.frame.height - window.contentLayoutRect.height
        let scale = min(1, 0.9 * screen.width / video.width,
                        0.9 * (screen.height - titleBar) / video.height)
        let content = NSRect(x: 0, y: 0, width: (video.width * scale).rounded(),
                             height: (video.height * scale).rounded())
        var frame = window.frameRect(forContentRect: content)
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: true,
                        animate: window.isVisible)
    }

    /// QuickTime Player keyboard shortcuts (plus ↑ ↓ for the parameter); returns true if handled.
    func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard let e = engine, mods.isEmpty || mods == .option else { return false }
        let option = mods == .option
        switch event.keyCode {
        case 49 where !option: e.togglePlay()                               // space
        case 38 where !option: e.rewind()                                   // J
        case 40 where !option: e.pause()                                    // K
        case 37 where !option: e.isPlaying && e.rate > 0 ? e.fastForward() : e.play()   // L
        case 123: option ? e.seek(to: 0) : e.step(frames: -1)               // ⌥← start, ← back a frame
        case 124: option ? e.seek(to: e.frameCount - 1) : e.step(frames: 1) // ⌥→ end, → forward a frame
        case 125 where !option: e.step(streams: -1)                         // ↓ previous parameter stream
        case 126 where !option: e.step(streams: 1)                          // ↑ next parameter stream
        default: return false
        }
        return true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        dbg("didFinishLaunching windows=\(NSApp.windows.map { $0.className })")
        // Needed when run as a bare executable (swift run) rather than an .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { AppModel.shared.handleKey(event) } ? nil : event
        }
        // A file given on the command line, e.g. `swift run FourDVPlayer file.4dv`.
        if let arg = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            MainActor.assumeIsolated { AppModel.shared.open(URL(fileURLWithPath: arg)) }
        }
    }

    /// Files opened from Finder (double-click, Open With, drag onto the Dock icon).
    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first { MainActor.assumeIsolated { AppModel.shared.open(url) } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.engine?.bundle.removeTemporaryFiles() }
    }
}

/// Debug logging enabled by FOURDV_DEBUG.
func dbg(_ s: @autoclosure () -> String) {
    if ProcessInfo.processInfo.environment["FOURDV_DEBUG"] != nil { NSLog("4DV app: %@", s()) }
}
