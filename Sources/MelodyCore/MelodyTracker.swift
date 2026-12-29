import Foundation

/// Finds the melody of a solo voice or instrument in a `PitchMap`, by following it moment by moment.
/// For music with several notes at once, see `Arrangement`.
public struct MelodyTracker {
    public struct Options {
        /// Lower finds more quiet notes, higher ignores more background. 0...1.
        public var sensitivity = 0.5
        public static let wholeRange = 21...100
        /// Only notes in here can be part of the melody. Below A1 a voice or a lead has only rumble, so a melody
        /// starts there; a bass goes deeper.
        public var lowestPitch = 33, highestPitch = wholeRange.upperBound
        /// Shorter blips are dropped or merged.
        public var shortestNote = 0.08
        public init() {}

        /// The same, with everything down to the lowest key.
        public var deep: Options { var o = self; o.lowestPitch = Self.wholeRange.lowerBound; return o }
    }

    public var options: Options
    public init(options: Options = Options()) { self.options = options }

    public func notes(in map: PitchMap) -> [Note] {
        let K = PitchMap.keys, rows = map.rows
        guard rows > 2 else { return [] }
        let path = follow(map)
        var notes: [Note] = []
        let step = (map.times[rows - 1] - map.times[0]) / Double(rows - 1)

        func add(_ from: Int, _ to: Int, _ key: Int) {
            guard to > from else { return }
            var s: Float = 0
            for r in from..<to { s += map.note[r * K + key] }
            let strength = Double(s) / Double(to - from)
            notes.append(Note(id: 0, pitch: key + PitchMap.lowest, start: max(0, map.times[from]),
                              end: map.times[to - 1] + step, confidence: min(1, strength),
                              level: min(1, 0.45 + 0.6 * strength)))
        }

        var r = 0
        while r < rows {
            let key = path[r]
            guard key >= 0 else { r += 1; continue }
            var end = r
            while end < rows && path[end] == key { end += 1 }
            // The same note struck again: split at strong onsets.
            var from = r
            let gap = max(3, Int(0.09 / step))
            var i = r + gap
            while i < end - 2 {
                let o = map.onset[i * K + key]
                if o > 0.45 && o >= map.onset[(i - 1) * K + key] && o > map.onset[(i + 1) * K + key] && dips(map, key, i) {
                    add(from, i, key)
                    from = i
                    i += gap
                } else { i += 1 }
            }
            add(from, end, key)
            r = end
        }
        return tidy(notes)
    }

    /// A repeated note either has a clear onset or gets quieter just before it.
    private func dips(_ map: PitchMap, _ key: Int, _ row: Int) -> Bool {
        let K = PitchMap.keys
        if map.onset[row * K + key] > 0.6 { return true }
        let before = (max(0, row - 4)..<row).map { map.note[$0 * K + key] }.min() ?? 0
        let after = (row..<min(map.rows, row + 5)).map { map.note[$0 * K + key] }.max() ?? 0
        return after - before > 0.12
    }

    /// Best path over 88 keys plus silence (-1), by dynamic programming.
    func follow(_ map: PitchMap) -> [Int] {
        let K = PitchMap.keys, rows = map.rows, silent = K
        let lo = max(0, options.lowestPitch - PitchMap.lowest), hi = min(K - 1, options.highestPitch - PitchMap.lowest)
        let threshold = Float(0.5 - 0.4 * options.sensitivity)       // 0.3 in the middle
        let jump: Float = 0.9, perSemitone: Float = 0.035, voicing: Float = 0.5
        var score = [Float](repeating: -Float.infinity, count: K + 1)
        score[silent] = 0
        var next = score
        var back = [Int16](repeating: Int16(silent), count: rows * (K + 1))

        for r in 0..<rows {
            // The best key to come from, for each key: a two-pass sweep, because the cost grows with distance.
            var bestFrom = [Float](repeating: -Float.infinity, count: K), fromKey = [Int](repeating: silent, count: K)
            var run = -Float.infinity, runKey = silent
            for k in lo...hi {
                run -= perSemitone
                if score[k] > run { run = score[k]; runKey = k }
                bestFrom[k] = run; fromKey[k] = runKey
            }
            run = -Float.infinity
            for k in stride(from: hi, through: lo, by: -1) {
                run -= perSemitone
                if score[k] > run { run = score[k]; runKey = k }
                if run > bestFrom[k] { bestFrom[k] = run; fromKey[k] = runKey }
            }
            for k in lo...hi {
                let i = r * K + k
                let on = map.onset[i]
                let s = map.note[i]
                let ease = min(0.7, on)     // changing note is easier where one starts
                var best = score[k], from = k
                let c = bestFrom[k] - jump * (1 - ease)
                if c > best { best = c; from = fromKey[k] }
                let v = score[silent] - voicing * (1 - ease)
                if v > best { best = v; from = silent }
                next[k] = best + s - threshold
                back[r * (K + 1) + k] = Int16(from)
            }
            var best = score[silent], from = silent
            for k in lo...hi where score[k] - voicing * 0.5 > best { best = score[k] - voicing * 0.5; from = k }
            next[silent] = best
            back[r * (K + 1) + silent] = Int16(from)
            swap(&score, &next)
        }

        var state = silent
        for k in lo...hi where score[k] > score[state] { state = k }
        var path = [Int](repeating: -1, count: rows)
        for r in stride(from: rows - 1, through: 0, by: -1) {
            path[r] = state == silent ? -1 : state
            state = Int(back[r * (K + 1) + state])
        }
        return path
    }

    private func tidy(_ input: [Note]) -> [Note] {
        var out: [Note] = []
        for n in input {
            if n.duration < options.shortestNote, let last = out.last, n.start - last.end < 0.03 {
                // A blip while sliding: give its time to the note before it.
                out[out.count - 1].end = n.end
                continue
            }
            // Tiny gap inside one held note.
            if let last = out.last, last.pitch == n.pitch, n.start - last.end < 0.03, n.confidence < 0.3 {
                out[out.count - 1].end = n.end
                continue
            }
            out.append(n)
        }
        out.removeAll { $0.duration < options.shortestNote }
        for i in out.indices { out[i].id = i }
        return out
    }
}

extension Array where Element == Note {
    /// The same note again right after itself becomes one long note. Dance music lets a held note dip on
    /// every beat, and an echo repeats it, which both look like new notes.
    public func joiningRepeats(within gap: Double = 0.3) -> [Note] {
        var out: [Note] = []
        for n in self {
            if let last = out.last, last.pitch == n.pitch, n.start - last.end < gap {
                out[out.count - 1].end = Swift.max(last.end, n.end)
                out[out.count - 1].confidence = Swift.max(last.confidence, n.confidence)
                out[out.count - 1].level = Swift.max(last.level, n.level)
            } else { out.append(n) }
        }
        for i in out.indices { out[i].id = i }
        return out
    }

    /// A slow attack makes one deep note look like two: a short one and a long one. The second becomes part of the first
    /// unless the note really gets louder there in the sound.
    public func joiningSwells(in sound: Rises) -> [Note] {
        var out: [Note] = [], before = 0.0
        for n in self {
            if let last = out.last, last.pitch == n.pitch, n.start - last.end < 0.3 {
                let rise = sound.rise(of: n)
                if rise < 4 || rise < 9 && Swift.min(before, n.duration) < 0.35 && n.start - last.end < 0.03 {
                    out[out.count - 1].end = n.end
                    out[out.count - 1].confidence = Swift.max(last.confidence, n.confidence)
                    out[out.count - 1].level = Swift.max(last.level, n.level)
                    before = n.duration
                    continue
                }
            }
            out.append(n)
            before = n.duration
        }
        for i in out.indices { out[i].id = i }
        return out
    }

    /// These notes with a bass line under them. The same key at the same time counts for the bass.
    public func with(bass: [Note]) -> [Note] {
        let bass = bass.map { n -> Note in var n = n; n.isBass = true; return n }
        var out = filter { n in !bass.contains { $0.pitch == n.pitch && Swift.min($0.end, n.end) - Swift.max($0.start, n.start) > 0.03 } } + bass
        out.sort { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        for i in out.indices { out[i].id = i }
        return out
    }

    /// Moves the starts or the ends of these notes, at most to the edges of the recording. No note gets shorter than `shortest`.
    public func stretching(_ ids: Set<Int>, start: Double = 0, end: Double = 0, shortest: Double = 0.05, duration: Double) -> [Note] {
        map { n in
            guard ids.contains(n.id) else { return n }
            var m = n
            let least = Swift.min(shortest, n.duration)
            if start != 0 { m.start = Swift.max(0, Swift.min(n.end - least, n.start + start)) }
            if end != 0 { m.end = Swift.max(n.start + least, Swift.min(Swift.max(duration, n.end), n.end + end)) }
            return m
        }.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
    }

    /// A key has to go up before it's pressed again: a note ends where the same key of the same line comes next.
    /// Two that start together are one. Notes can overlap like this after they were moved by hand.
    public func releasingKeys() -> [Note] {
        var out: [Note] = [], last: [Int: Int] = [:]
        for n in self {
            let k = n.pitch * 2 + (n.isBass ? 1 : 0)
            if let i = last[k], out[i].end > n.start {
                if n.start - out[i].start < 0.03 { out[i].end = Swift.max(out[i].end, n.end); continue }
                out[i].end = n.start
            }
            last[k] = out.count
            out.append(n)
        }
        return out
    }

    /// Slow, floating sounds swell all the time, so one held note seems to start again and again. In music with a beat,
    /// repeats come in time. When they don't, they are swells: the same note right after itself becomes one long note,
    /// also in another octave, and a blip in the middle of a held note is dropped.
    public func settled() -> [Note] {
        func same(_ a: Note, _ b: Note) -> Bool { (a.pitch - b.pitch) % 12 == 0 }
        let again = zip(self, dropFirst()).filter { same($0, $1) && $1.start - $0.end < 0.3 }.map { $1.start }
        // Only when it's clear: few moments fit some beat by chance, and played repeats are often a bit loose.
        guard again.count >= 20, Rhythm.regularity(again) < 0.3 else { return self }

        var out: [Note] = []
        var held: [Int: Double] = [:]       // how long each octave of the last note lasts
        for n in self {
            if let last = out.last, same(last, n), n.start - last.end < 0.5 {
                held[n.pitch, default: 0] += n.duration
                let i = out.count - 1
                if held[n.pitch]! > held[last.pitch]! { out[i].pitch = n.pitch; out[i].heardPitch = n.heardPitch }
                out[i].end = Swift.max(last.end, n.end)
                out[i].confidence = Swift.max(last.confidence, n.confidence)
                out[i].level = Swift.max(last.level, n.level)
            } else {
                out.append(n)
                held = [n.pitch: n.duration]
            }
        }
        while let i = out.indices.dropFirst().dropLast().filter({ out[$0].duration < 0.4 && same(out[$0 - 1], out[$0 + 1]) && out[$0 + 1].start - out[$0 - 1].end < 1 })
            .min(by: { out[$0].duration < out[$1].duration }) {
            let a = out[i - 1], b = out[i + 1]
            var n = a.duration >= b.duration ? a : b
            (n.start, n.end) = (a.start, b.end)
            n.confidence = Swift.max(a.confidence, b.confidence)
            n.level = Swift.max(a.level, b.level)
            out.replaceSubrange((i - 1)...(i + 1), with: [n])
        }
        for i in out.indices { out[i].id = i }
        return out
    }
}
