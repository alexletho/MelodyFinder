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
    /// Large sound libraries are often downloaded only in part.
    var hasItsSamples: Bool {
        guard case .sampled(let url) = sound, let data = try? Data(contentsOf: url) else { return true }
        return SamplerFile(data).isComplete()
    }
}

/// The sounds on this Mac: hand-picked sampled ones, all other sampled ones that play, and Apple's basic set.
struct InstrumentLibrary {
    var picks: [(group: String, items: [Instrument])]
    var folders: [(name: String, items: [Instrument])]
    var all: [Instrument] { picks.flatMap(\.items) + folders.flatMap(\.items) }

    #if TOUR
    static let samplerFolder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SAMPLERS"] ?? standardFolder)
    #else
    static let samplerFolder = URL(fileURLWithPath: standardFolder)
    #endif
    private static let standardFolder = "/Library/Application Support/Logic/Sampler Instruments"
    static let bank = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    static let basic: [Instrument] = [
        ("Basic piano", 0), ("Basic electric piano", 4), ("Basic nylon guitar", 24), ("Basic steel guitar", 25), ("Basic electric guitar", 27),
        ("Basic bass", 33), ("Basic violin", 40), ("Basic strings", 48), ("Basic flute", 73), ("Basic synth lead", 81), ("Basic synth pad", 89),
    ].map { Instrument(name: $0.0, group: "Built into macOS", sound: .builtIn($0.1), program: $0.1) }

    // Tested: Apple's sampler can't load the first group (errors -10868 and -10851) and plays nothing for the second,
    // or nothing above C4 for Mini Marimba. Their samples are fine.
    private static let unplayable: Set<String> = [
        "01 Acoustic Pianos/Steinway Grand Piano 2", "01 Acoustic Pianos/Steinway Piano 2",
        "04 Keyboards/Keyboard Collection/Muted Clank Keys", "04 Keyboards/Keyboard Collection/Pop Producer Keys",
        "04 Keyboards/Mallets/Toy Glockenspiel", "04 Keyboards/Music Box", "04 Keyboards/Toy Piano",
        "04 Keyboards/Producer Packs/Small Amped Acoustic Piano", "04 Keyboards/Producer Packs/Sweet Overdrive Kalimba",
        "Chinese Traditional/Guzheng", "Japanese Traditional/Koto",

        "04 Keyboards/Keyboard Collection/Rusty Piano", "04 Keyboards/Keyboard Collection/Taped Marimba", "04 Keyboards/Mallets/Mini Marimba",
        "Studio Horns/Section Instruments/Studio Horns - 3 piece - RnB Section",
        "Studio Horns/Section Instruments/Studio Horns - 6 piece - Soul Section",
        "Studio Horns/Section Instruments/Studio Horns - 7 piece - Jazz Section",
        "Studio Strings/Section Instruments/Disco Strings", "Studio Strings/Section Instruments/Singer Songwriter",
        "Studio Strings/Section Instruments/Small Section", "Studio Strings/Section Instruments/String Ensemble",
    ]

    /// The same without some sounds, and without groups that are empty then.
    func without(_ hidden: Set<String>) -> InstrumentLibrary {
        var l = self
        for i in l.picks.indices { l.picks[i].items.removeAll { hidden.contains($0.id) } }
        for i in l.folders.indices { l.folders[i].items.removeAll { hidden.contains($0.id) } }
        l.picks.removeAll(where: \.items.isEmpty)
        l.folders.removeAll(where: \.items.isEmpty)
        return l
    }

    // Tested: they load, sound on every key and are in tune.
    private static let chosen: [(String, [(String, String, UInt8)])] = [
        ("Piano and keys", [
            ("Yamaha Grand Piano", "01 Acoustic Pianos/Yamaha Grand Piano", 0),
            ("Classical Piano", "01 Acoustic Pianos/Classical Piano", 0),
            ("Grand Piano", "01 Acoustic Pianos/Grand Piano", 0),
            ("Wurlitzer", "04 Keyboards/Keyboard Collection/Flea Market Wurli", 4),
        ]),
        ("Guitar and bass", [
            ("Classical Guitar", "08 Guitars/Classical Acoustic Guitar", 24),
            ("Steel String Guitar", "08 Guitars/Steel String Acoustic", 25),
            ("Vintage Strat", "08 Guitars/Vintage Strat", 27),
            ("Warm Electric Guitar", "08 Guitars/Warm Electric", 26),
            ("Fingerstyle Bass", "02 Bass/02 Electric Bass/Fingerstyle Electric Bass", 33),
        ]),
        ("Orchestra", [
            ("String Ensemble", "09 Orchestral/09 Strings/String Ensemble", 48),
            ("Flute", "09 Orchestral/01 Woodwinds/Flute Solo Legato", 73),
            ("Alto Sax", "09 Orchestral/01 Woodwinds/Alto Sax", 65),
            ("Trumpets", "09 Orchestral/02 Brass/Trumpets Legato", 56),
        ]),
        ("Synths", [
            ("Mythic Sky Lead", "04 Keyboards/Producer Packs/Mythic Sky Synth Lead", 81),
            ("Velvetine Pad", "04 Keyboards/Producer Packs/Velvetine Synth Pad", 89),
        ]),
    ]

    static func scan() -> InstrumentLibrary {
        let fm = FileManager.default
        var picks: [(String, [Instrument])] = chosen.compactMap { group, items in
            let found = items.compactMap { name, path, program -> Instrument? in
                let url = samplerFolder.appendingPathComponent(path + ".exs")
                return fm.fileExists(atPath: url.path) ? Instrument(name: name, group: group, sound: .sampled(url), program: program) : nil
            }
            return found.isEmpty ? nil : (group, found)
        }
        picks.append(("Built into macOS", basic))

        let skipped = ["drum", "texture", "z_internal", "other"]
        var folders: [(String, [Instrument])] = []
        let top = (try? fm.contentsOfDirectory(at: samplerFolder, includingPropertiesForKeys: nil)) ?? []
        for folder in top.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let raw = folder.lastPathComponent
            guard !skipped.contains(where: { raw.lowercased().contains($0) }) else { continue }
            let name = String(raw.drop { $0.isNumber || $0 == " " })
            var items: [Instrument] = []
            if let e = fm.enumerator(at: folder, includingPropertiesForKeys: nil) {
                for case let url as URL in e where url.pathExtension.lowercased() == "exs" {
                    guard !unplayable.contains(String(url.deletingPathExtension().path.dropFirst(samplerFolder.path.count + 1))) else { continue }
                    items.append(Instrument(name: url.deletingPathExtension().lastPathComponent, group: name, sound: .sampled(url),
                                            program: program(for: name)))
                }
            }
            if !items.isEmpty { folders.append((name, items.sorted { $0.name < $1.name })) }
        }
        return InstrumentLibrary(picks: picks.map { (group: $0.0, items: $0.1) }, folders: folders.map { (name: $0.0, items: $0.1) })
    }

    private static func program(for folder: String) -> UInt8 {
        let f = folder.lowercased()
        if f.contains("bass") { return 33 }
        if f.contains("guitar") { return 25 }
        if f.contains("string") || f.contains("orchestr") { return 48 }
        if f.contains("horn") { return 61 }
        return 0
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
            case .sampled(let url):
                do { try loadInstrument(at: url) } catch let error as NSError where error.code == -43 {
                    guard let data = (try? Data(contentsOf: url)).flatMap({ SamplerFile($0).withWholeNames }) else { throw error }
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".exs")
                    defer { try? FileManager.default.removeItem(at: copy) }
                    try data.write(to: copy)
                    try loadInstrument(at: copy)
                }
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
        defer { try? sampler.load(InstrumentLibrary.basic[0]) }
        sampler.reset()
        try sampler.load(instrument)
        let buffer = AVAudioPCMBuffer(pcmFormat: Recording.format, frameCapacity: 4096)!
        var atRealSpeed = false
        func render() throws -> [Float] {
            if atRealSpeed { usleep(92_000) }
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
            // Some compressed samples (Faulty Memory) arrive too late for anything to be heard, unless it plays at real speed.
            if round == 3, now.max()! <= 0.0008 { atRealSpeed = true }
            if round == 6, atRealSpeed { break }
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
