import Foundation

/// Finds the pitch of a single voice or instrument right now (the YIN method), for the microphone view.
public struct LivePitch {
    public let sampleRate: Double
    public var threshold: Float = 0.15
    public init(sampleRate: Double) { self.sampleRate = sampleRate }

    /// How many samples `pitch(of:)` wants: enough for two periods of a low male voice.
    public var windowLength: Int { Int(sampleRate / 65) * 2 }

    /// MIDI pitch with its fraction, or nil when it's quiet or not a clear note.
    public func pitch(of x: ArraySlice<Float>) -> Double? {
        let x = Array(x.suffix(windowLength))
        let half = x.count / 2
        guard half > 32 else { return nil }
        let rms = (x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot()
        guard rms > 0.004 else { return nil }
        var d = [Float](repeating: 1, count: half)
        var running: Float = 0
        let minLag = max(2, Int(sampleRate / 1600))
        return x.withUnsafeBufferPointer { x -> Double? in
            for lag in 1..<half {
                var s: Float = 0
                for i in 0..<half { let e = x[i] - x[i + lag]; s += e * e }
                running += s
                d[lag] = running > 0 ? s * Float(lag) / running : 1
            }
            var lag = minLag
            while lag < half - 1 {
                if d[lag] < threshold {
                    while lag + 1 < half - 1 && d[lag + 1] < d[lag] { lag += 1 }
                    let a = d[lag - 1], b = d[lag], c = d[lag + 1]
                    let curve = a - 2 * b + c
                    let shift = curve > 0 ? Double(0.5 * (a - c) / curve) : 0
                    return MelodyCore.pitch(ofFrequency: sampleRate / (Double(lag) + shift))
                }
                lag += 1
            }
            return nil
        }
    }
}
