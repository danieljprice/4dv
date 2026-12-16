import CoreGraphics
import FourDVKit
import QuickLookThumbnailing

/// Finder icon / Quick Look thumbnail: the file's poster frame, badged "4DV".
@objc(FourDVThumbnailProvider)
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        Task {
            do {
                let image = try await Poster.image(of: Bundle4DV(url: request.fileURL))
                let size = Self.fit(CGSize(width: image.width, height: image.height),
                                    in: request.maximumSize)
                let reply = QLThumbnailReply(contextSize: size) { ctx in
                    ctx.interpolationQuality = .high
                    // Fill the whole bitmap: on Retina requests the context is size * scale
                    // pixels but not scaled to match, so a rect in points covers only a corner.
                    let pixels = CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height)
                    ctx.draw(image, in: ctx.convertToUserSpace(pixels))
                    return true
                }
                reply.extensionBadge = "4DV"
                handler(reply, nil)
            } catch {
                handler(nil, error)
            }
        }
    }

    /// Largest size with the image's aspect ratio that fits in bounds.
    static func fit(_ image: CGSize, in bounds: CGSize) -> CGSize {
        let s = min(bounds.width / image.width, bounds.height / image.height)
        return CGSize(width: (image.width * s).rounded(), height: (image.height * s).rounded())
    }
}

