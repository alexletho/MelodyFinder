import AVFoundation
import MelodyCore
import SwiftUI

@main
struct Entry {
    static func main() {
        OpenFiles.allowMore()
        if CommandLine.arguments.contains("--check") { Check.run() } else { MelodyFinderApp.main() }
    }
}

/// Sampled sounds keep every sample file open (Yamaha Grand Piano has 346), but macOS lets apps opened
/// from Finder have only 256 files open unless they ask for more. A Terminal often allows far more, which hides this.
enum OpenFiles {
    static var limit: Int {
        var l = rlimit()
        return getrlimit(RLIMIT_NOFILE, &l) == 0 ? Int(clamping: l.rlim_cur) : -1
    }

    static func allowMore() {
        var l = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &l) == 0 else { return }
        let wanted = min(l.rlim_max, 10240)
        guard l.rlim_cur < wanted else { return }
        l.rlim_cur = wanted
        if setrlimit(RLIMIT_NOFILE, &l) != 0 { soundLog.error("couldn't raise the open file limit: errno \(errno)") }
    }
}

struct MelodyFinderApp: App {
    @StateObject private var studio = Studio()

    var body: some Scene {
        Window("Melody Finder", id: "main") {
            ContentView()
                .environmentObject(studio)
                .frame(minWidth: 940, minHeight: 620)
                .onOpenURL { studio.open($0) }
                .onAppear {
                    #if TOUR
                    let args = CommandLine.arguments
                    if Tour.folder != nil {
                        Task { await Tour.run(studio, args.firstIndex(of: "--open").map { URL(fileURLWithPath: args[$0 + 1]) }) }
                        return
                    }
                    #endif
                    // Developer shortcut: `--open <file>`.
                    let a = CommandLine.arguments
                    if let i = a.firstIndex(of: "--open"), i + 1 < a.count { studio.open(URL(fileURLWithPath: a[i + 1])) }
                }
        }
        .defaultSize(width: 1180, height: 760)
        .commands { MenuCommands(studio: studio) }
    }
}

/// Always enabled: SwiftUI left these items grey when their state changed later. The actions check for themselves.
struct MenuCommands: Commands {
    let studio: Studio
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Melody") { studio.startNew() }.keyboardShortcut("n")
            Button("Open…") { studio.chooseFile() }.keyboardShortcut("o")
            Button("Export MIDI…") { studio.exportMIDI() }.keyboardShortcut("e")
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { studio.undo() }.keyboardShortcut("z")
        }
    }
}

/// Developer check without a window: `MelodyFinder --check <file or YouTube link>`, `--check --reference <folder>`,
/// `--check --listen <auto, lead, voice, bass, both, all or solo> <file>`, `--check --playback <file>` (silent), `--check --playback [--only <case>] [--repeat <times>]` (silent, pauses in many ways), `--check --loading` (quick changes of sound) or `--check --instruments [part of a path]`.
enum Check {
    static func run() -> Never {
        let a = CommandLine.arguments
        Task.detached {
            do {
                if let i = a.firstIndex(of: "--reference") {
                    try reference(URL(fileURLWithPath: a[i + 1]))
                } else if a.last == "--playback" || a.contains("--only") || a.contains("--repeat") {
                    let times = a.firstIndex(of: "--repeat").flatMap { Int(a[$0 + 1]) } ?? 10
                    if try await !pauses(only: a.firstIndex(of: "--only").map { a[$0 + 1] }, repeats: times) { exit(1) }
                } else if a.contains("--loading") {
                    if try await !loading() { exit(1) }
                } else if a.contains("--instruments") {
                    instruments(named: a.last!.hasPrefix("--") ? nil : a.last!)
                } else {
                    // Times may follow: `--check song.wav 1:20-2:05`
                    let last = a.last!, times = YouTubeLink.section(in: last)
                    let alone = times != nil && YouTubeLink.videoID(in: last) == nil && !FileManager.default.fileExists(atPath: last)
                    let what = alone ? a[a.count - 2] : last
                    if a.contains("--playback") { try await playback(what, section: times) } else { try await melody(what, section: times) }
                }
                exit(0)
            } catch {
                print("FAILED:", error.localizedDescription)
                exit(1)
            }
        }
        dispatchMain()
    }

    static func melody(_ what: String, section: TimeSection?) async throws {
        var said = ""
        let r = YouTubeLink.videoID(in: what) != nil
            ? try await YouTube.recording(link: what, section: section) { _, s in if s != said { said = s; print(s) } }
            : try await Recording.load(URL(fileURLWithPath: what), section: section)
        let t = Date()
        let a = CommandLine.arguments
        let source = a.firstIndex(of: "--listen").flatMap { i in Source.allCases.first { "\($0)" == a[i + 1] } } ?? .auto
        let h = try Recognizer().hear(r, source: source) { _, _ in }
        let notes = h.notes(for: source)
        let key = KeyFinder.detect(notes: notes, accompaniment: h.everything.profile)
        let tempo = Rhythm.detect(map: h.everything, notes: notes)
        print(r.name, String(format: "%.1f s, took %.1f s", r.duration, Date().timeIntervalSince(t)), "heard as:", source == .auto ? "\(h.automatic!)" : "\(source)",
              "key:", key?.name ?? "-", "tempo:", tempo.bpm)
        for n in notes { print(String(format: "%.2f %.2f %d %@ %.2f", n.start, n.end, n.pitch, fullNoteName(n.pitch), n.confidence) + (n.isBass ? " bass" : "")) }
    }

    /// Kept until the end, as in the app: CoreAudio crashed when this player was thrown away after loading all the sounds.
    private static let player = Player()

    /// Without a name: the picked sounds. Loads each into the player too, which stays silent.
    static func instruments(named name: String?) {
        print("may open \(OpenFiles.limit) files")
        Leveling.remembers = false
        let library = InstrumentLibrary.scan()
        player.mute()
        let some = name.map { n in library.folders.flatMap(\.items).filter { $0.id.contains(n) && $0.hasItsSamples } }
        for i in some ?? library.picks.flatMap(\.items) {
            let t = Date()
            do {
                let l = try Leveling.measure(i)
                try player.load(i)
                let s = Date().timeIntervalSince(t), again = try Leveling.measure(i)
                let same = abs(again.gain / l.gain - 1) < 0.15 && again.transpose == l.transpose
                print(String(format: "%@: gain %.2f, transpose %d, %.2f s%@", i.name, l.gain, l.transpose, s, same ? "" : String(format: " FAILED: then gain %.2f, transpose %d", again.gain, again.transpose)))
            } catch { print(i.name, "FAILED:", soundProblem(error), error) }
        }
    }

    /// Chooses all the picked sounds at the same time, as if none had been used before.
    static func loading() async throws -> Bool {
        Leveling.remembers = false
        player.mute()
        let picks = InstrumentLibrary.scan().picks.flatMap(\.items)
        await withTaskGroup(of: Void.self) { group in
            for i in picks { group.addTask { try? player.load(i) } }
        }
        print("ok     loaded \(picks.count) sounds at the same time")

        // Quick choices, with playing started and stopped meanwhile. The last one counts, and most others are skipped.
        let (r, notes) = rhythm()
        player.set(recording: r, notes: notes)
        var good = true
        for round in 1...5 {
            let order = picks.shuffled(), numbers = order.map { _ in player.newChoice() }, t = Date()
            var loaded: [String] = []
            try await withThrowingTaskGroup(of: String?.self) { group in
                for (i, n) in zip(order, numbers).shuffled() { group.addTask { (try? player.load(i, for: n)) == true ? i.name : nil } }
                group.addTask { try player.play(); player.stopLikeADeviceChange(); player.pause(); return nil }
                for try await name in group { if let name { loaded.append(name) } }
            }
            let ok = loaded == [order.last!.name]
            good = good && ok
            print(ok ? "ok    " : "FAILED", "round \(round): wanted \(order.last!.name), loaded \(loaded), " + String(format: "%.2f s", Date().timeIntervalSince(t)))
        }
        // One after the other, each a little before the one before it is ready, as when clicking through the menu.
        var tasks: [Task<Bool, Never>] = []
        for i in picks {
            let n = player.newChoice()
            tasks.append(Task.detached { (try? player.load(i, for: n)) == true })
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        var done: [Bool] = []
        for t in tasks { done.append(await t.value) }
        print(done.last! ? "ok    " : "FAILED", "one every 60 ms: \(done.filter { $0 }.count) of \(done.count) loaded, the last one \(done.last!)")
        return good && done.last!
    }

    /// Plays both parts without being heard and measures how well they line up.
    static func playback(_ path: String, section: TimeSection?) async throws {
        func wait(_ s: Double) async throws { try await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let r = try await Recording.load(URL(fileURLWithPath: path), section: section)
        let h = try Recognizer().hear(r, source: .auto) { _, _ in }
        let notes = h.notes(for: .auto)
        let player = Player(), picks = InstrumentLibrary.scan().picks.flatMap(\.items)
        player.mute()
        try player.load(picks[0])
        player.set(recording: r, notes: notes)

        let later = notes.count > 5 ? notes[5].start : 0       // exactly where a note begins
        for (speed, start) in [(1.0, 0.0), (0.5, 0), (0.25, 0), (1, later), (0.5, later)] {
            player.seek(to: start)
            player.speed = speed
            let tape = player.tape()
            try player.play()
            try await wait(4.3)
            let details = player.details
            player.pause()
            let from = max(tape.original.start, tape.melody.start), n = min(tape.original.end, tape.melody.end) - from
            let a = tape.original.sound(from, n), b = tape.melody.sound(from, n)
            print("\(Int(speed * 100))% from \(start): \(details)")
            print(String(format: "  loudest: original %.3f, melody %.3f; melody comes %+.0f ms after the original", a.map(abs).max() ?? 0, b.map(abs).max() ?? 0, delay(a, b)))
        }

        player.speed = 1
        player.set(loop: 1.0...1.6)
        player.seek(to: 1.0)
        try player.play()
        var jumps = 0, last = 0.0, outside = 0.0
        for _ in 0..<300 {
            try await wait(0.01)
            let p = player.position
            if p < last - 0.2 { jumps += 1 }
            outside = max(outside, 1.0 - p, p - 1.6)
            last = p
        }
        print(String(format: "loop of 0.6 s for 3 s: jumped back %d times, at most %.0f ms outside", jumps, outside * 1000))
        player.set(loop: nil)

        for i in picks {
            let t = Date()
            try player.load(i)
            print(String(format: "  changed to %@ while playing in %.2f s, still playing: %@", i.name, Date().timeIntervalSince(t), player.isPlaying ? "yes" : "NO"))
        }
        for i in picks { DispatchQueue.global().async { try? player.load(i) } }
        try await wait(1)
        player.seek(to: r.duration - 0.5)
        try await wait(1.2)
        print("at the end: playing \(player.isPlaying), position \(player.position)")
    }

    /// A made-up recording with an uneven rhythm, so that it lines up in only one way, and its notes.
    private static func rhythm() -> (Recording, [Note]) {
        let rate = Recording.sampleRate
        var x = (0..<Int(20 * rate)).map { 0.01 * Float(sin(Double($0) * 2 * .pi * 220 / rate)) }     // never quite silent
        var notes: [Note] = [], t = 0.3
        while t < 19.5 {
            let i = notes.count, gap = [0.23, 0.41, 0.31, 0.19, 0.37, 0.29, 0.47][i * i % 7], pitch = 60 + i * 5 % 13
            let f = 440 * pow(2, Double(pitch - 69) / 12), first = Int((t + 0.010) * rate)
            for k in 0..<Int(0.15 * rate) {
                let s = Double(k) / rate
                x[first + k] += Float(0.5 * min(1, s / 0.003) * exp(-s * 25) * sin(2 * .pi * f * s))
            }
            notes.append(Note(id: i, pitch: pitch, start: t, end: t + gap - 0.03))
            t += gap
        }
        return (Recording(name: "rhythm", left: x, right: x), notes)
    }

    /// Kept until the end, like `player`.
    @MainActor private static var players: [Player] = []

    /// Pauses in many ways, `repeats` times each, and checks that the original comes back in time with the melody.
    static func pauses(only: String?, repeats: Int) async throws -> Bool {
        typealias Case = (name: String, speed: Double, seconds: Double, during: @Sendable (Player) async throws -> Void)
        @Sendable func wait(_ s: Double) async throws { try await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        var cases: [Case] = []
        func add(_ name: String, _ speed: Double, _ seconds: Double, _ during: @escaping @Sendable (Player) async throws -> Void) {
            if only == nil || name == only { cases.append((name, speed, seconds, during)) }
        }
        for (percent, speed) in [(100, 1.0), (50, 0.5), (25, 0.25)] {
            for w in [0.2, 1, 2.9, 3.1, 5, 10, 30] { add("wait \(w) s at \(percent)%", speed, w, { _ in try await wait(w) }) }
            // The engine rests 3 s after the last sound.
            add("just when it rests at \(percent)%", speed, 3, { _ in try await wait(.random(in: 2.98...3.04)) })
            add("speed to \(percent)%", percent == 100 ? 0.5 : 1, 1, { try await wait(0.5); $0.speed = speed; try await wait(0.5) })
            add("rest, speed to \(percent)%", percent == 100 ? 0.5 : 1, 4, { try await wait(3.5); $0.speed = speed; try await wait(0.5) })
        }
        add("rest, jump", 1, 4, { try await wait(3.5); $0.seek(to: 5); try await wait(0.5) })
        add("rest, loop", 1, 4, { try await wait(3.5); $0.set(loop: 4...9); try await wait(0.5) })
        add("rest, hear a note", 1, 4.3, { try await wait(4); $0.preview(64); try await wait(0.3) })
        add("rest, hear a note, play at once", 1, 4, { try await wait(4); $0.preview(64) })
        add("rest, hear a note, rest", 1, 9, { try await wait(4); $0.preview(64); try await wait(5) })
        add("stopped by a device change", 1, 2, { try await wait(1); $0.stopLikeADeviceChange(); try await wait(1) })
        add("rest, device change", 1, 6, { try await wait(4); $0.stopLikeADeviceChange(); try await wait(2) })
        add("device change, play at once", 1, 1, { try await wait(1); $0.stopLikeADeviceChange() })
        add("device change, hear a note", 1, 2, { try await wait(1); $0.stopLikeADeviceChange(); $0.preview(64); try await wait(1) })
        // These go on playing, and the sound is listened to from then on.
        add("device change while playing", 1, 3, { try $0.play(); try await wait(1); $0.stopLikeADeviceChange(); try await wait(1) })
        add("two device changes while playing", 1, 3, { try $0.play(); try await wait(1); $0.stopLikeADeviceChange(); $0.stopLikeADeviceChange(); try await wait(1) })
        add("device change while playing at 50%", 0.5, 3, { try $0.play(); try await wait(1); $0.stopLikeADeviceChange(); try await wait(1) })
        let (r, notes) = rhythm(), piano = InstrumentLibrary.scan().picks.flatMap(\.items)[0]

        /// Milliseconds until the original was heard (nil: never) and from it to the melody, and how loud the melody was.
        @Sendable func measure(_ c: Case, times: Int) async throws -> [(heard: Double?, lag: Double, melody: Float)] {
            let player = try await MainActor.run {
                let p = Player()
                players.append(p)
                p.mute()
                try p.load(piano)
                return p
            }
            player.set(recording: r, notes: notes)
            var out: [(Double?, Double, Float)] = []
            for _ in 0..<times {
                player.set(loop: nil)
                player.speed = c.speed
                player.seek(to: 2)
                try player.play()
                try await wait(1.2)
                player.pause()
                try await c.during(player)
                let tape = player.tape()
                try player.play()
                try await wait(player.speed < 0.5 ? 5 : 3.5)
                player.pause()
                let from = min(tape.original.start, tape.melody.start), n = max(tape.original.end, tape.melody.end) - from
                let a = tape.original.sound(from, n), b = tape.melody.sound(from, n)
                out.append((a.firstIndex { abs($0) > 0.003 }.map { Double($0) / 44.1 }, delay(a, b), b.map(abs).max() ?? 0))
            }
            return out
        }

        // Several at the same time, as nearly all of it is waiting. Long ones are shared between players.
        var parts: [(Int, Int)] = []
        for (i, c) in cases.enumerated() {
            let share = max(2, min(repeats, Int(60 / (c.seconds + 6))))
            for k in stride(from: 0, to: repeats, by: share) { parts.append((i, min(share, repeats - k))) }
        }
        var results = cases.map { _ in [(heard: Double?, lag: Double, melody: Float)]() }
        try await withThrowingTaskGroup(of: (Int, [(heard: Double?, lag: Double, melody: Float)]).self) { group in
            var next = 0
            func more() {
                guard next < parts.count else { return }
                let (i, times) = parts[next], c = cases[i]
                next += 1
                group.addTask { (i, try await measure(c, times: times)) }
            }
            for _ in 0..<28 { more() }
            for try await (i, x) in group { results[i] += x; more() }
        }
        var good = !cases.isEmpty
        for (c, x) in zip(cases, results) {
            let heard = x.compactMap(\.heard), lags = zip(x, x.map(\.heard)).filter { $1 != nil }.map(\.0.lag)
            // The melody of this check peaks at about 0.3. A sampler that lost its instrument plays a faint plain tone.
            let ok = heard.count == x.count && heard.allSatisfy { $0 < 600 } && lags.allSatisfy { abs($0) <= 30 } && x.allSatisfy { $0.melody > 0.15 }
            good = good && ok
            print(ok ? "ok    " : "FAILED", "\(c.name): original heard \(heard.count) of \(x.count) times,",
                  String(format: "after %.0f to %.0f ms; melody %+.0f to %+.0f ms after it, loudest %.2f", heard.min() ?? 0, heard.max() ?? 0,
                         lags.min() ?? 0, lags.max() ?? 0, x.map(\.melody).min() ?? 0))
        }
        return good
    }

    /// Milliseconds from the note starts in `a` to those in `b`: where their sudden rises in loudness match best.
    private static func delay(_ a: [Float], _ b: [Float]) -> Double {
        let hop = 88        // 2 ms
        func rises(_ x: [Float]) -> [Double] {
            let loud = stride(from: 0, to: x.count - 4 * hop, by: hop).map { i in
                log10(Double(x[i..<(i + 4 * hop)].reduce(0) { $0 + $1 * $1 }) + 0.05)
            }
            return loud.indices.map { $0 < 5 ? 0 : max(0, loud[$0] - loud[$0 - 5]) }
        }
        let x = rises(a), y = rises(b)
        let best = (-120...120).max { l, m in match(x, y, l) < match(x, y, m) } ?? 0
        return Double(best * hop) / 44.1
    }
    private static func match(_ x: [Double], _ y: [Double], _ lag: Int) -> Double {
        x.indices.reduce(0) { y.indices.contains($1 + lag) ? $0 + x[$1] * y[$1 + lag] : $0 }
    }

    /// Compares the networks with known results (raw 32-bit floats).
    static func reference(_ dir: URL) throws {
        func f(_ n: String) throws -> [Float] { try Data(contentsOf: dir.appendingPathComponent(n)).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
        func worst(_ a: [Float], _ b: [Float]) -> Float { a.count == b.count ? zip(a, b).map { abs($0 - $1) }.max() ?? 0 : .infinity }
        let r = try Recognizer()
        let p = try r.pitch(try f("window"))
        print("largest difference: contour", worst(p.contour, try f("contour")), "note", worst(p.note, try f("note")), "onset", worst(p.onset, try f("onset")))
        for _ in 0..<2 {
            let t = Date()
            let s = try SourceSeparator(network: r.separate).separate(left: try f("left"), right: try f("right"))
            print(String(format: "separated %.1f s in %.1f s,", Double(s.left.count) / Recording.sampleRate, Date().timeIntervalSince(t)), "voice share", s.voiceShare)
            print("  voice", worst(s.voice, try f("voice")), "rest left", worst(s.left, try f("restleft")), "rest right", worst(s.right, try f("restright")), "loudest voice", s.voice.max() ?? 0)
        }
    }
}
