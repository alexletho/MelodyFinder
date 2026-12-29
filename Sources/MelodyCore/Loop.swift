import Foundation

/// A melody that repeats the same pattern, as in most electronic music.
///
/// All repeats are listened to together: a soft note that comes back every time becomes clear, and a mistake that
/// was heard only once disappears. Then each moment gets the note that most clearly begins there: how sharply a key
/// gets louder says more than how loud it is. Echoes of earlier notes are told apart by their loudness and by the
/// steady time after which they come.
struct LoopMelody {
    struct Candidate {
        var start: Double, end: Double
        var pitch: Int
        /// Log-odds that this is a note of the melody.
        var score = 0.0
    }

    /// Length of the pattern in seconds.
    let period: Double
    let candidates: [Candidate]
    /// Seconds between notes in the steady part, or 0.
    let step: Double

    /// Rows for each second.
    private static let rate = 100.0
    private static let K = PitchMap.keys
    /// The bass has its own way of listening.
    private static let lowest = 45

    /// Nil when nothing repeats clearly enough. The sound is the one `map` was made from, at 22.05 kHz.
    init?(map: PitchMap, left: [Float], right: [Float], tuning: Double) {
        guard let grid = Grid(map), let (length, likeness) = grid.period(), likeness >= 0.8 else { return nil }
        period = length / Self.rate
        let folded = grid.folded(length)
        let expected = folded.starts()
        let heard = zip(expected, Self.loudness(of: expected, left, right, tuning, length)).compactMap { n, l in l.map { (n, $0) } }
        let notes = heard.map(\.0), loud = heard.map(\.1.amount), gain = heard.map { max(-5, min(20, $0.1.gain)) }
        guard notes.count > 3 else { return nil }

        let echo = Self.echoes(notes, loud)
        let (steady, between) = Self.steadiness(notes.indices.filter { echo[$0] < 0.4 }.map { notes[$0] }, folded.rows)
        let usual = max(1e-6, Self.percentile(notes.map { steady[$0.row] }, 0.9))
        step = between / Self.rate
        var from = 0
        candidates = notes.indices.map { i in
            let n = notes[i]
            while notes[from].row < n.row - 5 { from += 1 }
            var other = 0.2, seen = false
            for j in from..<notes.count where j != i {
                if notes[j].row > n.row + 4 { break }
                if notes[j].row < n.row - 4 { continue }
                other = seen ? max(other, notes[j].onset) : notes[j].onset
                seen = true
            }
            // Trained on 24 made-up loops: rise, fits the steady rhythm, echo, clearer than the others,
            // how many dB louder the key gets, and whether it gets louder at all.
            let z = 5.625 * n.rise + 4.576 * steady[n.row] / usual - 3.17 * echo[i] + 11.755 * max(-0.25, min(0.25, n.onset - other))
                + 0.452 * gain[i] / 10 + 0.439 * max(-5, min(5, gain[i])) / 5 - 6.732
            return Candidate(start: Double(n.row) / Self.rate, end: Double(n.end) / Self.rate, pitch: n.key + PitchMap.lowest, score: max(-8, min(8, z)))
        }
    }

    func melody(options: MelodyTracker.Options) -> [Note] {
        let bias = 0.5 + (options.sensitivity - 0.5) * 4
        let c = candidates.filter { (options.lowestPitch...max(options.lowestPitch, options.highestPitch)).contains($0.pitch) }
        var line = chain(c, c.map { $0.score + bias })
        // Where a steady line has a hole, a softer note will do.
        if step > 0, line.count >= 8 {
            let starts = line.map { c[$0].start }
            func isNear(_ t: Double, _ within: Double) -> Bool {
                var a = 0, b = starts.count
                while a < b { let m = (a + b) / 2; if starts[m] < t { a = m + 1 } else { b = m } }
                return (a < starts.count && starts[a] - t < within) || (a > 0 && t - starts[a - 1] < within)
            }
            line = chain(c, c.map { n in
                guard !isNear(n.start, 0.6 * step) else { return n.score + bias }
                let around = (-8...8).filter { $0 != 0 && isNear(n.start + Double($0) * step, 0.05) }.count
                return n.score + bias + 3 * max(0, (Double(around) / 16 - 0.6) / 0.4)
            })
        }
        var notes = line.map { c[$0] }
        for k in notes.indices {
            // A plucked note can be over at once, but it should still be heard and seen.
            notes[k].end = max(notes[k].end, notes[k].start + 0.08)
            if k + 1 < notes.count { notes[k].end = min(notes[k].end, notes[k + 1].start) }
        }
        return notes.enumerated().map { i, n in
            let sure = 1 / (1 + exp(-(n.score + bias) / 2))
            return Note(id: i, pitch: n.pitch, start: n.start, end: n.end, confidence: sure, level: 0.5 + 0.4 * sure)
        }
    }

    /// The best line: high scores, no big leaps.
    private func chain(_ c: [Candidate], _ score: [Double]) -> [Int] {
        var best = [Double](repeating: 0, count: c.count), back = [Int](repeating: -1, count: c.count)
        for i in c.indices {
            var before = 0.0
            for j in stride(from: i - 1, through: max(0, i - 50), by: -1) where c[i].start - c[j].start > 0.085 {
                let v = best[j] - 0.03 * Double(max(0, abs(c[i].pitch - c[j].pitch) - 2))
                if v > before { before = v; back[i] = j }
            }
            best[i] = score[i] + before
        }
        guard var i = best.indices.max(by: { best[$0] < best[$1] }), best[i] > 0 else { return [] }
        var line: [Int] = []
        while i >= 0 { line.append(i); i = back[i] }
        return line.reversed()
    }

    // MARK: what was heard, in even steps

    private struct Start {
        var row: Int, end: Int, key: Int
        var onset: Double, rise: Double
    }

    private struct Grid {
        var rows: Int
        var note: [Float], onset: [Float]

        init?(_ map: PitchMap) {
            guard map.rows > 2, let last = map.times.last else { return nil }
            rows = Int((last * LoopMelody.rate).rounded(.up))
            guard rows > 300 else { return nil }
            note = [Float](repeating: 0, count: rows * K)
            onset = note
            var b = 1
            for r in 0..<rows {
                let t = Double(r) / LoopMelody.rate
                while b < map.rows - 1, map.times[b] < t { b += 1 }
                let w = Float(max(0, min(1, (t - map.times[b - 1]) / (map.times[b] - map.times[b - 1]))))
                for k in 0..<K {
                    let i = (b - 1) * K + k, j = b * K + k
                    note[r * K + k] = map.note[i] * (1 - w) + map.note[j] * w
                    onset[r * K + k] = max(map.onset[i], map.onset[j])
                }
            }
        }

        /// One number for how strongly each key sounds or starts.
        private var activity: [Float] {
            note.indices.map { max(note[$0] - 0.1, 0) + max(onset[$0] - 0.15, 0) }
        }

        /// The time after which the music is most like itself, in rows, and how alike it is (1: the same).
        func period() -> (Double, Double)? {
            var x = activity
            for k in 0..<K {
                var m: Float = 0
                for r in 0..<rows { m += x[r * K + k] }
                m /= Float(rows)
                for r in 0..<rows { x[r * K + k] -= m }
            }
            var size = 2
            while size < 2 * rows { size *= 2 }
            let fft = FFT(size: size)
            var power = [Float](repeating: 0, count: size)
            for k in stride(from: 0, to: K, by: 2) {
                var re = [Float](repeating: 0, count: size), im = re
                for r in 0..<rows { re[r] = x[r * K + k]; im[r] = x[r * K + k + 1] }
                fft.transform(&re, &im)
                for i in 0..<size { power[i] += re[i] * re[i] + im[i] * im[i] }
            }
            var none = [Float](repeating: 0, count: size)
            fft.transform(&power, &none, inverse: true)
            var energy = [Double](repeating: 0, count: rows + 1)
            for r in 0..<rows {
                var s: Float = 0
                for k in 0..<K { s += x[r * K + k] * x[r * K + k] }
                energy[r + 1] = energy[r] + Double(s)
            }
            func like(_ lag: Int) -> Double {
                guard lag < rows else { return 0 }
                return Double(power[lag]) / max(1e-9, energy[rows - lag] * (energy[rows] - energy[lag])).squareRoot()
            }
            let longest = min(Int(20 * LoopMelody.rate), rows / 2), shortest = Int(LoopMelody.rate)
            guard longest > shortest else { return nil }
            let near = (0...(longest + 10)).map(like)
            let peaks = (shortest..<longest).filter { i in near[i] >= near[(i - 10)...(i + 10)].max()! }
            guard let best = peaks.map({ near[$0] }).max(), let first = peaks.first(where: { near[$0] >= 0.92 * best }) else { return nil }
            // Measured over several repeats it's more exact.
            var length = Double(first)
            for m in [2, 3, 4, 6, 8, 12, 16, 24] {
                let q = length * Double(m)
                if q + 10 >= Double(rows) * 0.8 { break }
                let a = Int(q.rounded())
                length = Double(((a - m / 2 - 2)...(a + m / 2 + 2)).max { like($0) < like($1) }!) / Double(m)
            }
            return (length, near[first])
        }

        /// Every moment averaged with the same moment of the pattern in the nearest repeats, as far as they sound alike.
        func folded(_ length: Double) -> Grid {
            let x = activity, n = rows
            var sum = self, weight = [Float](repeating: 1, count: n)
            /// Sum over two seconds.
            func smooth(_ v: [Double]) -> [Double] {
                var c = [0.0]
                for a in v { c.append(c.last! + a) }
                return (0..<n).map { c[min(n, $0 + 100)] - c[max(0, $0 - 100)] }
            }
            let own = (0..<n).map { r -> Double in var s: Float = 0; for k in 0..<K { s += x[r * K + k] * x[r * K + k] }; return Double(s) }
            for m in -12...12 where m != 0 {
                let d = Int((Double(m) * length).rounded())
                guard abs(d) < n else { continue }
                var both = [Double](repeating: 0, count: n), here = both, there = both
                for r in max(0, -d)..<min(n, n - d) {
                    var s: Float = 0
                    for k in 0..<K { s += x[r * K + k] * x[(r + d) * K + k] }
                    both[r] = Double(s); here[r] = own[r]; there[r] = own[r + d]
                }
                (both, here, there) = (smooth(both), smooth(here), smooth(there))
                for r in max(0, -d)..<min(n, n - d) {
                    let alike = both[r] / max(1e-9, here[r] * there[r]).squareRoot()
                    let w = Float(max(0, min(1, (alike - 0.6) / 0.2)))
                    guard w > 0 else { continue }
                    weight[r] += w
                    let from = max(0, r + d - 2), to = min(n - 1, r + d + 2)
                    for k in 0..<K {
                        sum.note[r * K + k] += w * note[(r + d) * K + k]
                        var peak: Float = 0
                        for q in from...to { peak = max(peak, onset[q * K + k]) }
                        sum.onset[r * K + k] += w * peak
                    }
                }
            }
            for r in 0..<n { for k in 0..<K { sum.note[r * K + k] /= weight[r]; sum.onset[r * K + k] /= weight[r] } }
            return sum
        }

        /// Everything that may be the start of a note.
        func starts() -> [Start] {
            func o(_ r: Int, _ k: Int) -> Float { onset[r * K + k] }
            func n(_ r: Int, _ k: Int) -> Float { note[r * K + k] }
            var found: [Start] = []
            guard rows > 5 else { return [] }
            for r in 2..<(rows - 2) {
                for k in (LoopMelody.lowest - PitchMap.lowest)..<K {
                    let v = o(r, k)
                    guard v >= 0.25, v >= o(r - 1, k), v > o(r + 1, k), v >= o(r - 2, k), v > o(r + 2, k) else { continue }
                    // A stronger start right beside it: the same note, a little out of tune.
                    let near = max(0, r - 4)...min(rows - 1, r + 4)
                    if [k - 1, k + 1].contains(where: { q in (0..<K).contains(q) && near.contains { o($0, q) * 0.8 > v } }) { continue }
                    func mean(_ a: Int) -> Float { let p = max(0, a)..<max(1, r - 1); return p.reduce(Float(0)) { $0 + n($1, k) } / Float(p.count) }
                    func most(_ b: Int) -> Float { ((r + 1)..<min(rows, b)).reduce(Float(0)) { max($0, n($1, k)) } }
                    let after = most(r + 9)
                    guard after >= 0.12, after >= mean(r - 6) else { continue }
                    found.append(Start(row: r, end: 0, key: k, onset: Double(v), rise: Double(most(r + 12) - mean(r - 7))))
                }
            }
            var next = [Int](repeating: rows - 1, count: K)
            for i in found.indices.reversed() {
                let s = found[i], level = 0.45 * ((s.row + 1)..<min(rows, s.row + 9)).reduce(Float(0)) { max($0, n($1, s.key)) }
                var e = s.row + 3
                while e < next[s.key], n(e, s.key) > level { e += 1 }
                found[i].end = min(e, rows - 1)
                next[s.key] = s.row
            }
            return found
        }
    }

    // MARK: clues

    static func percentile(_ v: [Double], _ p: Double) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted(), x = p * Double(s.count - 1), i = Int(x)
        return i + 1 < s.count ? s[i] + (s[i + 1] - s[i]) * (x - Double(i)) : s[i]
    }

    /// How much louder the key gets when the note starts, as an amount and in dB, averaged over the repeats.
    /// Nil where the key is silent this time: the pattern has stopped, or a note was left out.
    private static func loudness(of notes: [Start], _ left: [Float], _ right: [Float], _ tuning: Double, _ length: Double) -> [(amount: Double, gain: Double)?] {
        let power = Attack.power(in: zip(left, right).map { 0.5 * ($0 + $1) }, harmonics: 3, notes.map { s in
            (Double(s.key + PitchMap.lowest) + tuning, Attack.spans(Double(s.row) / rate))
        })
        let levels = power.map { (before: $0[0].reduce(0, +).squareRoot(), after: $0[1].reduce(0, +).squareRoot()) }
        let same = Dictionary(grouping: notes.indices, by: { notes[$0].key })
        return notes.indices.map { i in
            let s = notes[i]
            var sum = 0.0, all = 0.0, gain = 0.0, count = 0.0
            for j in same[s.key]! {
                let d = Double(notes[j].row - s.row) + length / 2
                if abs(d - (d / length).rounded(.down) * length - length / 2) < 5 {
                    sum += max(0, levels[j].after - levels[j].before)
                    all += levels[j].after
                    gain += Attack.gain(from: levels[j].before * levels[j].before, to: levels[j].after * levels[j].after)
                    count += 1
                }
            }
            return levels[i].after < 0.003 * all / max(1, count) ? nil : (sum / max(1, count), gain / max(1, count))
        }
    }

    /// Finds times after which the same key comes back weaker again and again, and says how much weaker each such note is (0: no echo).
    private static func echoes(_ notes: [Start], _ loud: [Double]) -> [Double] {
        let shortest = 12, longest = 140, size = longest + 6
        let same = Dictionary(grouping: notes.indices, by: { notes[$0].key })
        let top = same.mapValues { $0.map { loud[$0] }.max()! }
        var weaker = [Double](repeating: 0, count: size), equal = weaker, count = 0.0
        for i in notes.indices where loud[i] >= 0.5 * top[notes[i].key]! {
            count += 1
            var w = Set<Int>(), e = Set<Int>()
            for j in same[notes[i].key]! {
                let d = notes[j].row - notes[i].row
                guard (shortest...longest).contains(d) else { continue }
                if loud[j] < 0.6 * loud[i] { w.formUnion((d - 2)...(d + 2)) } else { e.formUnion((d - 2)...(d + 2)) }
            }
            for d in w { weaker[d] += 1 }
            for d in e { equal[d] += 1 }
        }
        let score = zip(weaker, equal).map { ($0 - $1) / max(1, count) }
        var out = [Double](repeating: 0, count: notes.count)
        for d in shortest..<(size - 3) where score[d] >= 0.3 && score[d] >= score[max(0, d - 4)...min(size - 1, d + 4)].max()! {
            for i in notes.indices {
                for j in same[notes[i].key]! where abs(notes[i].row - notes[j].row - d) <= 3 && loud[i] < 0.6 * loud[j] {
                    out[i] = max(out[i], 1 - loud[i] / loud[j])
                }
            }
        }
        return out
    }

    /// For each row: how strongly notes begin one, two, ... six steps before and after it. The step is the time between notes, in rows.
    private static func steadiness(_ notes: [Start], _ rows: Int) -> (fit: [Double], step: Double) {
        var pulse = [Double](repeating: 0, count: rows), wide = pulse
        for s in notes { pulse[s.row] = max(pulse[s.row], s.onset + max(0, s.rise)) }
        for r in 0..<rows where pulse[r] > 0 {
            for (d, w) in [(-3, 0.4), (-2, 0.8), (-1, 1), (0, 1), (1, 1), (2, 0.8), (3, 0.4)] where (0..<rows).contains(r + d) {
                wide[r + d] = max(wide[r + d], pulse[r] * w)
            }
        }
        let mean = wide.reduce(0, +) / Double(rows), x = wide.map { $0 - mean }
        func like(_ lag: Int) -> Double {
            guard lag < rows else { return 0 }
            var s = 0.0
            for r in 0..<(rows - lag) { s += x[r] * x[r + lag] }
            return s
        }
        let near = (0...79).map(like)
        let peaks = (9..<75).filter { i in near[i] >= near[(i - 4)...(i + 4)].max()! }
        guard let best = peaks.map({ near[$0] }).max(), best > 0, let first = peaks.first(where: { near[$0] >= 0.85 * best }) else {
            return ([Double](repeating: 0, count: rows), 0)
        }
        var step = Double(first)
        for m in [2, 4, 8, 16] {
            let a = Int((step * Double(m)).rounded())
            guard a + m < rows else { break }
            step = Double(((a - m / 2 - 1)...(a + m / 2 + 1)).max { like($0) < like($1) }!) / Double(m)
        }
        var out = [Double](repeating: 0, count: rows)
        for m in -6...6 where m != 0 {
            let d = Int((Double(m) * step).rounded())
            for r in 0..<rows { out[r] += ((0..<rows).contains(r + d) ? wide[r + d] : mean) / 12 }
        }
        return (out, step)
    }
}
