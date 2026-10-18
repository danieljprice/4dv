import Foundation

/// The 4DV manifest (manifest.json). Optional keys take their spec defaults;
/// unknown keys are ignored.
public struct Manifest: Decodable {
    public static let supportedMajorVersion = 0
    public static let supportedEncodings: Set<String> = ["full"]

    public struct Time: Decodable {
        public let frameRate: Double
        public let frameCount: Int
        public let label: String
        public let units: String
        public let values: [Double]?

        enum CodingKeys: String, CodingKey {
            case frameRate = "frame_rate", frameCount = "frame_count", label, units, values
        }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            frameRate = try c.decode(Double.self, forKey: .frameRate)
            frameCount = try c.decode(Int.self, forKey: .frameCount)
            label = try c.decodeIfPresent(String.self, forKey: .label) ?? "time"
            units = try c.decodeIfPresent(String.self, forKey: .units) ?? "s"
            values = try c.decodeIfPresent([Double].self, forKey: .values)
        }
    }

    public struct Parameter: Decodable {
        public let name: String
        public let units: String
        public let scale: ParameterAxis.Scale
        public let interpolation: ParameterAxis.Interpolation
        public let blendSpace: String

        enum CodingKeys: String, CodingKey {
            case name, units, scale, interpolation, blendSpace = "blend_space"
        }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            units = try c.decodeIfPresent(String.self, forKey: .units) ?? ""
            scale = try c.decodeIfPresent(ParameterAxis.Scale.self, forKey: .scale) ?? .linear
            interpolation = try c.decodeIfPresent(ParameterAxis.Interpolation.self,
                                                  forKey: .interpolation) ?? .linear
            blendSpace = try c.decodeIfPresent(String.self, forKey: .blendSpace) ?? "display"
        }
    }

    public struct Video: Decodable {
        public let width: Int
        public let height: Int
        public let codec: String
    }

    public struct Stream: Decodable {
        public let path: String
        public let value: Double
        public let encoding: String
    }

    /// Optional sound track shared by all streams (spec section 3.7).
    public struct Audio: Decodable {
        public let path: String
        public let codec: String
    }

    /// Frame and parameter value used for still images (spec section 3.6).
    public struct Poster: Decodable {
        public let frame: Int
        public let value: Double
    }

    public let format: String
    public let version: String
    public let time: Time
    public let parameter: Parameter
    public let video: Video
    public let streams: [Stream]
    public let poster: Poster?
    public let audio: Audio?
    public let metadata: [String: String]?

    public enum ManifestError: Error, CustomStringConvertible {
        case invalid(String)
        public var description: String {
            if case .invalid(let s) = self { return "invalid 4DV manifest: \(s)" }
            return ""
        }
    }

    /// Decode and check the parts of the manifest a player relies on.
    public static func parse(_ data: Data) throws -> Manifest {
        let m = try JSONDecoder().decode(Manifest.self, from: data)
        try m.check()
        return m
    }

    func check() throws {
        func fail(_ s: String) throws -> Never { throw ManifestError.invalid(s) }
        if format != "4dv" { try fail("format is '\(format)', expected '4dv'") }
        if Int(version.split(separator: ".").first ?? "") != Self.supportedMajorVersion {
            try fail("unsupported version \(version)")
        }
        if streams.isEmpty { try fail("no streams") }
        if let e = streams.first(where: { !Self.supportedEncodings.contains($0.encoding) }) {
            try fail("unsupported stream encoding '\(e.encoding)'")
        }
        let v = streams.map(\.value)
        if zip(v, v.dropFirst()).contains(where: { $1 <= $0 }) {
            try fail("stream values are not strictly increasing")
        }
        if parameter.scale == .log && v.contains(where: { $0 <= 0 }) {
            try fail("log scale needs positive stream values")
        }
        if !(time.frameRate > 0) || time.frameCount < 1 { try fail("bad time axis") }
        if let a = audio, a.codec != "mp4a" { try fail("unsupported audio codec '\(a.codec)'") }
    }
}
