import AVFoundation
import MelodyCore
import os

let soundLog = Logger(subsystem: "com.alexletho.melodyfinder", category: "sound")

/// Why a sound didn't load, as the end of a sentence.
func soundProblem(_ error: Error) -> String {
    if let e = error as? AppError { return e.message }
    let e = error as NSError
    switch e.code {
    case -42: return "It needs more files open at once than macOS allows this app."
    case -43: return "Some of its files are missing."
    case -54, -5000: return "macOS doesn't let this app read its files."
    default: return "macOS reported error \(e.code)."
    }
}

/// A sound for playing the melody back.
struct Instrument: Identifiable, Hashable {
    enum Sound: Hashable {
        case sampled(URL)           // an .exs file
        case builtIn(UInt8)         // General MIDI program in the bank that comes with macOS
    }
    var name: String
    var group: String
    var sound: Sound
    var program: UInt8              // closest General MIDI sound, for the exported file

    var id: String {
        switch sound {
        case .sampled(let url): return url.path
        case .builtIn(let p): return "gm\(p)"
        }
    }
    var isSampled: Bool { if case .sampled = sound { return true } else { return false } }
    /// The same kind of sound from macOS, which is always there.
    var simple: Instrument { Instrument(name: name, group: group, sound: .builtIn(program), program: program) }
}

/// The sounds to choose from: one of each kind. Each plays a sampled instrument if this Mac has it, else the similar sound of macOS.
struct InstrumentLibrary {
    private(set) var groups: [(name: String, items: [Instrument])]
    var all: [Instrument] { groups.flatMap(\.items) }

    #if TOUR
    private static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SAMPLERS"] ?? standardFolder)
    #else
    private static let folder = URL(fileURLWithPath: standardFolder)
    #endif
    private static let standardFolder = "/Library/Application Support/Logic/Sampler Instruments"
    static let bank = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    // Tested: they load, sound on every key and are in tune.
    private static let chosen: [(String, [(String, String, UInt8)])] = [
        ("Keys", [
            ("Piano", "01 Acoustic Pianos/Yamaha Grand Piano", 0),
            ("Electric Piano", "04 Keyboards/Keyboard Collection/Flea Market Wurli", 4),
            ("Vibraphone", "04 Keyboards/Mallets/Vibraphone", 11),
        ]),
        ("Guitar and bass", [
            ("Acoustic Guitar", "08 Guitars/Steel String Acoustic", 25),
            ("Electric Guitar", "08 Guitars/Vintage Strat", 27),
            ("Bass Guitar", "02 Bass/02 Electric Bass/Fingerstyle Electric Bass", 33),
        ]),
        ("Orchestra", [
            ("Strings", "09 Orchestral/09 Strings/String Ensemble", 48),
            ("Flute", "09 Orchestral/01 Woodwinds/Flute Solo Legato", 73),
            ("Saxophone", "09 Orchestral/01 Woodwinds/Alto Sax", 65),
            ("Trumpets", "09 Orchestral/02 Brass/Trumpets Legato", 56),
        ]),
        ("Synths", [
            ("Synth Lead", "04 Keyboards/Producer Packs/Supreme Lead Synth", 81),
            ("Synth Pluck", "04 Keyboards/Producer Packs/I-95 Silicon Pluck", 98),
            ("Synth Pad", "04 Keyboards/Producer Packs/Velvetine Synth Pad", 89),
            ("Synth Bass", "04 Keyboards/Producer Packs/Shelburne Road State Bass", 38),
        ]),
    ]
    static let simplePiano = Instrument(name: "Piano", group: "Keys", sound: .builtIn(0), program: 0)
    static let simpleBass = Instrument(name: "Bass Guitar", group: "Guitar and bass", sound: .builtIn(33), program: 33)

    static func scan() -> InstrumentLibrary {
        InstrumentLibrary(groups: chosen.map { group, items in
            (name: group, items: items.map { name, path, program in
                let url = folder.appendingPathComponent(path + ".exs")
                let i = Instrument(name: name, group: group, sound: .sampled(url), program: program)
                return FileManager.default.fileExists(atPath: url.path) ? i : i.simple
            })
        })
    }

    /// From now on this sound is the simple one of macOS, because its own didn't load.
    mutating func simplify(_ i: Instrument) {
        for g in groups.indices { groups[g].items = groups[g].items.map { $0 == i ? i.simple : $0 } }
    }
}

/// CoreAudio ends the whole app when two samplers load a sound, start for the first time or stop at the same moment,
/// even in different engines. Everything that does so goes through here.
/// To avoid waiting for each other forever: never wait for a player's queue in here.
enum Samplers {
    private static let lock = NSRecursiveLock()
    static func alone<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try autoreleasepool { try work() }
    }
}

extension AVAudioUnitSampler {
    func load(_ instrument: Instrument) throws {
        try Samplers.alone {
            switch instrument.sound {
            case .sampled(let url): try loadInstrument(at: url)
            case .builtIn(let program): try loadSoundBankInstrument(at: InstrumentLibrary.bank, program: program, bankMSB: 0x79, bankLSB: 0)
            }
        }
    }
}

/// Sampled instruments differ a lot in loudness, and some sound an octave off or stay silent.
/// One short silent test note tells how to correct that.
struct Leveling: Codable {
    var gain: Float
    var transpose: Int

    /// Off only in the developer check.
    nonisolated(unsafe) static var remembers = true

    static func measure(_ instrument: Instrument) throws -> Leveling {
        // Up to version 1.3 the values under "leveling2." could be wrong by more than 10 dB.
        let key = "leveling3." + instrument.id
        if remembers, let d = UserDefaults.standard.data(forKey: key), let l = try? JSONDecoder().decode(Leveling.self, from: d) { return l }
        let (l, isSure) = try Samplers.alone { try listen(to: instrument) }
        if remembers, isSure, let d = try? JSONEncoder().encode(l) {
            UserDefaults.standard.set(d, forKey: key)
            UserDefaults.standard.removeObject(forKey: "leveling2." + instrument.id)
        }
        return l
    }

    /// Where sounds are measured, silently. There is one, kept as long as the app runs: CoreAudio sometimes
    /// crashed while a sampler was being taken down, about once in 90 rounds of quick changes.
    private final class Booth {
        let engine = AVAudioEngine(), sampler = AVAudioUnitSampler()
        init() throws {
            try engine.enableManualRenderingMode(.offline, format: Recording.format, maximumFrameCount: 4096)
            engine.attach(sampler)
            engine.connect(sampler, to: engine.mainMixerNode, format: Recording.format)
            try engine.start()
        }
    }
    /// Used only inside `Samplers.alone`.
    nonisolated(unsafe) private static var booth: Booth?

    /// Measured this way because the sampler reads long samples from the disk while it plays, and here it plays faster
    /// than real time: the first notes after loading have gaps. So it listens until two rounds agree. Some sounds
    /// (Vintage Strat) also have an attack that peaks up to 4 times higher at random; what follows is always the same.
    private static func listen(to instrument: Instrument) throws -> (Leveling, isSure: Bool) {
        let booth = try booth ?? Booth()
        Self.booth = booth
        let engine = booth.engine, sampler = booth.sampler
        // Lets go of the large samples and their open files.
        defer { try? sampler.load(InstrumentLibrary.simplePiano) }
        sampler.reset()
        try sampler.load(instrument)
        let buffer = AVAudioPCMBuffer(pcmFormat: Recording.format, frameCapacity: 4096)!
        func render() throws -> [Float] {
            guard try engine.renderOffline(4096, to: buffer) == .success else { return [] }
            return (0..<Int(buffer.frameLength)).map { 0.5 * (buffer.floatChannelData![0][$0] + buffer.floatChannelData![1][$0]) }
        }
        /// The loudest 93 ms after the attack, and the sound itself.
        func play(_ pitch: UInt8) throws -> (loudness: Float, sound: [Float]) {
            sampler.startNote(pitch, withVelocity: 90, onChannel: 0)
            defer { sampler.stopNote(pitch, onChannel: 0) }
            let blocks = try (0..<8).map { _ in try render() }
            return (blocks.dropFirst().map { ($0.reduce(0) { $0 + $1 * $1 } / Float(max(1, $0.count))).squareRoot() }.max()!, blocks.flatMap { $0 })
        }
        var before: [Float] = [], now: [Float] = [], sound: [Float] = [], isSure = false
        for round in 0..<10 where !isSure {
            if round > 0 {
                for _ in 0..<4 { _ = try render() }       // lets the last note fade
                usleep(20_000)                            // time for the disk
            }
            let low = try play(60), high = try play(67)
            sound = low.sound
            (before, now) = (now, [low.loudness, high.loudness])
            isSure = now.max()! > 0.0008 && !before.isEmpty && zip(before, now).allSatisfy { abs($0 - $1) <= 0.1 * max($0, $1) }
        }
        let loudest = now.max()!
        guard loudest > 0.0008 else { throw AppError("“\(instrument.name)” makes no sound outside its own app.") }
        var octave = 0
        if sound.count > 16000, let p = LivePitch(sampleRate: Recording.sampleRate).pitch(of: sound[8000..<16000]) {
            let off = (p - 60) / 12
            if abs(off - off.rounded()) < 0.08, abs(off) < 2.5 { octave = Int(off.rounded()) }
        }
        return (Leveling(gain: min(12, 0.097 / loudest), transpose: -12 * octave), isSure)
    }
}
