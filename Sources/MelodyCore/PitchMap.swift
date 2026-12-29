import Foundation

/// How strongly each of the 88 piano keys sounds over time.
public struct PitchMap {
    public static let keys = 88, lowest = 21
    /// Time in seconds of each row.
    public var times: [Double]
    /// rows x 88, 0...1: the key is sounding.
    public var note: [Float]
    /// rows x 88, 0...1: the key starts here.
    public var onset: [Float]
    /// rows x 264, three bins for each semitone.
    public var contour: [Float]
    public var rows: Int { times.count }

    public init(times: [Double] = [], note: [Float] = [], onset: [Float] = [], contour: [Float] = []) {
        self.times = times; self.note = note; self.onset = onset; self.contour = contour
    }

    /// Weight of each of the 12 notes in everything that sounds. The lowest note of each moment
    /// counts most: the bass usually plays the root of the chord, and it can't be an overtone.
    public var profile: [Double] {
        var h = [Double](repeating: 0, count: 12)
        for r in 0..<rows {
            var isBass = true
            for k in 0..<Self.keys where note[r * Self.keys + k] > 0.3 {
                h[(k + Self.lowest) % 12] += Double(note[r * Self.keys + k]) * (isBass ? 4 : 1)
                isBass = false
            }
        }
        return h
    }

    /// Without what was heard while the sound was almost silent. The network makes its input equally loud everywhere,
    /// so in a pause of a separated part it hears notes in what little is left of the other instruments.
    /// `limit` is in dB below the loud passages of `sound`, which is at 22.05 kHz.
    public func withoutSilence(_ sound: [Float], limit: Double) -> PitchMap {
        let step = 1024, blocks = sound.count / step
        guard blocks > 2 else { return self }
        let power = (0..<blocks).map { b in sound[(b * step)..<((b + 1) * step)].reduce(Float(0)) { $0 + $1 * $1 } }
        let least = power.sorted()[blocks * 19 / 20] * Float(pow(10, -limit / 10))
        var m = self
        for r in 0..<rows {
            let b = min(blocks - 1, max(0, Int(times[r] * PitchAnalyzer.sampleRate) / step))
            guard power[max(0, b - 1)...min(blocks - 1, b + 1)].max()! < least else { continue }
            for i in (r * Self.keys)..<((r + 1) * Self.keys) { m.note[i] = 0; m.onset[i] = 0 }
            for i in (r * Self.keys * 3)..<((r + 1) * Self.keys * 3) { m.contour[i] = 0 }
        }
        return m
    }

    /// The network likes to hear a deep, held note an octave too low. A low key counts as the key an octave above it
    /// while that one's frequency is far stronger in `sound`, which is at 22.05 kHz.
    public func liftingEmptyLows(in sound: [Float], by limit: Double = 12) -> PitchMap {
        let size = 4096, hop = 512, keys = 40, frames = sound.count / hop + 1, rate = PitchAnalyzer.sampleRate
        guard rows > 0 else { return self }
        let bands = (0..<(keys + 12)).map { k -> Range<Int> in
            func bin(_ p: Double) -> Int { Int((frequency(ofPitch: p) * Double(size) / rate).rounded(.up)) }
            let from = bin(Double(k + Self.lowest) - 0.6)
            return from..<max(from + 1, bin(Double(k + Self.lowest) + 0.6))
        }
        let fft = FFT(size: size), window = (0..<size).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1))) }
        var power = [[Float]](repeating: [Float](repeating: 0, count: frames), count: bands.count)
        for f in 0..<frames {
            var re = [Float](repeating: 0, count: size), im = re
            for i in 0..<size where sound.indices.contains(f * hop - size / 2 + i) { re[i] = sound[f * hop - size / 2 + i] * window[i] }
            fft.transform(&re, &im)
            for (k, band) in bands.enumerated() { power[k][f] = band.reduce(Float(0)) { max($0, re[$1] * re[$1] + im[$1] * im[$1]) } }
        }
        var m = self
        let far = Float(pow(10, limit / 10))
        for r in 0..<rows {
            let f = min(frames - 1, max(0, Int((times[r] * rate / Double(hop)).rounded())))
            func around(_ k: Int) -> Float { power[k][max(0, f - 4)...min(frames - 1, f + 4)].reduce(0, +) }
            for k in stride(from: keys - 1, through: 0, by: -1) where around(k + 12) > far * around(k) + 1e-9 {
                let a = r * Self.keys + k, b = a + 12
                m.note[b] = max(m.note[a], m.note[b]); m.note[a] = 0
                m.onset[b] = max(m.onset[a], m.onset[b]); m.onset[a] = 0
                for c in 0..<3 {
                    let a = (r * Self.keys + k) * 3 + c, b = a + 36
                    m.contour[b] = max(m.contour[a], m.contour[b]); m.contour[a] = 0
                }
            }
        }
        return m
    }

    /// How far the music sits from standard tuning, in semitones (-0.5...0.5).
    public var tuningOffset: Double {
        let bins = Self.keys * 3
        var x = 0.0, y = 0.0
        for r in 0..<rows {
            var best = 1
            for b in 1..<(bins - 1) where contour[r * bins + b] > contour[r * bins + best] { best = b }
            let c = Double(contour[r * bins + best])
            guard c > 0.3 else { continue }
            let l = Double(contour[r * bins + best - 1]), h = Double(contour[r * bins + best + 1])
            let curve = l - 2 * c + h
            let shift = curve < 0 ? max(-0.5, min(0.5, 0.5 * (l - h) / curve)) : 0
            let angle = 2 * Double.pi * (Double(best) + shift) / 3
            x += c * cos(angle); y += c * sin(angle)
        }
        guard x != 0 || y != 0 else { return 0 }
        // The middle bin of each semitone is the second of its three.
        let offset = atan2(y, x) / (2 * Double.pi) - 1.0 / 3
        return offset < -0.5 ? offset + 1 : offset
    }
}

/// Runs the Basic Pitch network over a recording, two seconds at a time.
public struct PitchAnalyzer {
    public static let sampleRate = 22050.0
    public static let windowLength = 43844
    static let hop = 256, rows = 172, trim = 15
    static let step = windowLength - 2 * trim * hop

    /// Takes 43844 samples; returns 172 rows of contour (264), note (88) and onset (88).
    public typealias Network = (_ window: [Float]) throws -> (contour: [Float], note: [Float], onset: [Float])

    let network: Network
    public init(network: @escaping Network) { self.network = network }

    public func analyze(_ audio: [Float], progress: (Double) -> Void = { _ in }) throws -> PitchMap {
        var map = PitchMap()
        let duration = Double(audio.count) / Self.sampleRate
        var start = -Self.trim * Self.hop
        while start + Self.trim * Self.hop < audio.count {
            var w = [Float](repeating: 0, count: Self.windowLength)
            for i in max(0, -start)..<max(max(0, -start), min(Self.windowLength, audio.count - start)) { w[i] = audio[start + i] }
            let (c, n, o) = try network(w)
            for j in Self.trim..<(Self.rows - Self.trim) {
                let t = Double(start + j * Self.hop) / Self.sampleRate
                // Neighbouring windows overlap by less than a row; skip the repeated one.
                if let last = map.times.last, t < last + 0.006 { continue }
                if t > duration { break }
                map.times.append(t)
                map.contour += c[(j * 264)..<((j + 1) * 264)]
                map.note += n[(j * 88)..<((j + 1) * 88)]
                map.onset += o[(j * 88)..<((j + 1) * 88)]
            }
            start += Self.step
            progress(min(1, Double(start) / Double(audio.count)))
        }
        return map
    }

    /// Like `analyze`, but if the performer is out of tune with a piano (a hum, an old record),
    /// it retunes the recording first so that notes don't fall between two keys.
    public func analyzeRetuned(_ audio: [Float], progress: (Double) -> Void = { _ in }) throws -> (map: PitchMap, tuning: Double) {
        let first = try analyze(audio) { progress($0 * 0.5) }
        let offset = first.tuningOffset
        guard abs(offset) > 0.15 else { progress(1); return (first, offset) }
        // Stretching by this ratio lowers the pitch by `offset` semitones.
        let ratio = pow(2, offset / 12)
        var second = try analyze(resample(audio, ratio: ratio)) { progress(0.5 + $0 * 0.5) }
        second.times = second.times.map { $0 / ratio }
        return (second, offset)
    }

    /// Listens again with the sound moved by some semitones, and averages what was heard. The network makes
    /// other mistakes at another pitch, so this drops some wrong notes. Best for a mix.
    public func analyzeCarefully(_ audio: [Float], progress: (Double) -> Void = { _ in }) throws -> (map: PitchMap, tuning: Double) {
        var (map, tuning) = try analyzeRetuned(audio) { progress($0 * 0.5) }
        guard map.rows > 2 else { return (map, tuning) }
        let others = try [-1, 1].enumerated().map { i, shift in
            try analyzeMoved(audio, by: Double(shift) - (abs(tuning) > 0.15 ? tuning : 0), keys: shift, times: map.times) { progress(0.5 + (Double(i) + $0) * 0.25) }
        }
        for i in map.note.indices { map.note[i] = (map.note[i] + others[0].note[i] + others[1].note[i]) / 3 }
        for i in map.onset.indices { map.onset[i] = (map.onset[i] + others[0].onset[i] + others[1].onset[i]) / 3 }
        for i in map.contour.indices { map.contour[i] = (map.contour[i] + others[0].contour[i] + others[1].contour[i]) / 3 }
        return (map, tuning)
    }

    /// Low notes are hard for the network, so a bass is heard an octave up and written an octave down.
    /// `others` is the sound without bass and drums. While the bass is silent or weaker than the low notes of the others, those
    /// count as the bass: a quiet riff, a synth or a slow low line often ends up there.
    /// They are heard twice, with more and with less of what sounds above them.
    public func analyzeBass(_ bass: [Float], others: [Float], progress: (Double) -> Void = { _ in }) throws -> (map: PitchMap, sound: [Float]) {
        func listen(_ x: [Float], _ from: Double, _ to: Double) throws -> PitchMap {
            try analyzeMoved(x, by: 12, keys: 12, times: nil) { progress(from + $0 * (to - from)) }
        }
        guard others.count == bass.count else { return (try listen(bass, 0, 1).liftingEmptyLows(in: bass), bass) }
        let filled = [120.0, 165].map { top in
            let low = lowPass(others, below: top, rate: Self.sampleRate)
            let gaps = Self.quiet(bass, limit: 35, weakerThan: low, below: top)
            return bass.indices.map { bass[$0] + gaps[$0] * low[$0] }
        }
        var m = try listen(filled[0], 0, 0.5)
        let n = try listen(filled[1], 0.5, 1)
        m.note = zip(m.note, n.note).map(max)
        m.onset = zip(m.onset, n.onset).map(max)
        m.contour = zip(m.contour, n.contour).map(max)
        return (m.liftingEmptyLows(in: filled[1]).withoutSilence(filled[1], limit: 35), filled[1])
    }

    /// For each sample 1 where the sound is almost silent and 0 where it isn't, with soft changes.
    /// With `other` it's also 1 where, over a second, the sound has less than `other` below `top` Hz.
    static func quiet(_ x: [Float], limit: Double, weakerThan other: [Float]? = nil, below top: Double = 0) -> [Float] {
        let step = 1024, blocks = x.count / step
        guard blocks > 2 else { return [Float](repeating: 0, count: x.count) }
        func powers(_ x: [Float]) -> [Float] { (0..<blocks).map { b in x[(b * step)..<((b + 1) * step)].reduce(Float(0)) { $0 + $1 * $1 } } }
        let power = powers(x)
        let least = power.sorted()[blocks * 19 / 20] * Float(pow(10, -limit / 10))
        var silent: [Float] = (0..<blocks).map { b in power[max(0, b - 2)...min(blocks - 1, b + 2)].contains { $0 >= least } ? 0 : 1 }
        if let other {
            let own = powers(lowPass(x, below: top, rate: sampleRate)), others = powers(other)
            func around(_ p: [Float], _ b: Int) -> Float { (-10...10).reduce(Float(0)) { $0 + p[max(0, min(blocks - 1, b + $1))] } }
            for b in 0..<blocks where around(others, b) > around(own, b) { silent[b] = 1 }
        }
        return x.indices.map { i in
            let p = Double(i) / Double(step) - 0.5, b = Int(p.rounded(.down)), w = Float(p - Double(b))
            func at(_ b: Int) -> Float { silent[max(0, min(blocks - 1, b))] }
            return at(b) * (1 - w) + at(b + 1) * w
        }
    }

    /// Moves the sound by `semitones`, listens, and moves what was heard back by `keys`, onto the rows of `times`.
    private func analyzeMoved(_ audio: [Float], by semitones: Double, keys: Int, times: [Double]?, progress: (Double) -> Void) throws -> PitchMap {
        // Fewer samples at the same rate sound higher.
        let ratio = pow(2, -semitones / 12)
        var m = try analyze(resample(audio, ratio: ratio), progress: progress)
        m.times = m.times.map { $0 / ratio }
        guard m.rows > 0 else { return m }
        let target = times ?? m.times, K = PitchMap.keys
        var out = PitchMap(times: target, note: [Float](repeating: 0, count: target.count * K),
                           onset: [Float](repeating: 0, count: target.count * K), contour: [Float](repeating: 0, count: target.count * K * 3))
        var b = 0
        for (r, t) in target.enumerated() {
            while b < m.rows - 1, m.times[b] < t { b += 1 }
            let a = max(0, b - 1)
            let w = b > a ? Float(max(0, min(1, (t - m.times[a]) / (m.times[b] - m.times[a])))) : 1
            for k in max(0, -keys)..<min(K, K - keys) {
                let i = a * K + k + keys, j = b * K + k + keys
                out.note[r * K + k] = m.note[i] * (1 - w) + m.note[j] * w
                // Onsets are one or two rows wide: keep the peak.
                out.onset[r * K + k] = w == 1 ? m.onset[j] : max(m.onset[i], m.onset[j])
                for c in 0..<3 {
                    out.contour[(r * K + k) * 3 + c] = m.contour[i * 3 + c] * (1 - w) + m.contour[j * 3 + c] * w
                }
            }
        }
        return out
    }
}
