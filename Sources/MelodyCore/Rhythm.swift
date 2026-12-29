import Foundation

/// Steady tempo of a piece, with the time of its first beat.
public struct Tempo: Equatable, Codable, Sendable {
    public var bpm: Double
    public var firstBeat: Double
    public init(bpm: Double, firstBeat: Double = 0) { self.bpm = bpm; self.firstBeat = firstBeat }
    public var beat: Double { 60 / bpm }

    /// Position in beats.
    public func beats(at time: Double) -> Double { (time - firstBeat) / beat }
    public func time(atBeat b: Double) -> Double { firstBeat + b * beat }
    /// Bar 1 starts at the sixteenth nearest to this moment. Only the counting changes, not where the beats fall.
    public mutating func startBarOne(at time: Double) { firstBeat = snapped(time, grid: 0.25) }
    /// The nearest place on a grid with steps of `grid` beats, or the one before with `.down`. 0 is no grid.
    public func snapped(_ time: Double, grid: Double, _ rule: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> Double {
        // A hair over, so that a place on the grid never counts as just before it.
        grid > 0 ? self.time(atBeat: (beats(at: time) / grid + (rule == .down ? 1e-6 : 0)).rounded(rule) * grid) : time
    }
}

public enum Rhythm {
    /// How well these moments fit a steady beat with 4 to 10 steps a second: 1 is perfect, near 0 is chance.
    static func regularity(_ times: [Double]) -> Double {
        guard times.count > 1, let first = times.min(), let last = times.max() else { return 0 }
        return stride(from: 4.0, to: 10, by: 0.25 / max(20, last - first)).reduce(0) { best, speed in
            let x = times.reduce(0) { $0 + cos(2 * Double.pi * $1 * speed) }, y = times.reduce(0) { $0 + sin(2 * Double.pi * $1 * speed) }
            return max(best, (x * x + y * y).squareRoot() / Double(times.count))
        }
    }

    /// Estimates the tempo from where notes start in the whole recording.
    public static func detect(map: PitchMap, notes: [Note]) -> Tempo {
        let fallback = Tempo(bpm: 100, firstBeat: notes.first?.start ?? 0)
        guard map.rows > 200 else { return fallback }
        let rate = 86.0
        let start = map.times[0], length = Int((map.times[map.rows - 1] - start) * rate) + 1
        var pulse = [Double](repeating: 0, count: length)
        for r in 0..<map.rows {
            var s = 0.0
            for k in 0..<PitchMap.keys { let o = Double(map.onset[r * PitchMap.keys + k]); if o > 0.2 { s += o } }
            let i = Int((map.times[r] - start) * rate)
            if i < length { pulse[i] = max(pulse[i], min(s, 3)) }
        }
        for n in notes { let i = Int((n.start - start) * rate); if i >= 0 && i < length { pulse[i] += 0.5 } }
        // Smooth slightly: people don't play like machines.
        var smooth = pulse
        for i in 2..<max(3, length - 2) where i + 2 < length {
            smooth[i] = 0.1 * pulse[i - 2] + 0.2 * pulse[i - 1] + 0.4 * pulse[i] + 0.2 * pulse[i + 1] + 0.1 * pulse[i + 2]
        }
        let mean = smooth.reduce(0, +) / Double(length)
        guard mean > 0 else { return fallback }
        let x = smooth.map { $0 - mean }

        func auto(_ lag: Double) -> Double {
            let l = Int(lag), f = lag - Double(l)
            guard l + 1 < length else { return 0 }
            var s = 0.0
            for i in 0..<(length - l - 1) { s += x[i] * (x[i + l] * (1 - f) + x[i + l + 1] * f) }
            return s / Double(length - l)
        }
        var best = (score: -Double.infinity, bpm: 100.0)
        var bpm = 60.0
        while bpm <= 180 {
            let lag = rate * 60 / bpm
            let s = auto(lag) + 0.5 * auto(2 * lag) + 0.25 * auto(4 * lag) + 0.3 * auto(lag / 2)
            let prior = exp(-0.5 * pow(log2(bpm / 105) / 0.7, 2))
            if s * prior > best.score { best = (s * prior, bpm) }
            bpm += 0.5
        }
        guard best.score > 0 else { return fallback }

        // Fine-tune tempo and phase together on how well beats line up with note starts.
        var fine = (score: -Double.infinity, bpm: best.bpm, phase: 0.0)
        let window = min(Double(length), 60 * rate)
        for d in stride(from: -1.5, through: 1.5, by: 0.05) {
            let b = best.bpm + d, lag = rate * 60 / b
            for p in stride(from: 0.0, to: lag, by: 1.0) {
                var s = 0.0, count = 0.0, t = p
                while t < window - 1 { s += smooth[Int(t)]; count += 1; t += lag }
                if count > 0 && s / count > fine.score { fine = (s / count, b, p) }
            }
        }
        return refine(Tempo(bpm: (fine.bpm * 10).rounded() / 10, firstBeat: start + fine.phase / rate), notes: notes)
    }

    /// A tempo that is 0.1 BPM off is a sixteenth note off after three minutes. So it's tuned until the notes of the
    /// whole recording start on sixteenths. Playing that doesn't keep to a beat leaves it as it is.
    static func refine(_ tempo: Tempo, notes: [Note]) -> Tempo {
        guard notes.count >= 16, let first = notes.first?.start, let last = notes.last?.start, last - first > 5 else { return tempo }
        func fit(_ bpm: Double) -> (x: Double, y: Double, size: Double) {
            var x = 0.0, y = 0.0
            for n in notes { let a = 2 * Double.pi * 4 * bpm / 60 * n.start; x += cos(a); y += sin(a) }
            return (x, y, (x * x + y * y).squareRoot() / Double(notes.count))
        }
        let step = min(0.05, 1.5 / (last - first))
        let found = stride(from: -0.6, through: 0.6, by: step).map { tempo.bpm + $0 }.max { fit($0).size < fit($1).size }!
        let best = stride(from: -step, through: step, by: 0.01).map { found + $0 }.max { fit($0).size < fit($1).size }!
        let f = fit(best)
        guard f.size > 0.4 else { return tempo }
        var t = Tempo(bpm: (best * 100).rounded() / 100, firstBeat: tempo.firstBeat)
        // The nearest moment to the old first beat at which a sixteenth falls, counted from the middle of the music.
        let sixteenth = t.beat / 4, middle = (first + last) / 2
        let g = fit(t.bpm), line = atan2(g.y, g.x) / (2 * Double.pi) * sixteenth      // a sixteenth falls here, and every sixteenth after it
        let old = tempo.time(atBeat: tempo.beats(at: middle).rounded())
        let new = line + ((old - line) / sixteenth).rounded() * sixteenth
        t.firstBeat = new - ((new - tempo.firstBeat) / t.beat).rounded() * t.beat
        return t
    }

    /// Moves the starts of these notes to the grid, and their ends too. `grid` is in beats: 0.25 is a sixteenth.
    /// Of two equal notes that end up on the same place, the longer one stays.
    public static func quantize(_ notes: [Note], only ids: Set<Int>, tempo: Tempo, grid: Double) -> [Note] {
        var out: [Note] = []
        let lengths = Dictionary(notes.map { ($0.id, $0.duration) }, uniquingKeysWith: max)
        for n in notes {
            guard ids.contains(n.id) else { out.append(n); continue }
            var m = n
            let s = max((tempo.beats(at: 0) / grid).rounded(.up), (tempo.beats(at: n.start) / grid).rounded()) * grid
            m.start = tempo.time(atBeat: s)
            m.end = tempo.time(atBeat: max(s + grid, (tempo.beats(at: n.end) / grid).rounded() * grid))
            if let i = out.lastIndex(where: { $0.pitch == m.pitch && $0.isBass == m.isBass }) {
                if ids.contains(out[i].id), abs(out[i].start - m.start) < 0.01 {
                    if n.duration > lengths[out[i].id]! { out[i] = m }
                    continue
                }
                if out[i].end > m.start, out[i].start < m.start { out[i].end = m.start }
            }
            out.append(m)
        }
        return out.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
    }

    /// Moves note starts and ends to the nearest sixteenth.
    public static func tidy(_ notes: [Note], tempo: Tempo, grid: Double = 0.25, chords: Bool = false) -> [Note] {
        if !chords, notes.contains(where: \.isBass) {
            // Each line by itself, or a bass note would end the melody note above it.
            return [false, true].flatMap { b in tidy(notes.filter { $0.isBass == b }, tempo: tempo, grid: grid, chords: b) }.sorted { $0.start < $1.start }
        }
        var out: [Note] = []
        let lengths = Dictionary(notes.map { ($0.id, $0.duration) }, uniquingKeysWith: max)
        for n in notes {
            var m = n
            let s = (tempo.beats(at: n.start) / grid).rounded() * grid
            let e = max(s + grid, (tempo.beats(at: n.end) / grid).rounded() * grid)
            m.start = tempo.time(atBeat: s)
            m.end = tempo.time(atBeat: e)
            // In a melody any note ends the one before it, in chords only the same key does.
            if let i = chords ? out.lastIndex(where: { $0.pitch == m.pitch }) : out.indices.last, out[i].end > m.start {
                if m.start - out[i].start < 0.01 {
                    // Two notes on one step: the longer one stays.
                    if n.duration > lengths[out[i].id]! { out[i] = m }
                    continue
                }
                out[i].end = m.start
            }
            out.append(m)
        }
        return out
    }

    /// Everyday name for a length in beats.
    public static func lengthName(beats: Double) -> String {
        let names: [(Double, String)] = [
            (0.25, "sixteenth"), (0.5, "eighth"), (0.75, "dotted eighth"), (1, "quarter"), (1.5, "dotted quarter"),
            (2, "half"), (3, "dotted half"), (4, "whole"),
        ]
        if beats > 5 { return "\(Int(beats.rounded())) beats" }
        return names.min { abs(log2($0.0 / max(beats, 0.05))) < abs(log2($1.0 / max(beats, 0.05))) }!.1
    }
}
