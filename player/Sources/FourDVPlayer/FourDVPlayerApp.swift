import AppKit
import FourDVKit
import MetalKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct FourDVPlayerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // One window per movie: the window's value is the file it shows (nil: empty window).
        // Asking for a file that is already open brings its window forward.
        WindowGroup("4DV Player", id: "player", for: URL.self) { $url in
            ContentView(url: $url)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { OpenRouter.shared.showOpenPanel() }
                    .keyboardShortcut("o")
            }
        }
    }
}

/// Routes open requests (menu, Finder, command line) to windows: an empty window takes the
/// file, otherwise a new window opens for it.
@MainActor
final class OpenRouter {
    static let shared = OpenRouter()

    /// Opens a window for a file; supplied by the first window, since only views can do so.
    var openWindow: ((URL) -> Void)? {
        didSet { let waiting = pending; pending = []; waiting.forEach(open) }
    }
    /// Empty windows, each with the closure that gives it a file.
    private var emptyWindows: [ObjectIdentifier: (URL) -> Void] = [:]
    private var models: [ObjectIdentifier: WeakModel] = [:]
    /// Requests that arrived before any window existed.
    private var pending: [URL] = []

    private struct WeakModel { weak var model: PlayerModel? }

    func register(_ model: PlayerModel) { models[ObjectIdentifier(model)] = WeakModel(model: model) }

    func unregister(_ model: PlayerModel) {
        models[ObjectIdentifier(model)] = nil
        emptyWindows[ObjectIdentifier(model)] = nil
    }

    /// Note whether a window is empty; `adopt` gives it a file.
    func setEmpty(_ model: PlayerModel, adopt: ((URL) -> Void)?) {
        emptyWindows[ObjectIdentifier(model)] = adopt
    }

    func open(_ url: URL) {
        let url = url.standardizedFileURL
        let live = models.values.compactMap(\.model)
        if let shown = live.first(where: { $0.url == url }) {
            shown.metalView?.window?.makeKeyAndOrderFront(nil)      // already open: show it
        } else if let empty = live.first(where: { emptyWindows[ObjectIdentifier($0)] != nil }) {
            let adopt = emptyWindows.removeValue(forKey: ObjectIdentifier(empty))
            empty.open(url)                 // claims the file at once, before the view updates
            adopt?(url)
        } else if let openWindow {
            openWindow(url)
        } else {
            pending.append(url)
        }
    }

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "4dv") ?? .data]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { panel.urls.forEach(open) }
    }

    /// The model of the window that has keyboard focus.
    var keyModel: PlayerModel? {
        models.values.compactMap(\.model).first { $0.metalView?.window === NSApp.keyWindow }
    }

    func removeTemporaryFiles() {
        models.values.forEach { $0.model?.engine?.bundle.removeTemporaryFiles() }
    }
}

/// One window's movie: owns the open file and its renderer.
@MainActor
final class PlayerModel: ObservableObject {
    @Published private(set) var engine: PlaybackEngine?
    @Published var errorMessage: String?
    private(set) var url: URL?
    let renderer = BlendRenderer()
    /// The player's Metal view; once it is in its window, size the window to the movie.
    weak var metalView: MTKView? {
        didSet { DispatchQueue.main.async { self.fitWindowToVideo() } }
    }

    var title: String { engine?.bundle.url.lastPathComponent ?? "4DV Player" }

    func open(_ url: URL) {
        dbg("open \(url.path)")
        guard let renderer else { errorMessage = "Metal is not available on this Mac"; return }
        guard url != self.url else { return }
        self.url = url
        engine?.pause()
        Task {
            do {
                let old = engine
                engine = try await PlaybackEngine.open(url, renderer: renderer)
                old?.bundle.removeTemporaryFiles()
                fitWindowToVideo()
                dbg("opened \(url.lastPathComponent), windows=\(NSApp.windows.filter(\.isVisible).count)")
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
            } catch {
                self.url = nil
                errorMessage = "Could not open \(url.lastPathComponent): \(error)"
            }
        }
    }

    /// Stop playback and delete unpacked streams when the window closes.
    func close() {
        engine?.pause()
        engine?.bundle.removeTemporaryFiles()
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
            MainActor.assumeIsolated { OpenRouter.shared.keyModel?.handleKey(event) ?? false } ? nil : event
        }
        // Files given on the command line, e.g. `swift run FourDVPlayer a.4dv b.4dv`.
        let files = CommandLine.arguments.dropFirst().filter { $0.hasSuffix(".4dv") }
        MainActor.assumeIsolated { files.forEach { OpenRouter.shared.open(URL(fileURLWithPath: $0)) } }
    }

    /// Files opened from Finder (double-click, Open With, drag onto the Dock icon).
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { urls.forEach(OpenRouter.shared.open) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { OpenRouter.shared.removeTemporaryFiles() }
    }
}

/// Debug logging enabled by FOURDV_DEBUG.
func dbg(_ s: @autoclosure () -> String) {
    if ProcessInfo.processInfo.environment["FOURDV_DEBUG"] != nil { NSLog("4DV app: %@", s()) }
}
