import Foundation

/// An opened .4dv file: its manifest, with each stream available as a local MP4 file.
///
/// Streams are copied out of the archive on first use into a private temporary
/// directory, which is removed when the bundle is released.
public final class Bundle4DV {
    public static let mimetype = "application/x-4dv"

    public let url: URL
    public let manifest: Manifest
    public let axis: ParameterAxis
    let tempDir: URL
    private let data: Data          // memory-mapped archive
    private let zip: ZipIndex
    private var extracted: [Int: URL] = [:]
    private let lock = NSLock()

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
        data = try Data(contentsOf: url, options: .alwaysMapped)
        zip = try ZipIndex(data: data)
        guard zip.entries.first?.name == "mimetype",
              String(decoding: try Self.bytes("mimetype", data, zip), as: UTF8.self) == Self.mimetype
        else { throw BundleError.notA4DV("missing '\(Self.mimetype)' mimetype entry") }
        manifest = try Manifest.parse(try Self.bytes("manifest.json", data, zip))
        axis = ParameterAxis(values: manifest.streams.map(\.value),
                             scale: manifest.parameter.scale,
                             interpolation: manifest.parameter.interpolation)
        Self.removeStaleTemporaryDirectories()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "\(Self.tempPrefix)\(getpid())-\(UUID().uuidString)", isDirectory: true)
    }

    deinit { removeTemporaryFiles() }

    /// Local MP4 file for stream i, extracted from the archive on first use.
    public func streamURL(_ i: Int) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        return try extract(manifest.streams[i].path, as: String(format: "%03d.mp4", i), key: i)
    }

    /// Copy an entry to the temporary directory once; `key` identifies it in the cache.
    private func extract(_ entry: String, as name: String, key: Int) throws -> URL {
        if let u = extracted[key] { return u }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let dst = tempDir.appendingPathComponent(name)
        try Self.bytes(entry, data, zip).write(to: dst)
        extracted[key] = dst
        return dst
    }

    /// Local MP4 file of the audio track, extracted on first use (nil without audio).
    public func audioURL() throws -> URL? {
        guard let a = manifest.audio else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return try extract(a.path, as: "audio.m4a", key: -1)
    }

    /// Local MP4 files for every stream, in manifest order.
    public func allStreamURLs() throws -> [URL] {
        try manifest.streams.indices.map(streamURL)
    }

    /// Delete the extracted streams. Call before the process exits (deinit does not run then).
    public func removeTemporaryFiles() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: tempDir)
        extracted = [:]
    }

    /// Contents of a STORED entry.
    private static func bytes(_ name: String, _ data: Data, _ zip: ZipIndex) throws -> Data {
        guard let e = zip[name] else { throw BundleError.missingEntry(name) }
        guard e.method == 0 else { throw BundleError.compressed(name) }
        return data.subdata(in: Int(e.dataOffset)..<Int(e.dataOffset + e.size))
    }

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
