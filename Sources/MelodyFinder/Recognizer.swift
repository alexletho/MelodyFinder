import CoreML
import Foundation
import MelodyCore

struct AppError: LocalizedError {
    var message: String
    /// Trying again won't help.
    var isFinal: Bool
    init(_ message: String, isFinal: Bool = false) { self.message = message; self.isFinal = isFinal }
    var errorDescription: String? { message }
}

/// What to listen for in the recording.
enum Source: String, CaseIterable, Identifiable {
    case auto = "Automatic"
    case lead = "Melody"
    case voice = "Singing"
    case bass = "Bass"
    case both = "Melody + Bass"
    case all = "All Notes"
    case solo = "One Instrument"
    var id: String { rawValue }

    var help: String {
        switch self {
        case .auto: "Singing if there is any, otherwise the melody or the bass, whichever is clearer"
        case .lead: "The instrument that plays the melody in a band or a track"
        case .voice: "Only the singer"
        case .bass: "Only the bass line"
        case .both: "The melody and the bass line under it, each with its own sound"
        case .all: "Everything but the drums, chords included"
        case .solo: "For a recording of one voice or instrument, taken as it is"
        }
    }
}

/// Everything the networks heard. Notes can be found in it again quickly with other settings.
struct Heard {
    /// The song taken apart, at 22.05 kHz.
    struct Parts {
        var voice: [Float], left: [Float], right: [Float], bass: [Float]
        var voiceShare: Double
        /// Bass or drums play along with something else, so this isn't one instrument.
        var isBand: Bool
    }
    enum Line {
        /// One voice or instrument.
        case single(PitchMap)
        /// One deep line, and how it rises.
        case bass(PitchMap, Rises)
        /// Several notes at once.
        case several(Arrangement)
    }
    /// The whole recording, for key and tempo.
    var everything: PitchMap
    var parts: Parts?
    var lines: [Source: Line] = [:]

    /// What "Automatic" comes down to; nil until the song was taken apart.
    /// Solos have 1.0 voices. Up to 1.75 it can be one instrument with some echo, but also a loud band in which
    /// the network hears few notes (a rock song had 1.5), so that is decided by what else plays.
    /// Otherwise the singer has to be heard, if there may be one, and without a singer both the lead and the bass.
    var automatic: Source? {
        if everything.voices <= 1.2 { return .solo }
        guard let parts else { return nil }
        if everything.voices <= 1.75, !parts.isBand { return .solo }
        guard let melody else { return nil }
        if melody == .voice { return .voice }
        guard lines[.bass] != nil else { return nil }
        return bassLeads(over: notes(for: .lead), bass: notes(for: .bass)) ? .bass : .lead
    }

    /// Where the melody of a band is: with the singer or with the instruments. nil until that's known.
    var melody: Source? {
        guard let parts else { return nil }
        if mayBeSung(share: parts.voiceShare) {
            guard lines[.voice] != nil else { return nil }
            if voiceLeads(share: parts.voiceShare, notes: notes(for: .voice).count, seconds: everything.times.last ?? 0) { return .voice }
        }
        return lines[.lead] != nil ? .lead : nil
    }

    func has(_ source: Source) -> Bool {
        switch source {
        case .auto: automatic != nil
        case .both: lines[.bass] != nil && melody != nil
        case .all: lines[.bass] != nil && lines[.lead] != nil
        default: lines[source] != nil
        }
    }

    func notes(_ options: MelodyTracker.Options = .init().deep, for source: Source, joinRepeats: Bool = false) -> [Note] {
        // With the whole range, where it starts depends on the part: a bass goes deeper than a melody.
        var above = options
        if options.lowestPitch == options.deep.lowestPitch { above.lowestPitch = MelodyTracker.Options().lowestPitch }
        func joined(_ n: [Note]) -> [Note] { joinRepeats ? n.joiningRepeats() : n }
        switch source {
        case .auto: return automatic.map { notes(options, for: $0, joinRepeats: joinRepeats) } ?? []
        case .both: return melody.map { notes(options, for: $0, joinRepeats: joinRepeats).with(bass: notes(options, for: .bass, joinRepeats: joinRepeats)) } ?? []
        case .all:
            // The bass by itself is heard better than in between the others.
            guard case .several(let others)? = lines[.lead] else { return [] }
            return others.everyNote(options: above).with(bass: notes(options, for: .bass)).map { var n = $0; n.isBass = false; return n }
        case .lead, .voice, .bass, .solo:
            switch lines[source] {
            case .single(let map)?: return joined(MelodyTracker(options: above).notes(in: map))
            case .bass(let map, let rises)?: return joined(MelodyTracker(options: options).notes(in: map).settled().joiningSwells(in: rises))
            case .several(let a)?: return joined(a.melody(options: above).settled())
            case nil: return []
            }
        }
    }
}

/// Runs the two networks: Basic Pitch hears the notes, Demucs takes a mix apart.
final class Recognizer {
    private let pitchModel: MLModel
    /// Loaded when the first mix comes along.
    private lazy var separation = Result { try Self.load("Demucs", .cpuAndGPU) }

    init() throws { pitchModel = try Self.load("BasicPitch", .cpuAndGPU) }

    private static func load(_ name: String, _ units: MLComputeUnits) throws -> MLModel {
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else {
            throw AppError("The app is incomplete: \(name) is missing. Build it again with build.sh.", isFinal: true)
        }
        let c = MLModelConfiguration()
        c.computeUnits = units
        return try MLModel(contentsOf: url, configuration: c)
    }

    /// `known` is what was already heard in the same recording; only what's missing is done.
    func hear(_ audio: Recording, source: Source, known: Heard? = nil, progress: @escaping (Double, String) -> Void) throws -> Heard {
        let analyzer = PitchAnalyzer(network: pitch)
        let half = PitchAnalyzer.sampleRate / Recording.sampleRate

        progress(0, "Listening to the notes")
        var heard: Heard
        if let known { heard = known } else {
            let all = try analyzer.analyzeRetuned(resample(audio.mono, ratio: half)) { progress($0 * 0.3, "Listening to the notes") }.map
            heard = Heard(everything: all)
        }
        if source == .solo || (source == .auto && heard.automatic == .solo) {
            heard.lines[.solo] = .single(heard.everything)
            return heard
        }

        try Task.checkCancellation()
        if heard.parts == nil {
            progress(0.3, "Taking the song apart")
            let p = try SourceSeparator(network: separate).separate(left: audio.left, right: audio.right) {
                progress(0.3 + $0 * 0.4, "Taking the song apart")
            }
            try Task.checkCancellation()
            // What was taken away from the mix is bass and drums.
            var kept = 0.0, removed = 0.0
            for i in p.left.indices {
                let k = Double(p.left[i] + p.right[i]) * 0.5, m = Double(audio.left[i] + audio.right[i]) * 0.5
                kept += k * k
                removed += (m - k) * (m - k)
            }
            heard.parts = Heard.Parts(voice: resample(p.voice, ratio: half), left: resample(p.left, ratio: half), right: resample(p.right, ratio: half),
                                      bass: resample(p.bass, ratio: half), voiceShare: p.voiceShare,
                                      isBand: min(kept, removed) > 0.05 * (kept + removed))
        }
        // One instrument with some echo is only recognized as such now.
        if source == .auto, heard.automatic == .solo { heard.lines[.solo] = .single(heard.everything) }
        guard !heard.has(source), let parts = heard.parts else { return heard }
        try Task.checkCancellation()
        let text = source == .all ? "Finding the notes" : "Finding the melody"
        // Automatic follows the singer if there is one, otherwise it compares the lead with the bass.
        let singer: [Source] = mayBeSung(share: parts.voiceShare) ? [.voice] : []
        var wanted: [Source] = switch source {
        case .auto: singer + [.lead, .bass]
        case .both: [.bass] + singer + [.lead]
        case .all: [.bass, .lead]
        default: [source]
        }
        wanted.removeAll { heard.lines[$0] != nil }
        var done = 0.0
        let report: (Double) -> Void = { progress(0.7 + (done + $0) / Double(wanted.count) * 0.25, text) }
        report(0)

        func several(_ left: [Float], _ right: [Float]) throws -> Heard.Line {
            let sound = zip(left, right).map { ($0 + $1) * 0.5 }
            let r = try analyzer.analyzeCarefully(sound, progress: report)
            return .several(Arrangement(map: r.map.withoutSilence(sound, limit: 45), left: left, right: right, tuning: r.tuning))
        }
        for s in wanted where !heard.has(source) {
            switch s {
            case .solo: heard.lines[.solo] = .single(heard.everything)
            case .voice: heard.lines[.voice] = .single(try analyzer.analyzeRetuned(parts.voice, progress: report).map.withoutSilence(parts.voice, limit: 35))
            case .bass:
                let r = try analyzer.analyzeBass(parts.bass, others: zip(parts.left, parts.right).map { ($0 + $1) * 0.5 }, progress: report)
                heard.lines[.bass] = .bass(r.map, Rises(sound: r.sound))
                _ = heard.notes(for: .bass)     // measures the rises now, so that later changes are instant
            default: heard.lines[.lead] = try several(parts.left, parts.right)
            }
            done += 1
        }
        return heard
    }

    func separate(_ spectrum: [Float], _ audio: [Float]) throws -> (spectra: [Float], waves: [Float]) {
        try Task.checkCancellation()
        return try autoreleasepool {
            let input = try MLDictionaryFeatureProvider(dictionary: [
                "spectrum": array(spectrum, [1, 4, SourceSeparator.bins, SourceSeparator.frames]),
                "audio": array(audio, [1, 2, SourceSeparator.length]),
            ])
            let out = try separation.get().prediction(from: input)
            return (try values("spectra", out), try values("waves", out))
        }
    }

    func pitch(_ window: [Float]) throws -> (contour: [Float], note: [Float], onset: [Float]) {
        try Task.checkCancellation()
        let input = try MLDictionaryFeatureProvider(dictionary: ["input_2": array(window, [1, PitchAnalyzer.windowLength, 1])])
        let out = try pitchModel.prediction(from: input)
        return (try values("Identity", out), try values("Identity_1", out), try values("Identity_2", out))
    }

    // Whole blocks of memory are copied here: going through MLShapedArray took three times as long as the network itself.

    private func array(_ x: [Float], _ shape: [Int]) throws -> MLMultiArray {
        let a = try MLMultiArray(shape: shape as [NSNumber], dataType: .float32)
        precondition(a.count == x.count)
        a.withUnsafeMutableBytes { to, _ in x.withUnsafeBytes { to.copyMemory(from: $0) } }
        return a
    }

    private func values(_ name: String, _ out: MLFeatureProvider) throws -> [Float] {
        guard let a = out.featureValue(for: name)?.multiArrayValue else { throw AppError("The recognizer gave no result (\(name)).") }
        let shape = a.shape.map(\.intValue), strides = a.strides.map(\.intValue)
        guard a.dataType == .float32, strides.last == 1, let row = shape.last, row > 0 else {
            return MLShapedArray<Float>(converting: a).scalars
        }
        return a.withUnsafeBufferPointer(ofType: Float.self) { from in
            [Float](unsafeUninitializedCapacity: a.count) { to, count in
                // Rows can have unused space between them.
                var index = [Int](repeating: 0, count: shape.count - 1)
                for r in 0..<(a.count / row) {
                    let start = zip(index, strides).reduce(0) { $0 + $1.0 * $1.1 }
                    (to.baseAddress! + r * row).initialize(from: from.baseAddress! + start, count: row)
                    var d = index.count - 1
                    while d >= 0 {
                        index[d] += 1
                        if index[d] < shape[d] { break }
                        index[d] = 0
                        d -= 1
                    }
                }
                count = a.count
            }
        }
    }
}
