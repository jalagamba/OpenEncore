import Foundation

/// One track being decoded, with a little decoded ahead.
public final class Deck {
    public let token: Int
    let source: PCMSource
    /// False joins this track to the one before it without a crossfade.
    let blends: Bool
    /// Leaves out silence at the start and end.
    private let trims: Bool
    private static let silence: Float = 0.001
    private var left: [Float] = []
    private var right: [Float] = []
    private var head = 0
    private(set) var ended = false
    /// The track frame at the front of the buffer.
    private(set) var frame: Int64 = 0

    public init(token: Int, source: PCMSource, blends: Bool = true, trims: Bool = false) {
        (self.token, self.source, self.blends, self.trims) = (token, source, blends, trims)
    }

    var available: Int { left.count - head }

    func fill(to target: Int) throws {
        while !ended, available < target {
            let want = max(target - available, 4096)
            if head > 0 {
                left.removeFirst(head)
                right.removeFirst(head)
                head = 0
            }
            let old = left.count
            left.append(contentsOf: repeatElement(0, count: want))
            right.append(contentsOf: repeatElement(0, count: want))
            var n = 0
            defer {
                left.removeLast(want - n)
                right.removeLast(want - n)
            }
            n = try left.withUnsafeMutableBufferPointer { l in
                try right.withUnsafeMutableBufferPointer { r in
                    try source.read(want, left: l.baseAddress! + old, right: r.baseAddress! + old)
                }
            }
            if n == 0 { ended = true }
        }
        if ended, trims, !trimmedEnd {
            trimmedEnd = true
            var end = left.count
            while end > head, isSilent(end - 1) { end -= 1 }
            // A breath is kept, so reverb tails aren't cut off sharply.
            end = min(end + Int(WorkingFormat.sampleRate / 10), left.count)
            left.removeLast(left.count - end)
            right.removeLast(right.count - end)
        }
    }
    private var trimmedEnd = false
    private func isSilent(_ i: Int) -> Bool { abs(left[i]) < Self.silence && abs(right[i]) < Self.silence }

    /// Adds `count` frames into the output, each passed through `shape`.
    func take(_ count: Int, into l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, shape: (Int, Float, Float) -> (Float, Float)) {
        for i in 0..<count {
            let (a, b) = shape(i, left[head + i], right[head + i])
            l[i] += a
            r[i] += b
        }
        head += count
        frame += Int64(count)
    }

    func seek(to target: Int64) throws {
        try source.seek(to: target)
        left.removeAll(keepingCapacity: true)
        right.removeAll(keepingCapacity: true)
        head = 0
        ended = false
        trimmedEnd = false
        frame = target
    }

    /// Opens the way for an instant start.
    public func prepare(at frame: Int64 = 0) throws {
        if frame > 0 { try seek(to: frame) }
        try fill(to: 8192)
        guard trims, frame == 0 else { return }
        // Up to 20 seconds; anything quieter for longer is meant to be there.
        let most = Int64(20 * WorkingFormat.sampleRate)
        while self.frame < most, available > 0 {
            var quiet = 0
            while quiet < available, isSilent(head + quiet) { quiet += 1 }
            head += quiet
            self.frame += Int64(quiet)
            if available > 0 { return try fill(to: 8192) }
            try fill(to: 8192)
        }
        try seek(to: 0)
        try fill(to: 8192)
    }
}

/// Joins tracks into one continuous signal: sample-exact when crossfade is
/// off, a blend in the chosen style when it's on.
///
/// The overlap is measured from decoded audio, not from a length estimate, so
/// it lands right even for variable-bitrate files. Not thread-safe.
public final class Mixer {
    public struct Mark: Equatable {
        /// Where in the rendered chunk this track starts or continues.
        public var offset: Int
        public var token: Int
        public var trackFrame: Int64
    }
    public enum Status { case playing, waitingForNext, finished }
    public enum Upcoming { case unknown, none, deck(Deck) }

    public private(set) var current: Deck?
    /// Kept briefly so a seek still works on audio that is only just finishing.
    private var previous: Deck?
    private var upcoming: Upcoming = .unknown
    private var fadeLength = 0
    private var fadePosition = 0
    private var blend = Blend(style: .smooth, length: 1)
    public var crossfadeFrames = 0
    public var fadeStyle = FadeStyle.smooth
    /// Decodes further ahead, so silence at the end is found before it plays.
    public var looksForSilence = false

    private var lookAhead: Int { max(crossfadeFrames, looksForSilence ? Int(10 * WorkingFormat.sampleRate) : 0) }
    /// The crossfade into what's coming, which can opt out.
    private var overlap: Int {
        if case .deck(let next) = upcoming, !next.blends { return 0 }
        return crossfadeFrames
    }

    public init() {}

    public func start(_ deck: Deck?) {
        for d in [current, previous] where d !== deck { d?.source.cancel() }
        cancelUpcoming()
        current = deck
        previous = nil
        fadeLength = 0
    }

    private func cancelUpcoming() {
        if case .deck(let d) = upcoming { d.source.cancel() }
        upcoming = .unknown
    }

    /// Refused once the blend into the old choice has begun.
    @discardableResult
    public func setUpcoming(_ next: Upcoming) -> Bool {
        if fadeLength > 0 { return false }
        cancelUpcoming()
        upcoming = next
        return true
    }

    public var needsUpcoming: Bool {
        guard case .unknown = upcoming, let current else { return false }
        if current.ended { return true }
        guard let total = current.source.frameCount else { return true }
        return total - current.frame < Int64(lookAhead) + Int64(20 * WorkingFormat.sampleRate)
    }

    public func seek(token: Int, to frame: Int64) throws {
        if let previous, previous.token == token, let old = current {
            // Still hearing the last track, though the next is already rolling.
            try old.seek(to: 0)
            current = previous
            self.previous = nil
            cancelUpcoming()
            upcoming = .deck(old)
        } else if fadeLength > 0, case .deck(let d) = upcoming, d.token == token {
            current?.source.cancel()
            current = d
            upcoming = .unknown
        } else if fadeLength > 0, case .deck(let d) = upcoming {
            try d.seek(to: 0)
        }
        fadeLength = 0
        try current?.seek(to: frame)
    }

    private func advance(to deck: Deck) {
        previous?.source.cancel()
        previous = current
        current = deck
        upcoming = .unknown
        fadeLength = 0
    }

    /// Renders into zeroed buffers. Returns how many frames were written, the
    /// track boundaries among them, and why it stopped if it fell short.
    public func render(_ count: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws
        -> (frames: Int, marks: [Mark], status: Status) {
        var done = 0
        var marks: [Mark] = []
        let mark = { (d: Deck) in marks.append(Mark(offset: done, token: d.token, trackFrame: d.frame)) }
        guard let first = current else { return (0, [], .finished) }
        if fadeLength > 0, case .deck(let d) = upcoming { mark(d) } else { mark(first) }

        while done < count, let deck = current {
            let need = count - done
            // Build the look-ahead gradually so a track starts at once.
            try deck.fill(to: max(need, min(need + lookAhead, deck.available + need * 4)))

            if fadeLength > 0, case .deck(let next) = upcoming {
                let want = min(need, deck.available)
                if want > 0 {
                    try next.fill(to: want)
                    let start = fadePosition
                    var blend = self.blend
                    deck.take(want, into: left + done, right + done) { blend.leaving($1, $2, at: start + $0) }
                    next.take(min(want, next.available), into: left + done, right + done) { blend.arriving($1, $2, at: start + $0) }
                    self.blend = blend
                    for i in done..<done + want { (left[i], right[i]) = (Blend.limit(left[i]), Blend.limit(right[i])) }
                    fadePosition += want
                    done += want
                }
                if deck.available == 0 { advance(to: next) }
                continue
            }

            if deck.ended, deck.available <= overlap, deck.available > Int(WorkingFormat.sampleRate / 4),
               case .deck(let next) = upcoming {
                fadeLength = deck.available
                fadePosition = 0
                blend = Blend(style: fadeStyle, length: fadeLength)
                mark(next)
                continue
            }
            if deck.available == 0 {
                switch upcoming {
                case .deck(let next):
                    advance(to: next)
                    mark(next)
                    continue
                case .unknown: return (done, marks, .waitingForNext)
                case .none: return (done, marks, .finished)
                }
            }
            var n = min(need, deck.available)
            if deck.ended, case .deck = upcoming, deck.available > overlap { n = min(n, deck.available - overlap) }
            deck.take(n, into: left + done, right + done) { ($1, $2) }
            done += n
        }
        return (done, marks, .playing)
    }
}
