import Foundation

/// How one song hands over to the next during a crossfade.
public enum FadeStyle: String, CaseIterable, Codable, Sendable {
    /// Constant loudness throughout.
    case smooth
    /// Straight lines, so the middle is a little quieter.
    case gentle
    /// The first song leaves completely before the second arrives.
    case silence
    /// The second song starts at full volume over the first one leaving.
    case drop
    /// The first song sinks into the bass while the second opens up from the treble.
    case sweep
    /// The first song stops and its echo carries on underneath.
    case echo

    /// Volumes of the song leaving and the one arriving, `t` from 0 to 1.
    public func gains(_ t: Float) -> (out: Float, in: Float) {
        func fall(_ t: Float) -> Float { cos(min(max(t, 0), 1) * .pi / 2) }
        func rise(_ t: Float) -> Float { sin(min(max(t, 0), 1) * .pi / 2) }
        switch self {
        case .smooth: return (fall(t), rise(t))
        case .gentle: return (max(1 - t, 0), min(t, 1))
        case .silence: return t < 0.5 ? (fall(t * 2), 0) : (0, rise(t * 2 - 1))
        case .drop: return (pow(max(1 - t, 0), 2), 1 - pow(max(1 - t, 0), 10))
        case .sweep: return (fall((t - 0.55) / 0.45), rise(t / 0.45))
        case .echo: return (fall(t / Self.echoHold), rise(t))
        }
    }

    static let echoHold: Float = 0.35
}

/// One blend in progress: the volumes, plus the filters or echo some styles add.
struct Blend {
    let style: FadeStyle
    private let length: Float
    private var low: [Filter], high: [Filter]
    private var tail: [[Float]] = [], tailAt = 0

    init(style: FadeStyle, length: Int) {
        (self.style, self.length) = (style, Float(max(length, 1)))
        (low, high) = ([Filter(), Filter()], [Filter(), Filter()])
        if style == .echo {
            // Three repeats fit the shortest useful fades; longer ones get a slower echo.
            let delay = min(max(length / 12, 4_410), 17_640)
            tail = [[Float](repeating: 0, count: delay), [Float](repeating: 0, count: delay)]
        }
    }

    func progress(_ frame: Int) -> Float { min(Float(frame) / length, 1) }

    mutating func leaving(_ l: Float, _ r: Float, at frame: Int) -> (Float, Float) {
        let t = progress(frame), gain = style.gains(t).out
        switch style {
        case .sweep:
            if frame & 15 == 0 { for i in 0..<2 { low[i].tune(18_000 * pow(180 / 18_000, t)) } }
            // Eased in, so the filter can't be heard switching on.
            let wet = min(t * 20, 1)
            return ((l + (low[0].run(l).low - l) * wet) * gain, (r + (low[1].run(r).low - r) * wet) * gain)
        case .echo:
            // What goes into the echo is eased in and out too, or every repeat would click.
            let feed = min(t * 20, 1) * min(max(FadeStyle.echoHold - t, 0) * 20, 1), level = 0.7 * (1 - t)
            let (el, er) = (tail[0][tailAt], tail[1][tailAt])
            tail[0][tailAt] = l * feed * 0.6 + el * 0.62
            tail[1][tailAt] = r * feed * 0.6 + er * 0.62
            tailAt = (tailAt + 1) % tail[0].count
            return (l * gain + el * level, r * gain + er * level)
        default: return (l * gain, r * gain)
        }
    }

    mutating func arriving(_ l: Float, _ r: Float, at frame: Int) -> (Float, Float) {
        let t = progress(frame), gain = style.gains(t).in
        guard style == .sweep else { return (l * gain, r * gain) }
        if frame & 15 == 0 { for i in 0..<2 { high[i].tune(2_500 * pow(20 / 2_500, min(t / 0.85, 1))) } }
        let wet = min((1 - t) * 8, 1)
        return ((l + (high[0].run(l).high - l) * wet) * gain, (r + (high[1].run(r).high - r) * wet) * gain)
    }

    /// Two loud songs can add up to more than full scale; round the peaks off instead of clipping.
    static func limit(_ x: Float) -> Float {
        let size = abs(x)
        return size <= 0.85 ? x : (x < 0 ? -1 : 1) * (0.85 + 0.15 * tanh((size - 0.85) / 0.15))
    }
}

/// A state-variable filter, which stays stable while its cutoff moves.
private struct Filter {
    private var g: Float = 0, a1: Float = 1, a2: Float = 0, a3: Float = 0
    private var s1: Float = 0, s2: Float = 0
    private static let k = Float(2).squareRoot()

    mutating func tune(_ hertz: Float) {
        g = tan(.pi * min(hertz, 20_000) / Float(WorkingFormat.sampleRate))
        a1 = 1 / (1 + g * (g + Self.k))
        a2 = g * a1
        a3 = g * a2
    }
    mutating func run(_ x: Float) -> (low: Float, high: Float) {
        let v3 = x - s2, v1 = a1 * s1 + a2 * v3, v2 = s2 + a2 * s1 + a3 * v3
        s1 = 2 * v1 - s1
        s2 = 2 * v2 - s2
        return (v2, x - Self.k * v1 - v2)
    }
}
