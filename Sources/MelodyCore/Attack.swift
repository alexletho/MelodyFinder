import Foundation

/// Measures how loud single notes are in a sound at 22.05 kHz, for example right before and right after they start.
enum Attack {
    static let size = 4096, hop = 512

    /// The frames right before and right after a start.
    static func spans(_ start: Double) -> [Range<Int>] {
        let f = Int(start * PitchAnalyzer.sampleRate / Double(hop))
        return [(f - 4)..<(f - 1), (f + 1)..<(f + 5)]
    }

    /// How many dB louder it gets.
    static func gain(from a: Double, to b: Double) -> Double { max(-10, min(30, 10 * log10((b + 1e-9) / (a + 1e-9)))) }

    /// How many dB the first five harmonics of a key rise around a moment, from the quietest just before to the loudest just after.
    static func rise(at time: Double, pitch: Int, in sound: [Float]) -> Double {
        let size = 2048, hop = 256, rate = PitchAnalyzer.sampleRate
        let window = (0..<size).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1)) }
        let waves = (1...5).map { h -> (c: [Double], s: [Double]) in
            let w = 2 * Double.pi * frequency(ofPitch: Double(pitch)) * Double(h) / rate
            return ((0..<size).map { window[$0] * cos(w * Double($0)) }, (0..<size).map { window[$0] * sin(w * Double($0)) })
        }
        var before = Double.infinity, after = 0.0
        for t in stride(from: time - 0.18, through: time + 0.2, by: Double(hop) / rate) {
            let from = Int(t * rate) - size / 2
            guard from >= 0, from + size <= sound.count else { continue }
            var power = 1e-9
            for (c, s) in waves {
                var x = 0.0, y = 0.0
                for i in 0..<size { let v = Double(sound[from + i]); x += v * c[i]; y += v * s[i] }
                power += x * x + y * y
            }
            if t <= time + 0.02 { before = min(before, power) }
            if t > time - 0.02 { after = max(after, power) }
        }
        return before.isFinite && after > 0 ? 10 * log10(after / before) : 0
    }

    /// For each probe and each of its spans of frames: the average power of the first harmonics. Harmonics above the sound's range are 0.
    static func power(in sound: [Float], harmonics: Int, _ probes: [(pitch: Double, spans: [Range<Int>])]) -> [[[Double]]] {
        let n = sound.count, frames = n / hop + 1
        struct Probe { var spans: [Range<Int>], bands: [ClosedRange<Int>] = [], sums: [[Float]] = [] }
        var starting = [[Int]](repeating: [], count: frames)
        var all = probes.enumerated().map { i, wanted -> Probe in
            var p = Probe(spans: wanted.spans.map { s in
                let a = min(frames - 1, max(0, s.lowerBound))
                return a..<max(a + 1, min(frames, s.upperBound))
            })
            let f0 = frequency(ofPitch: wanted.pitch)
            for h in 1...harmonics {
                let c = f0 * Double(h) * Double(size) / PitchAnalyzer.sampleRate
                let lo = Int((c * 0.985 - 0.5).rounded(.toNearestOrEven)), hi = max(Int((c * 1.015 + 0.5).rounded(.toNearestOrEven)), lo + 1)
                if hi > size / 2 { break }
                p.bands.append(lo...hi)
            }
            p.sums = [[Float]](repeating: [Float](repeating: 0, count: p.bands.reduce(0) { $0 + $1.count }), count: p.spans.count)
            starting[p.spans.map(\.lowerBound).min()!].append(i)
            return p
        }
        let last = all.map { $0.spans.map(\.upperBound).max()! }
        let fft = FFT(size: size)
        // Symmetric window, as in training.
        let window = (0..<size).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1))) }
        var re = [Float](repeating: 0, count: size), im = re, active: [Int] = []
        for f in 0..<frames {
            active.removeAll { last[$0] <= f }
            active += starting[f]
            guard active.contains(where: { all[$0].spans.contains { $0.contains(f) } }) else { continue }
            for i in 0..<size {
                let k = f * hop - size / 2 + i
                re[i] = k >= 0 && k < n ? sound[k] * window[i] : 0
                im[i] = 0
            }
            fft.transform(&re, &im)
            for p in active {
                for s in all[p].spans.indices where all[p].spans[s].contains(f) {
                    var at = 0
                    for band in all[p].bands {
                        for b in band { all[p].sums[s][at] += re[b] * re[b] + im[b] * im[b]; at += 1 }
                    }
                }
            }
        }
        return all.map { p in
            zip(p.spans, p.sums).map { span, sum in
                var at = 0
                let power = p.bands.map { band -> Double in
                    defer { at += band.count }
                    return Double(sum[at..<(at + band.count)].max()!) / Double(span.count)
                }
                return power + [Double](repeating: 0, count: harmonics - power.count)
            }
        }
    }
}

/// How much single notes get louder where they start in a sound at 22.05 kHz. Remembers them, as measuring takes a moment.
public final class Rises: @unchecked Sendable {
    private struct Moment: Hashable { var pitch: Int, start: Double }
    private let sound: [Float], lock = NSLock()
    private var known: [Moment: Double] = [:]
    public init(sound: [Float]) { self.sound = sound }

    func rise(of n: Note) -> Double {
        let m = Moment(pitch: n.pitch, start: n.start)
        lock.lock()
        defer { lock.unlock() }
        if let r = known[m] { return r }
        let r = Attack.rise(at: n.start, pitch: n.pitch, in: sound)
        known[m] = r
        return r
    }
}
