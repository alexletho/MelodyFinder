import Foundation

/// Takes a song apart with Demucs. The drums are dropped; the voice, the bass and the remaining
/// instruments are kept. The network is passed in, so this file has no Apple dependency.
public struct SourceSeparator {
    public static let length = 343_980              // samples in one piece, 7.8 s at 44.1 kHz
    public static let bins = 2048, frames = 336
    static let window = 4096, hop = 1024, edge = 1536
    static let stride = length * 3 / 4

    /// `spectrum` is [left real, left imaginary, right real, right imaginary][bin 2048][frame 336], `audio` is [left, right][sample].
    /// Both results start with the source: drums, bass, other, vocals; then the same layout as the input.
    public typealias Network = (_ spectrum: [Float], _ audio: [Float]) throws -> (spectra: [Float], waves: [Float])

    public struct Result {
        /// Singing only, mono.
        public var voice: [Float]
        /// Everything but drums and bass.
        public var left: [Float], right: [Float]
        /// Bass only, mono.
        public var bass: [Float]
        /// How much of voice and instruments together is singing, 0...1.
        public var voiceShare: Double
    }

    let network: Network
    public init(network: @escaping Network) { self.network = network }

    public func separate(left: [Float], right: [Float], progress: (Double) -> Void = { _ in }) throws -> Result {
        let n = left.count, L = Self.length
        precondition(right.count == n && n > 1)
        // Demucs expects the loudness of the whole song to be evened out.
        var sum = 0.0
        for i in 0..<n { sum += Double(left[i] + right[i]) * 0.5 }
        let mean = sum / Double(n)
        var square = 0.0
        for i in 0..<n { let d = Double(left[i] + right[i]) * 0.5 - mean; square += d * d }
        let scale = Float(max(1e-5, (square / Double(n - 1)).squareRoot())), offset = Float(mean)

        var voice = [Float](repeating: 0, count: n), l = voice, r = voice, bass = voice, weight = voice
        var sung = 0.0, played = 0.0
        let fft = FFT(size: Self.window), win = hann(Self.window)
        var at = 0
        while at < n {
            let size = min(L, n - at)
            // A short last piece is filled up with the music around it.
            let first = at - (L - size) / 2
            var a = [Float](repeating: 0, count: 2 * L)
            for i in max(0, -first)..<min(L, n - first) {
                a[i] = (left[first + i] - offset) / scale
                a[L + i] = (right[first + i] - offset) / scale
            }
            let (spectra, waves) = try network(Self.spectrum(a, fft, win), a)
            let v = Self.sound(spectra, waves, source: 3, fft, win)
            let o = Self.sound(spectra, waves, source: 2, fft, win)
            let b = Self.sound(spectra, waves, source: 1, fft, win)
            let skip = at - first
            for i in 0..<size {
                let k = skip + i
                sung += Double(v[k] * v[k] + v[L + k] * v[L + k])
                played += Double(o[k] * o[k] + o[L + k] * o[L + k])
                let w = Float(min(i + 1, L - i)) / Float(L / 2)
                let vl = v[k], vr = v[L + k]
                voice[at + i] += w * 0.5 * (vl + vr)
                l[at + i] += w * (vl + o[k])
                r[at + i] += w * (vr + o[L + k])
                bass[at + i] += w * 0.5 * (b[k] + b[L + k])
                weight[at + i] += w
            }
            at += Self.stride
            progress(min(1, Double(at) / Double(n)))
        }
        for i in 0..<n {
            let g = scale / weight[i]
            voice[i] *= g; l[i] *= g; r[i] *= g; bass[i] *= g
        }
        return Result(voice: voice, left: l, right: r, bass: bass, voiceShare: sung + played > 0 ? sung / (sung + played) : 0)
    }

    /// Demucs' own spectrogram: 336 frames, mirrored at the edges, scaled by 1/64.
    static func spectrum(_ a: [Float], _ fft: FFT, _ win: [Float]) -> [Float] {
        let W = window, B = bins, F = frames, L = length
        var out = [Float](repeating: 0, count: 4 * B * F)
        var re = [Float](repeating: 0, count: W), im = re
        let g = 1 / Float(W).squareRoot()
        for f in 0..<F {
            for i in 0..<W {
                var k = f * hop - edge + i
                if k < 0 { k = -k } else if k >= L { k = 2 * L - 2 - k }
                re[i] = a[k] * win[i] * g
                im[i] = a[L + k] * win[i] * g
            }
            fft.transform(&re, &im)
            for b in 0..<B {
                let m = (W - b) & (W - 1)
                out[b * F + f] = 0.5 * (re[b] + re[m])
                out[(B + b) * F + f] = 0.5 * (im[b] - im[m])
                out[(2 * B + b) * F + f] = 0.5 * (im[b] + im[m])
                out[(3 * B + b) * F + f] = 0.5 * (re[m] - re[b])
            }
        }
        return out
    }

    /// One source as sound, [left, right][sample]: its spectrum turned back into a wave, plus the wave part.
    static func sound(_ spectra: [Float], _ waves: [Float], source s: Int, _ fft: FFT, _ win: [Float]) -> [Float] {
        let W = window, B = bins, F = frames, L = length
        var out = [Float](repeating: 0, count: 2 * L)
        var re = [Float](repeating: 0, count: W), im = re
        // Four overlapping Hann windows squared add up to 1.5.
        let g = Float(W).squareRoot() / 1.5
        let base = s * 4 * B * F
        for f in 0..<F {
            re[B] = 0; im[B] = 0
            for b in 0..<B {
                let lr = spectra[base + b * F + f], li = spectra[base + (B + b) * F + f]
                let rr = spectra[base + (2 * B + b) * F + f], ri = spectra[base + (3 * B + b) * F + f]
                if b == 0 { re[0] = lr; im[0] = rr; continue }
                // left + i * right, so that both come out of one transform
                re[b] = lr - ri; im[b] = li + rr
                re[W - b] = lr + ri; im[W - b] = rr - li
            }
            fft.transform(&re, &im, inverse: true)
            let start = f * hop - edge
            for i in max(0, -start)..<min(W, L - start) {
                out[start + i] += re[i] * win[i] * g
                out[L + start + i] += im[i] * win[i] * g
            }
        }
        for i in 0..<(2 * L) { out[i] += waves[s * 2 * L + i] }
        return out
    }
}
