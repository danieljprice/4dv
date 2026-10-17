import AppKit
import FourDVKit
import FourDVUI
import QuickLookUI
import SwiftUI

/// Quick Look preview (space bar, Finder preview pane): the full player surface, autoplaying.
@objc(FourDVPreviewController)
final class PreviewViewController: NSViewController, QLPreviewingController {
    private var engine: PlaybackEngine?

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        Task { @MainActor in
            do {
                guard let renderer = BlendRenderer() else { throw PreviewError.noMetal }
                let e = try await PlaybackEngine.open(url, renderer: renderer)
                engine = e
                let host = NSHostingView(rootView: PlayerView(engine: e))
                host.frame = view.bounds
                host.autoresizingMask = [.width, .height]
                view.addSubview(host)
                preferredContentSize = NSSize(width: e.manifest.video.width,
                                              height: e.manifest.video.height)
                e.loop = true
                e.play()
                handler(nil)
            } catch {
                handler(error)
            }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        engine?.pause()
    }

    enum PreviewError: Error { case noMetal }
}
