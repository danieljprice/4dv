import Foundation

/// Maps parameter values to the pair of keyframe streams to blend (spec section 5).
///
/// "u" is the coordinate in scale space: the value itself for a linear axis,
/// log10(value) for a log axis. Sliders move uniformly in u.
public struct ParameterAxis {
    public enum Scale: String, Decodable { case linear, log }
    public enum Interpolation: String, Decodable { case linear, nearest }

    /// Two streams and the weight of the second: output = mix(lower, upper, t).
    public struct Bracket: Equatable {
        public let lower: Int
        public let upper: Int
        public let t: Double
    }

    public let values: [Double]
    public let scale: Scale
    public let interpolation: Interpolation
    /// Keyframe positions in scale space.
    public let us: [Double]

    public init(values: [Double], scale: Scale, interpolation: Interpolation = .linear) {
        precondition(!values.isEmpty, "parameter axis needs at least one value")
        self.values = values
        self.scale = scale
        self.interpolation = interpolation
        self.us = values.map { scale == .log ? log10($0) : $0 }
    }

    public var uRange: ClosedRange<Double> { us.first!...us.last! }

    public func u(ofValue v: Double) -> Double { scale == .log ? log10(v) : v }
    public func value(atU u: Double) -> Double { scale == .log ? pow(10, u) : u }

    /// Streams bracketing position u (clamped to the axis) and the blend weight.
    public func bracket(u: Double) -> Bracket {
        let n = us.count
        guard n > 1 else { return Bracket(lower: 0, upper: 0, t: 0) }
        let u = min(max(u, us[0]), us[n - 1])
        // Last keyframe with us[k] <= u, kept below n-1 so k+1 exists.
        let k = min((us.lastIndex { $0 <= u } ?? 0), n - 2)
        var t = (u - us[k]) / (us[k + 1] - us[k])
        if interpolation == .nearest { t = t < 0.5 ? 0 : 1 }
        return Bracket(lower: k, upper: k + 1, t: t)
    }

    /// Index of the keyframe nearest to u (used for stepping between streams).
    public func nearestIndex(u: Double) -> Int {
        us.indices.min { abs(us[$0] - u) < abs(us[$1] - u) } ?? 0
    }
}
