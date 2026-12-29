import Foundation

/// Music where several notes sound at once, taken apart into notes, with the melody picked out of them.
///
/// Every note gets clues that tell melody from accompaniment: how clear, long, high and loud it is, how sharply it starts,
/// whether something sounds above it, how often it comes back, and whether it has the same tone colour as the rest
/// of the melody. A small model weighs the clues; it was trained on 83 excerpts of real songs whose notes are known
/// and 52 made-up band recordings. Then the best line through the notes is chosen.
public struct Arrangement {
    struct Event {
        var start: Double, end: Double
        var pitch: Int
        var strength: Double, onset: Double
    }

    /// What the sound itself says about a note.
    struct Tone {
        /// Loudness in dB.
        var loudness: Double
        /// Relative strength of the first eight harmonics, length 1.
        var color: [Double]
        /// How many dB louder the key gets when the note starts: its first three harmonics, and the first one alone.
        var gain: Double, firstGain: Double
    }

    let events: [Event]
    let tones: [Tone]
    /// Set when the music repeats one pattern. Then the melody is found in all repeats together.
    let loop: LoopMelody?

    /// `left` and `right` are the sound that `map` was made from, at 22.05 kHz.
    /// `tuning` is how far it sits from standard tuning, in semitones.
    public init(map: PitchMap, left: [Float], right: [Float], tuning: Double = 0) {
        events = Self.joined(Self.allNotes(in: map))
        tones = Self.listen(to: events, zip(left, right).map { 0.5 * ($0 + $1) }, tuning)
        loop = LoopMelody(map: map, left: left, right: right, tuning: tuning)
    }

    /// Seconds after which the music repeats, if it does.
    public var loopLength: Double? { loop?.period }

    public func melody(options: MelodyTracker.Options = .init()) -> [Note] {
        if let loop { return loop.melody(options: options) }
        return bandMelody(options: options)
    }

    private func bandMelody(options: MelodyTracker.Options) -> [Note] {
        guard !events.isEmpty else { return [] }
        let order = Relations(events, tones, options.lowestPitch...max(options.lowestPitch, options.highestPitch))
        let bias = 1.5 + (options.sensitivity - 0.5) * 4
        // First guess: whatever is on top. Then twice again, now knowing what the melody sounds like.
        var line = chain(scores(Self.first, like: order.top, order), bias, options)
        for _ in 0..<2 where !line.isEmpty { line = chain(scores(Self.refined, like: line, order), bias, options) }

        var result = line.map { events[$0] }
        for k in result.indices.dropLast() { result[k].end = min(result[k].end, result[k + 1].start) }
        return result.filter { $0.end - $0.start >= options.shortestNote }.enumerated().map { i, e in
            Note(id: i, pitch: e.pitch, start: e.start, end: e.end, confidence: min(1, e.strength),
                 level: min(1, 0.45 + 0.6 * e.strength))
        }
    }

    /// Everything that was heard, chords included.
    public func everyNote(options: MelodyTracker.Options = .init()) -> [Note] {
        let least = 0.38 - (options.sensitivity - 0.5) * 0.3
        return Self.withoutOvertones(events).filter {
            $0.strength >= least && (options.lowestPitch...max(options.lowestPitch, options.highestPitch)).contains($0.pitch)
                && $0.end - $0.start >= options.shortestNote
        }.enumerated().map { i, e in
            Note(id: i, pitch: e.pitch, start: e.start, end: e.end, confidence: min(1, e.strength), level: min(1, 0.35 + 0.5 * e.strength))
        }
    }

    // MARK: weighing the clues

    /// Weights in the order of `clues`, then the constant. Trained with logistic regression.
    static let first = [4.256, 2.955, 1.043, 0.272, -0.748, 0.898, 1.36, -3.085, 0.752, -0.941, 1.649, 4.264, 0.653, -0.139, -8.37]
    static let refined = [3.891, 2.686, 0.752, 0.344, -0.469, 0.906, 10.942, -2.409, 0.853, -0.865, 1.325, 2.793, 0.658, -0.125, -16.434]

    /// How each note relates to the notes around it. Doesn't change while the melody is refined.
    /// Notes outside the wanted range don't count as notes above or beside it.
    struct Relations {
        var top: [Int] = []
        var above: [Double] = []
        /// Loudness compared with the loudest note at the same time.
        var louder: [Double] = []
        /// How many higher notes start together with it.
        var under: [Double] = []
        /// The share of the notes within two seconds that are softer, how often it comes back there, and how many notes there are.
        var softer: [Double] = [], again: [Double] = [], busy: [Double] = []
        /// The share of this pitch in all notes within eight seconds.
        var share: [Double] = []

        init(_ e: [Event], _ t: [Tone], _ range: ClosedRange<Int>) {
            let longest = e.map { $0.end - $0.start }.max() ?? 0
            var from = 0, wide = 0, near = 0
            for i in e.indices {
                let a = e[i]
                while e[from].start < a.start - longest - 0.1 { from += 1 }
                var hidden = false, higher = 0, loudest = -Double.infinity, together = 0
                for j in from..<e.count where j != i {
                    let b = e[j]
                    if b.start > a.end, b.start >= a.start + 0.05 { break }
                    guard range.contains(b.pitch) else { continue }
                    if b.pitch > a.pitch, b.strength > 0.35, abs(b.start - a.start) < 0.05 { together += 1 }
                    if b.pitch > a.pitch, b.start < a.start + 0.06, b.end > a.start + 0.06 { hidden = true }
                    guard min(a.end, b.end) - max(a.start, b.start) > 0.04 else { continue }
                    if b.pitch > a.pitch, b.strength > 0.27 { higher += 1 }
                    loudest = max(loudest, t[j].loudness)
                }
                if !hidden, range.contains(a.pitch) { top.append(i) }
                above.append(Double(min(4, higher)) / 4)
                louder.append(max(-3, min(3, (t[i].loudness - (loudest.isFinite ? loudest : t[i].loudness - 6)) / 10)))
                under.append(Double(min(5, together)) / 5)

                while e[wide].start <= a.start - 8 { wide += 1 }
                while e[near].start <= a.start - 2 { near += 1 }
                var all = 0, same = 0, close = 0, soft = 0, repeats = 0
                for j in wide..<e.count {
                    if e[j].start >= a.start + 8 { break }
                    all += 1
                    if e[j].pitch == a.pitch { same += 1 }
                    guard j >= near, e[j].start < a.start + 2 else { continue }
                    close += 1
                    if t[j].loudness < t[i].loudness { soft += 1 }
                    if e[j].pitch == a.pitch { repeats += 1 }
                }
                softer.append(Double(soft) / Double(close))
                again.append(Double(min(10, repeats)) / 10)
                busy.append(Double(min(80, close)) / 80)
                share.append(Double(same) / Double(all))
            }
        }
    }

    /// Log-odds that each note belongs to the melody, if the melody sounds like the notes in `line`.
    func scores(_ w: [Double], like line: [Int], _ order: Relations) -> [Double] {
        let height = Self.median(line.map { Double(events[$0].pitch) })
        var color = (0..<8).map { h in Self.median(line.map { tones[$0].color[h] }) }
        let size = color.reduce(0) { $0 + $1 * $1 }.squareRoot() + 1e-9
        color = color.map { $0 / size }

        return events.indices.map { i in
            let e = events[i], t = tones[i]
            let clues: [Double] = [
                e.strength, e.onset, min(1, (e.end - e.start) / 0.4).squareRoot(), max(-2, min(2, (Double(e.pitch) - height) / 12)),
                order.above[i], order.louder[i], zip(t.color, color).reduce(0) { $0 + $1.0 * $1.1 }, order.under[i],
                order.softer[i], order.again[i], order.busy[i], order.share[i], t.gain / 10, t.firstGain / 10,
            ]
            var z = w[clues.count]
            for (a, b) in zip(clues, w) { z += a * b }
            return max(-9.2, min(9.2, z))
        }
    }

    /// The best line through the notes: high scores, no big leaps, no cutting off of notes.
    private func chain(_ score: [Double], _ bias: Double, _ options: MelodyTracker.Options) -> [Int] {
        var best = [Double](repeating: 0, count: events.count), back = [Int](repeating: -1, count: events.count)
        for (i, e) in events.enumerated() {
            guard (options.lowestPitch...options.highestPitch).contains(e.pitch) else { best[i] = -.infinity; continue }
            var before = 0.0
            for j in stride(from: i - 1, through: max(0, i - 60), by: -1) {
                let p = events[j]
                guard e.start - p.start >= 0.06 else { continue }
                var v = best[j] - 0.08 * Double(max(0, abs(e.pitch - p.pitch) - 2)) * (e.start - p.end < 1 ? 1 : 0.3)
                if p.end - e.start > 0.08 { v -= 3 * (min(p.end, e.end) - e.start) }
                if v > before { before = v; back[i] = j }
            }
            best[i] = score[i] + bias + before
        }
        guard var i = best.indices.max(by: { best[$0] < best[$1] }), best[i] > 0 else { return [] }
        var line: [Int] = []
        while i >= 0 { line.append(i); i = back[i] }
        return line.reversed()
    }

    static func median(_ v: [Double]) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    // MARK: finding all notes

    /// Every note in the recording, sorted by start.
    static func allNotes(in map: PitchMap) -> [Event] {
        let K = PitchMap.keys, n = map.rows
        guard n > 12 else { return [] }
        // Sudden rises count as note starts too.
        var rise = [Float](repeating: 0, count: n * K)
        var maxRise: Float = 0, maxOnset: Float = 0
        for r in 2..<n {
            for k in 0..<K {
                let v = map.note[r * K + k]
                let d = max(0, min(v - map.note[(r - 1) * K + k], v - map.note[(r - 2) * K + k]))
                rise[r * K + k] = d
                maxRise = max(maxRise, d)
            }
        }
        for o in map.onset { maxOnset = max(maxOnset, o) }
        var onset = map.onset
        if maxRise > 0 { for i in onset.indices { onset[i] = max(onset[i], rise[i] * maxOnset / maxRise) } }

        var left = map.note
        var events: [Event] = []
        for r in stride(from: n - 2, to: 0, by: -1) {
            for k in stride(from: K - 1, through: 0, by: -1) {
                let o = onset[r * K + k]
                guard o >= 0.5, o > onset[(r - 1) * K + k], o > onset[(r + 1) * K + k] else { continue }
                var i = r + 1, quiet = 0
                while i < n - 1 && quiet < 11 {
                    quiet = left[i * K + k] < 0.3 ? quiet + 1 : 0
                    i += 1
                }
                i -= quiet
                guard i - r > 6 else { continue }
                var sum: Float = 0
                for j in r..<i {
                    sum += map.note[j * K + k]
                    for q in max(0, k - 1)...min(K - 1, k + 1) { left[j * K + q] = 0 }
                }
                events.append(Event(start: map.times[r], end: map.times[i], pitch: k + PitchMap.lowest,
                                    strength: Double(sum) / Double(i - r), onset: Double(o)))
            }
        }
        return events.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
    }

    /// Puts a held note back together when it was cut without a clear new attack.
    private static func joined(_ events: [Event]) -> [Event] {
        var out: [Event] = [], last: [Int: Int] = [:]
        for e in events {
            if let i = last[e.pitch], e.start - out[i].end < 0.04, e.onset < 0.7 {
                out[i].end = max(out[i].end, e.end)
            } else {
                last[e.pitch] = out.count
                out.append(e)
            }
        }
        return out
    }

    static func withoutOvertones(_ events: [Event]) -> [Event] {
        events.filter { e in
            guard e.strength < 0.45 else { return true }
            return !events.contains { f in
                [12, 19, 24, 28, 31].contains(e.pitch - f.pitch) && f.start < e.start + 0.06
                    && f.end > e.start + 0.05 && f.strength > e.strength * 1.25
            }
        }
    }

    // MARK: listening to each note

    /// Measures the first half second of every note in the spectrum of the sound.
    static func listen(to events: [Event], _ sound: [Float], _ tuning: Double) -> [Tone] {
        let rate = PitchAnalyzer.sampleRate / Double(Attack.hop)
        let power = Attack.power(in: sound, harmonics: 8, events.map { e in
            (Double(e.pitch) + tuning, [Int((e.start + 0.03) * rate)..<max(Int((e.start + 0.03) * rate) + 1, Int(min(e.end, e.start + 0.5) * rate))] + Attack.spans(e.start))
        })
        return power.map { p in
            let sum = p[0].reduce(0, +)
            return Tone(loudness: 10 * log10(sum + 1e-6), color: p[0].map { ($0 / (sum + 1e-9)).squareRoot() },
                        gain: Attack.gain(from: p[1][0..<3].reduce(0, +), to: p[2][0..<3].reduce(0, +)), firstGain: Attack.gain(from: p[1][0], to: p[2][0]))
        }
    }
}

extension PitchMap {
    /// How many notes sound together on average, overtones left out. About 1 for a solo.
    public var voices: Double {
        let events = Arrangement.withoutOvertones(Arrangement.allNotes(in: self))
        var time = 0.0, covered = 0.0, end = -1.0
        for e in events {
            time += e.end - e.start
            covered += max(0, e.end - max(e.start, end))
            end = max(end, e.end)
        }
        return covered > 0 ? time / covered : 0
    }
}
