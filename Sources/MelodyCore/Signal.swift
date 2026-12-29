import Foundation

/// Radix-2 complex FFT with its tables prepared once.
public final class FFT {
    public let size: Int
    private let cosT: [Float], sinT: [Float]
    private let order: [Int32]

    public init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0, "size must be a power of two")
        self.size = size
        cosT = (0..<size / 2).map { Float(cos(2 * Double.pi * Double($0) / Double(size))) }
        sinT = (0..<size / 2).map { Float(-sin(2 * Double.pi * Double($0) / Double(size))) }
        let bits = size.trailingZeroBitCount
        order = (0..<size).map { i in
            var r = 0
            for b in 0..<bits where i & (1 << b) != 0 { r |= 1 << (bits - 1 - b) }
            return Int32(r)
        }
    }

    /// In-place transform. The inverse includes the 1/size factor.
    public func transform(_ re: inout [Float], _ im: inout [Float], inverse: Bool = false) {
        precondition(re.count == size && im.count == size)
        let n = size
        re.withUnsafeMutableBufferPointer { re in
            im.withUnsafeMutableBufferPointer { im in
                cosT.withUnsafeBufferPointer { cosT in
                    sinT.withUnsafeBufferPointer { sinT in
                        for i in 0..<n {
                            let j = Int(order[i])
                            if j > i { re.swapAt(i, j); im.swapAt(i, j) }
                        }
                        var half = 1
                        while half < n {
                            let stride = n / (2 * half)
                            var base = 0
                            while base < n {
                                for k in 0..<half {
                                    let c = cosT[k * stride]
                                    let s = inverse ? -sinT[k * stride] : sinT[k * stride]
                                    let a = base + k, b = a + half
                                    let tr = re[b] * c - im[b] * s
                                    let ti = re[b] * s + im[b] * c
                                    re[b] = re[a] - tr; im[b] = im[a] - ti
                                    re[a] += tr; im[a] += ti
                                }
                                base += 2 * half
                            }
                            half *= 2
                        }
                        if inverse {
                            let g = 1 / Float(n)
                            for i in 0..<n { re[i] *= g; im[i] *= g }
                        }
                    }
                }
            }
        }
    }
}

public func hann(_ n: Int) -> [Float] {
    (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
}

/// Takes away everything above `top` Hz; it is gone about 9 Hz higher. Nothing is delayed.
func lowPass(_ x: [Float], below top: Double, rate: Double) -> [Float] {
    let half = 2047, size = 16384, hop = size - 2 * half
    var tap = (-half...half).map { i -> Double in
        let w = 0.54 + 0.46 * cos(Double.pi * Double(i) / Double(half))
        return w * (i == 0 ? 2 * top / rate : sin(2 * Double.pi * top / rate * Double(i)) / (Double.pi * Double(i)))
    }
    let sum = tap.reduce(0, +)
    tap = tap.map { $0 / sum }
    let fft = FFT(size: size)
    var hr = tap.map(Float.init) + [Float](repeating: 0, count: size - tap.count), hi = [Float](repeating: 0, count: size)
    fft.transform(&hr, &hi)
    var out = [Float](repeating: 0, count: x.count), start = 0
    while start < x.count {
        var re = [Float](repeating: 0, count: size), im = re
        for i in 0..<min(hop, x.count - start) { re[i] = x[start + i] }
        fft.transform(&re, &im)
        for i in 0..<size { (re[i], im[i]) = (re[i] * hr[i] - im[i] * hi[i], re[i] * hi[i] + im[i] * hr[i]) }
        fft.transform(&re, &im, inverse: true)
        for i in 0..<(hop + 2 * half) where (0..<x.count).contains(start + i - half) { out[start + i - half] += re[i] }
        start += hop
    }
    return out
}

/// Band-limited resampling. `ratio` is output rate / input rate.
public func resample(_ x: [Float], ratio: Double) -> [Float] {
    guard abs(ratio - 1) > 1e-9, !x.isEmpty else { return x }
    let cutoff = min(1, ratio) * 0.95
    let halfWidth = Int((16 / min(1, ratio)).rounded(.up))
    let phases = 256
    let taps = 2 * halfWidth
    // Table of the windowed sinc for each sub-sample phase, plus one so that phases can be interpolated.
    var table = [Float](repeating: 0, count: (phases + 1) * taps)
    for p in 0...phases {
        let frac = Double(p) / Double(phases)
        var sum = 0.0
        var row = [Double](repeating: 0, count: taps)
        for t in 0..<taps {
            let d = Double(t - halfWidth + 1) - frac
            let u = d / Double(halfWidth)
            guard abs(u) < 1 else { continue }
            let a = Double.pi * d * cutoff
            let sinc = abs(a) < 1e-9 ? 1 : sin(a) / a
            row[t] = sinc * (0.5 + 0.5 * cos(Double.pi * u))
            sum += row[t]
        }
        for t in 0..<taps { table[p * taps + t] = Float(row[t] / sum) }
    }
    let count = Int((Double(x.count) * ratio).rounded(.down))
    var out = [Float](repeating: 0, count: count)
    x.withUnsafeBufferPointer { x in
        table.withUnsafeBufferPointer { table in
            for i in 0..<count {
                let pos = Double(i) / ratio
                let base = Int(pos)
                let ph = (pos - Double(base)) * Double(phases)
                let p = Int(ph), f = Float(ph - Double(p))
                let first = base - halfWidth + 1
                var acc: Float = 0
                let lo = max(0, -first), hi = min(taps, x.count - first)
                if lo < hi {
                    for t in lo..<hi {
                        let w = table[p * taps + t] * (1 - f) + table[(p + 1) * taps + t] * f
                        acc += x[first + t] * w
                    }
                }
                out[i] = acc
            }
        }
    }
    return out
}
