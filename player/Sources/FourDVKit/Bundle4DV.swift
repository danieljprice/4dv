import Foundation

/// An opened .4dv file: its manifest plus a local MP4 file for every stream.
///
/// Streams are copied out of the archive into a private temporary directory,
/// which is removed when the bundle is released.
public final class Bundle4DV {
    public static let mimetype = "application/x-4dv"

    public let url: URL
    public let manifest: Manifest
    public let axis: ParameterAxis
    /// Local MP4 file for each manifest stream, same order.
    public let streamURLs: [URL]
    private let tempDir: URL

    public enum BundleError: Error, CustomStringConvertible {
        case notA4DV(String), missingEntry(String), compressed(String)
        public var description: String {
            switch self {
            case .notA4DV(let s): return "not a 4DV file: \(s)"
            case .missingEntry(let s): return "4DV file is missing '\(s)'"
            case .compressed(let s): return "'\(s)' is compressed; 4DV entries must be stored"
            }
        }
    }

    public init(url: URL) throws {
        self.url = url
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let zip = try ZipIndex(data: data)

        func bytes(_ name: String) throws -> Data {
            guard let e = zip[name] else { throw BundleError.missingEntry(name) }
            guard e.method == 0 else { throw BundleError.compressed(name) }
            return data.subdata(in: Int(e.dataOffset)..<Int(e.dataOffset + e.size))
        }

        guard zip.entries.first?.name == "mimetype",
              String(decoding: try bytes("mimetype"), as: UTF8.self) == Self.mimetype else {
            throw BundleError.notA4DV("missing '\(Self.mimetype)' mimetype entry")
        }
        manifest = try Manifest.parse(try bytes("manifest.json"))
        axis = ParameterAxis(values: manifest.streams.map(\.value),
                             scale: manifest.parameter.scale,
                             interpolation: manifest.parameter.interpolation)

        Self.removeStaleTemporaryDirectories()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "\(Self.tempPrefix)\(getpid())-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            streamURLs = try manifest.streams.enumerated().map { i, s in
                let dst = dir.appendingPathComponent(String(format: "%03d.mp4", i))
                try bytes(s.path).write(to: dst)
                return dst
            }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        tempDir = dir
    }

    deinit { removeTemporaryFiles() }

    /// Delete the extracted streams. Call before the process exits (deinit does not run then).
    public func removeTemporaryFiles() { try? FileManager.default.removeItem(at: tempDir) }

    private static let tempPrefix = "4dv-"

    /// Remove extraction directories left behind by player processes that no longer exist.
    static func removeStaleTemporaryDirectories() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path) else { return }
        for name in names where name.hasPrefix(tempPrefix) {
            // Directory names are "4dv-<pid>-<uuid>"; kill(pid, 0) fails if the process is gone.
            let pid = name.dropFirst(tempPrefix.count).split(separator: "-").first.flatMap { Int32($0) }
            if let pid, kill(pid, 0) != 0, errno == ESRCH {
                try? fm.removeItem(at: fm.temporaryDirectory.appendingPathComponent(name))
            }
        }
    }
}
