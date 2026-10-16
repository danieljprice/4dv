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
    weak var metalView: MTKView? { didSet { dbg("metalView set \(String(describing: metalView))"); hookDisplay() } }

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
                hookDisplay()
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

    /// Redraw the Metal view whenever the engine has new frames.
    /// Draws explicitly: setNeedsDisplay alone never triggers a draw when the window
    /// was created before launch finished (e.g. opening a file from Finder).
    private func hookDisplay() {
        dbg("hookDisplay engine=\(engine != nil) view=\(metalView != nil)")
        engine?.onDisplay = { [weak self] in self?.metalView?.draw() }
        metalView?.draw()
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

    /// Keyboard shortcuts; returns true if the key was handled.
    func handleKey(_ event: NSEvent) -> Bool {
        guard let e = engine, event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else { return false }
        switch event.keyCode {
        case 49: e.togglePlay()          // space
        case 123: e.step(frames: -1)     // left arrow
        case 124: e.step(frames: 1)      // right arrow
        case 125: e.step(streams: -1)    // down arrow
        case 126: e.step(streams: 1)     // up arrow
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
