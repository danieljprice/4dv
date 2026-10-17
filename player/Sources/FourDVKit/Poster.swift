import CoreGraphics
import CoreVideo
import Metal

/// Still image of a .4dv file's poster frame (spec section 3.6), for thumbnails.
public enum Poster {
    /// Poster time index: manifest.poster.frame, else the middle frame.
    public static func frame(of m: Manifest) -> Int {
        min(max(m.poster?.frame ?? m.time.frameCount / 2, 0), m.time.frameCount - 1)
    }

    /// Poster parameter position in scale space: manifest.poster.value, else the middle stream.
    public static func u(of bundle: Bundle4DV) -> Double {
        if let v = bundle.manifest.poster?.value { return bundle.axis.u(ofValue: v) }
        return bundle.axis.us[bundle.axis.us.count / 2]
    }

    /// Render the poster frame at the video's size, blending streams if the value lies between them.
    /// frame and u override the manifest's poster (u is in parameter scale space).
    public static func image(of bundle: Bundle4DV, frame: Int? = nil, u: Double? = nil) async throws -> CGImage {
        let m = bundle.manifest, f = frame ?? self.frame(of: m)
        let b = bundle.axis.bracket(u: u ?? self.u(of: bundle))
        func decode(_ k: Int) async throws -> CVPixelBuffer? {
            try await StreamDecoder(url: bundle.streamURL(k), fps: m.time.frameRate).frame(f)?.buffer
        }
        let a = try await decode(b.lower)
        let c = b.t > 0 && b.upper != b.lower ? try await decode(b.upper) : a
        guard a != nil, let renderer = BlendRenderer() else { throw PosterError.renderFailed }
        renderer.show(a, c, t: b.t, linearLight: m.parameter.blendSpace == "linear")
        guard let tex = renderer.renderOffscreen(width: m.video.width, height: m.video.height),
              let image = cgImage(tex) else { throw PosterError.renderFailed }
        return image
    }

    public enum PosterError: Error { case renderFailed }

    /// Copy a BGRA8 texture into a CGImage.
    static func cgImage(_ tex: MTLTexture) -> CGImage? {
        let bytesPerRow = tex.width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * tex.height)
        tex.getBytes(&bytes, bytesPerRow: bytesPerRow,
                     from: MTLRegionMake2D(0, 0, tex.width, tex.height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: tex.width, height: tex.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: space, bitmapInfo: info, provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
