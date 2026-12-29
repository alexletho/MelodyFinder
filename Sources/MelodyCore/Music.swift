import Foundation

/// Whether someone sings the tune: only a bit of sound, or a few calls, isn't a melody.
/// In 117 real songs this chose better than the sound alone.
/// `share` is how much of the sound without bass and drums is voice.
public func voiceLeads(share: Double, notes: Int, seconds: Double) -> Bool { mayBeSung(share: share) && Double(notes) >= seconds }
public func mayBeSung(share: Double) -> Bool { share > 0.1 }

/// Whether the bass carries the tune: what plays above it holds one note nearly all the time.
public func bassLeads(over lead: [Note], bass: [Note]) -> Bool {
    /// The share of the time that goes to the most common note, in any octave.
    func drone(_ n: [Note]) -> Double {
        let time = Dictionary(grouping: n) { $0.pitch % 12 }.mapValues { $0.reduce(0) { $0 + $1.duration } }
        return (time.values.max() ?? 0) / max(0.01, time.values.reduce(0, +))
    }
    return bass.count >= 8 && (lead.isEmpty || drone(lead) > 0.8 && drone(bass) < 0.6)
}

/// One note of the melody.
public struct Note: Identifiable, Equatable, Codable, Sendable {
    public var id: Int
    /// MIDI number, 60 is middle C (C4).
    public var pitch: Int
    /// The pitch that was heard, before any fitting to the scale or editing.
    public var heardPitch: Int
    public var start: Double
    public var end: Double
    /// How sure the recognizer is, 0...1.
    public var confidence: Double
    /// Loudness for playback, 0...1.
    public var level: Double
    /// Belongs to the bass line that is shown together with a melody.
    public var isBass = false

    public var duration: Double { end - start }

    public init(id: Int, pitch: Int, start: Double, end: Double, confidence: Double = 1, level: Double = 0.8) {
        self.id = id
        self.pitch = pitch
        self.heardPitch = pitch
        self.start = start
        self.end = end
        self.confidence = confidence
        self.level = level
    }
}

public enum ScaleKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case major = "Major"
    case minor = "Minor"
    case harmonicMinor = "Harmonic minor"
    case dorian = "Dorian"
    case mixolydian = "Mixolydian"
    case majorPentatonic = "Major pentatonic"
    case minorPentatonic = "Minor pentatonic"
    case blues = "Blues"
    case chromatic = "Chromatic (all 12 notes)"

    public var id: String { rawValue }

    public var steps: [Int] {
        switch self {
        case .major: return [0, 2, 4, 5, 7, 9, 11]
        case .minor: return [0, 2, 3, 5, 7, 8, 10]
        case .harmonicMinor: return [0, 2, 3, 5, 7, 8, 11]
        case .dorian: return [0, 2, 3, 5, 7, 9, 10]
        case .mixolydian: return [0, 2, 4, 5, 7, 9, 10]
        case .majorPentatonic: return [0, 2, 4, 7, 9]
        case .minorPentatonic: return [0, 3, 5, 7, 10]
        case .blues: return [0, 3, 5, 6, 7, 10]
        case .chromatic: return Array(0..<12)
        }
    }
}

/// A scale starting on a given note, for example A minor.
public struct Key: Equatable, Codable, Sendable {
    public var tonic: Int
    public var scale: ScaleKind

    public init(tonic: Int, scale: ScaleKind) {
        self.tonic = ((tonic % 12) + 12) % 12
        self.scale = scale
    }

    public func contains(_ pitch: Int) -> Bool {
        scale.steps.contains((((pitch - tonic) % 12) + 12) % 12)
    }

    /// Position in the scale (1 = home note), or nil when the note is outside it.
    public func degree(of pitch: Int) -> Int? {
        scale.steps.firstIndex(of: (((pitch - tonic) % 12) + 12) % 12).map { $0 + 1 }
    }

    /// The major key with the same notes decides whether we write sharps or flats.
    public var usesFlats: Bool {
        let shift: Int
        switch scale {
        case .minor, .harmonicMinor, .minorPentatonic, .blues: shift = 3
        case .dorian: shift = 10
        case .mixolydian: shift = 5
        default: shift = 0
        }
        return [5, 10, 3, 8, 1].contains((tonic + shift) % 12)
    }

    public var name: String { "\(noteName(tonic, flats: usesFlats)) \(scale.rawValue)" }
}

private let sharpNames = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
private let flatNames = ["C", "D♭", "D", "E♭", "E", "F", "G♭", "G", "A♭", "A", "B♭", "B"]

/// Note name without the octave, such as "F♯".
public func noteName(_ pitch: Int, flats: Bool = false) -> String {
    let c = ((pitch % 12) + 12) % 12
    return flats ? flatNames[c] : sharpNames[c]
}

/// Note name with its octave, such as "C4" for middle C.
public func fullNoteName(_ pitch: Int, flats: Bool = false) -> String {
    "\(noteName(pitch, flats: flats))\(Int(floor(Double(pitch) / 12)) - 1)"
}

public func frequency(ofPitch pitch: Double) -> Double { 440 * pow(2, (pitch - 69) / 12) }
public func pitch(ofFrequency f: Double) -> Double { 69 + 12 * log2(f / 440) }

public enum KeyFinder {
    // Temperley's key profiles.
    static let major = [5, 2, 3.5, 2, 4.5, 4, 2, 4.5, 2, 3.5, 1.5, 4]
    static let minor = [5, 2, 3.5, 4.5, 2, 4, 2, 4.5, 3.5, 2, 1.5, 4]

    /// How much each of the 12 notes is heard in the melody.
    public static func profile(of notes: [Note]) -> [Double] {
        var h = [Double](repeating: 0, count: 12)
        for n in notes { h[((n.heardPitch % 12) + 12) % 12] += min(n.duration, 1.5) * max(n.confidence, 0.1) }
        return normalized(h)
    }

    public static func normalized(_ h: [Double]) -> [Double] {
        let s = h.reduce(0, +)
        return s > 0 ? h.map { $0 / s } : h
    }

    /// Finds the most likely major or minor key. `accompaniment` is the same 12-note
    /// profile for everything that sounds, which settles relative major against minor.
    public static func detect(notes: [Note], accompaniment: [Double]? = nil) -> Key? {
        guard !notes.isEmpty else { return nil }
        var h = profile(of: notes)
        if let a = accompaniment, a.count == 12, a.reduce(0, +) > 0 {
            let n = normalized(a)
            for i in 0..<12 { h[i] = h[i] * 0.65 + n[i] * 0.35 }
        }
        // Melodies tend to end on the home note.
        if let last = notes.max(by: { $0.end < $1.end }) { h[((last.heardPitch % 12) + 12) % 12] += 0.12 }
        var best = (score: -Double.infinity, key: Key(tonic: 0, scale: .major))
        for tonic in 0..<12 {
            for (profile, scale) in [(major, ScaleKind.major), (minor, ScaleKind.minor)] {
                let s = correlation((0..<12).map { h[($0 + tonic) % 12] }, profile)
                if s > best.score { best = (s, Key(tonic: tonic, scale: scale)) }
            }
        }
        return best.key
    }

    static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / Double(a.count), mb = b.reduce(0, +) / Double(b.count)
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in a.indices {
            ab += (a[i] - ma) * (b[i] - mb)
            aa += (a[i] - ma) * (a[i] - ma)
            bb += (b[i] - mb) * (b[i] - mb)
        }
        return aa > 0 && bb > 0 ? ab / sqrt(aa * bb) : 0
    }
}

public enum ScaleFit: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Keep exactly what was heard.
    case off = "As heard"
    /// Move only notes the recognizer was unsure about.
    case gentle = "Fix doubtful notes"
    /// Move every note into the scale.
    case strict = "All into scale"
    public var id: String { rawValue }
}

extension Key {
    /// Moves notes to the nearest note of the scale. Works from `heardPitch`, so it can be re-applied.
    public func fit(_ notes: [Note], mode: ScaleFit) -> [Note] {
        var result = notes
        // The notes around it are those of its own line.
        func near(_ i: Int, _ step: Int) -> Int? {
            var j = i + step
            while notes.indices.contains(j), notes[j].isBass != notes[i].isBass { j += step }
            return notes.indices.contains(j) ? j : nil
        }
        for i in notes.indices {
            let heard = notes[i].heardPitch
            result[i].pitch = heard
            guard mode != .off, !contains(heard) else { continue }
            if mode == .gentle && !(notes[i].confidence < 0.45 || notes[i].duration < 0.12) { continue }
            let options = [1, -1, 2, -2].map { heard + $0 }.filter(contains)
            guard let least = options.map({ abs($0 - heard) }).min() else { continue }
            // On a tie, prefer the one closest to the notes around it.
            let around = [near(i, -1), near(i, 1)].compactMap { $0 }.map { notes[$0].heardPitch }
            let best = options.filter { abs($0 - heard) == least }.min {
                distance($0, around) < distance($1, around)
            }
            result[i].pitch = best ?? heard
        }
        return result
    }

    private func distance(_ p: Int, _ around: [Int]) -> Int { around.reduce(0) { $0 + abs($1 - p) } }
}
