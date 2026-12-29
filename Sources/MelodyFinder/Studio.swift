import AppKit
import MelodyCore
import SwiftUI
import UniformTypeIdentifiers

/// The state of the window: one recording, its melody and how it is being played.
@MainActor
final class Studio: ObservableObject {
    enum Stage: Equatable { case empty, recording, working, ready }

    @Published var stage = Stage.empty
    @Published var progress = 0.0
    @Published var status = ""
    @Published var problem: String?
    @Published var hint: String?

    @Published private(set) var recording: Recording?
    @Published private(set) var notes: [Note] = []
    /// The picked notes. In edit mode there can be several.
    @Published var selection: Set<Int> = []
    var selected: Int? {
        get { selection.count == 1 ? selection.first : nil }
        set { selection = newValue.map { [$0] } ?? [] }
    }
    /// Notes can be dragged, and several picked at once.
    @Published var editing = false { didSet { if editing != oldValue { startOrStopEditing() } } }
    /// The step for dragging and Quantize, in beats: 0.25 is a sixteenth. 0 is no grid.
    @Published var grid = 0.25
    /// How long an added note is, in beats: as long as the last one that was added or stretched.
    private var newLength = 0.5
    @Published var key = Key(tonic: 0, scale: .major) { didSet { if key != oldValue, !quiet { refit() } } }
    @Published var fit = ScaleFit.gentle { didSet { if fit != oldValue, !quiet { refit() } } }
    @Published var tempo = Tempo(bpm: 100) { didSet { if tempo != oldValue, !quiet, tidyRhythm { pushNotes() } } }
    @Published var tidyRhythm = false { didSet { pushNotes() } }
    @Published var source = Source.auto { didSet { if source != oldValue, !quiet { listenAgain() } } }
    @Published var sensitivity = 0.5 { didSet { if sensitivity != oldValue, !quiet { findNotes(keepKey: true) } } }
    /// Only notes between these two can be part of the melody. This singles out one line of a busy song.
    @Published var lowest = MelodyTracker.Options.wholeRange.lowerBound {
        didSet { if lowest != oldValue, !quiet { quietly { highest = max(highest, lowest) }; findNotes(keepKey: true) } }
    }
    @Published var highest = MelodyTracker.Options.wholeRange.upperBound {
        didSet { if highest != oldValue, !quiet { quietly { lowest = min(lowest, highest) }; findNotes(keepKey: true) } }
    }
    @Published var joinRepeats = false { didSet { if joinRepeats != oldValue, !quiet { findNotes(keepKey: true) } } }

    @Published private(set) var playing = false
    @Published var speed = 1.0 { didSet { player.speed = speed } }
    @Published var balance = 0.5 { didSet { player.set(balance: balance) } }
    @Published var loop: ClosedRange<Double>? { didSet { player.set(loop: loop) } }
    /// The sound of one line.
    struct Sound {
        var instrument: Instrument
        var loading = false
        /// Shown by the instrument menu when another sound had to stand in.
        var note: String?
        fileprivate var working: Instrument?        // the last one that loaded
        fileprivate var turn = 0
    }
    @Published private(set) var melodySound = Sound(instrument: InstrumentLibrary.basic[0])
    @Published private(set) var bassSound = Sound(instrument: InstrumentLibrary.basic.first { $0.program == 33 }!)
    var instrument: Instrument { melodySound.instrument }
    var loadingInstrument: Bool { melodySound.loading || bassSound.loading }
    /// The sounds in the menus: those that can play on this Mac.
    @Published private(set) var library = InstrumentLibrary.scan().without(Failed.sounds)
    /// Sounds that didn't load when they were chosen. Forgotten with the next version, which may load them.
    private enum Failed {
        static let key = "failedSounds " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
        static var sounds: Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
        static func add(_ i: Instrument) { UserDefaults.standard.set(sounds.union([i.id]).sorted(), forKey: key) }
    }

    /// The part of the melody in view. Kept here because the melody screen is made anew after the start screen.
    /// On its own, so that zooming and scrolling redraw the notes and not the whole window.
    final class Part: ObservableObject {
        @Published var zoom = 90.0      // points for each second
        @Published var scroll = 0.0     // seconds at the left edge
    }
    let part = Part()
    var zoom: Double { get { part.zoom } set { if newValue != part.zoom { part.zoom = newValue } } }
    var scroll: Double { get { part.scroll } set { if newValue != part.scroll { part.scroll = newValue } } }
    /// How much time the melody shows: from a whole song to single sixteenths.
    static let zooms = 4.0...800.0
    /// Width of the part with the notes, in points.
    var rollWidth = 800.0

    /// Zooms while one moment stays where it is: `time`, or the playhead, or the middle when the playhead is out of view.
    func zoom(to new: Double, around time: Double? = nil) {
        let new = min(Self.zooms.upperBound, max(Self.zooms.lowerBound, new)), span = rollWidth / zoom, now = player.position
        let fixed = time ?? ((scroll...scroll + span).contains(now) ? now : scroll + span / 2)
        scroll = max(0, min(fixed - (fixed - scroll) * zoom / new, max(0, duration - rollWidth / new + 1)))
        zoom = new
    }

    @Published var livePitch: Double?
    @Published var liveLevel = 0.0
    @Published var liveSeconds = 0.0

    let player = Player()
    private let microphone = Microphone()
    /// What was typed for YouTube. Kept until it worked, so a mistake in a time needs no new pasting.
    @Published var link = ""
    @Published var linkFrom = ""
    @Published var linkTo = ""
    private var recognizer: Recognizer?
    private var heard: Heard?
    /// What the shown melody was listened for; `source` goes back to it when listening again is cancelled.
    private var heardSource = Source.auto
    private var askingForMicrophone = false
    private var work: Task<Void, Never>?
    private var watcher: Timer?
    private var quiet = false
    /// Notes with the user's corrections, before fitting to the scale. Undo keeps old versions.
    private var edited: Set<Int> = []
    /// Notes that stay visible but aren't played or exported.
    @Published private(set) var muted: Set<Int> = []
    private typealias Version = (notes: [Note], edited: Set<Int>, muted: Set<Int>)
    private var history: [Version] = []
    /// Corrected notes of the other choices under "Listen for", so that looking at another one doesn't lose them.
    private var corrected: [Source: (now: Version, history: [Version])] = [:]

    init() {
        // Not "instrument": version 1.1 also saved the stand-in there when a sound failed.
        let saved = UserDefaults.standard.string(forKey: "chosenInstrument")
        let pianos = library.picks.flatMap(\.items).filter { $0.isSampled && $0.program == 0 }
        use(([library.all.first { $0.id == saved }].compactMap { $0 } + pianos).filter(\.hasItsSamples) + [InstrumentLibrary.basic[0]], bass: false, picked: false)
        let all = library.all
        Task {
            let incomplete = await Task.detached(priority: .utility) { Set(all.filter { !$0.hasItsSamples }.map(\.id)) }.value
            if !incomplete.isEmpty { library = library.without(incomplete) }
        }
        player.set(balance: balance)
    }

    /// What is played and exported.
    var soundingNotes: [Note] { (muted.isEmpty ? shownNotes : shownNotes.filter { !muted.contains($0.id) }).releasingKeys() }
    var shownNotes: [Note] { tidyRhythm ? Rhythm.tidy(notes, tempo: tempo, chords: source == .all) : notes }
    /// Where the recording begins in the video it was taken from.
    var offset: Double { recording?.offset ?? 0 }
    var canUndo: Bool { !history.isEmpty }
    var duration: Double { max(recording?.duration ?? 0, notes.map(\.end).max() ?? 0) }

    var hasBass: Bool { notes.contains(where: \.isBass) }

    /// The melody goes before the bass.
    func note(at t: Double) -> Note? { let n = notes(at: t); return n.last { !$0.isBass } ?? n.last }
    func notes(at t: Double) -> [Note] { soundingNotes.filter { $0.start <= t && t < $0.end } }
    /// What "Automatic" chose.
    private(set) var automatic: Source?

    // MARK: getting music in

    func open(_ url: URL) {
        begin("Opening the file") { _ in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try await Recording.load(url)
        }
    }

    /// Shows the start screen. The current melody stays until another one is found.
    func startNew() {
        guard stage == .ready else { return }
        stopPlaying()
        stage = .empty
    }

    func goBack() { if stage == .empty, recording != nil { stage = .ready } }

    func chooseFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio, .movie]
        p.message = "Choose a song, a recording or a video"
        if p.runModal() == .OK, let url = p.url { open(url) }
    }

    /// `from` and `to` are times in the video, such as 1:20. Empty means from the beginning, or to the end.
    func openYouTube(_ link: String, from: String, to: String) {
        guard YouTubeLink.videoID(in: link) != nil else {
            problem = "That doesn't look like a link to a YouTube video. Copy the address of the video and paste it here."
            return
        }
        func time(_ s: String) -> Double? { YouTubeLink.seconds(s) }
        let from = from.trimmingCharacters(in: .whitespaces), to = to.trimmingCharacters(in: .whitespaces)
        for t in [from, to] where !t.isEmpty && time(t) == nil {
            problem = "I can't read “\(t)” as a time. Write it like 1:20."
            return
        }
        let start = time(from) ?? 0, end = time(to)
        if let end, end < start + 1 {
            problem = "The end time has to be later than the start time."
            return
        }
        let section = start == 0 && end == nil ? nil : TimeSection(start: start, end: end)
        begin("Getting the sound from YouTube") { report in try await YouTube.recording(link: link, section: section, status: report) }
    }

    func startRecording() {
        guard !askingForMicrophone else { return }
        askingForMicrophone = true
        stopPlaying()
        work?.cancel()
        Task { [self] in
            defer { askingForMicrophone = false }
            guard await Microphone.allowed() else {
                problem = "Melody Finder may not use the microphone yet. Turn it on in System Settings > Privacy & Security > Microphone, then open the app again."
                return
            }
            guard stage == .empty || stage == .ready else { return }     // something else was opened meanwhile
            microphone.onChange = { [weak self] p, level, s in
                guard let self, self.stage == .recording else { return }
                self.livePitch = p
                self.liveLevel = level
                self.liveSeconds = s
                if s >= Recording.longest { self.finishRecording() }
            }
            do {
                try microphone.start()
                liveSeconds = 0
                livePitch = nil
                stage = .recording
            } catch { fail(error) }
        }
    }

    func finishRecording() {
        guard stage == .recording else { return }
        let r = microphone.stop()
        guard r.duration > 0.5, r.left.contains(where: { abs($0) > 0.001 }) else {
            stage = recording == nil ? .empty : .ready
            problem = "I heard nothing. Check the microphone in System Settings > Sound > Input."
            return
        }
        // One person humming or playing: no need to look for a voice in a mix.
        begin("Listening", source: .solo) { _ in r }
    }

    #if TOUR
    /// For the widest play bar: times of a long video, and a sound that didn't load.
    func pretend(offset: Double, note: String?) { recording?.offset = offset; melodySound.note = note }
    /// What "Copy Note Names" would copy; the real one would overwrite the user's clipboard.
    func copyNotesForTour() -> String { noteNames }
    /// Already listened for, so that choosing it takes no work.
    func knows(_ s: Source) -> Bool { heard?.has(s) ?? false }
    /// What `finishRecording` does with a recording, without the microphone.
    func pretendRecorded(_ r: Recording) { begin("Listening", source: .solo) { _ in r } }
    #endif

    func cancelRecording() {
        _ = microphone.stop()
        stage = recording == nil ? .empty : .ready
    }

    func cancel() {
        work?.cancel()
        quietly { source = heardSource }
        stage = recording == nil ? .empty : .ready
    }

    private func begin(_ text: String, source: Source = .auto,
                       _ get: @escaping (@escaping (Double, String) -> Void) async throws -> Recording) {
        stopPlaying()
        work?.cancel()
        stage = .working
        progress = 0
        status = text
        problem = nil
        let report = reporter()
        work = Task {
            do {
                let r = try await get(report)
                try Task.checkCancellation()
                try await listen(to: r, source: source)
                (link, linkFrom, linkTo) = ("", "", "")
                if r.wasShortened { hint = "This is a long one, so I took 12 minutes of it." }
            } catch { if !Task.isCancelled, !(error is CancellationError) { fail(error) } }
        }
    }

    private func reporter() -> (Double, String) -> Void {
        { [weak self] p, text in
            DispatchQueue.main.async {
                guard let self, self.stage == .working else { return }
                self.progress = p
                self.status = text
            }
        }
    }

    private func listenAgain() {
        guard let recording else { return }
        corrected[heardSource] = canUndo ? (now: (notes: notes, edited: edited, muted: muted), history: history) : nil
        if let heard, heard.has(source) {
            // Already listened for, so it changes at once and goes on playing.
            heardSource = source
            showNotes()
            hint = notes.isEmpty ? nothing : nil
            return
        }
        stopPlaying()
        work?.cancel()
        stage = .working
        progress = 0
        status = "Listening to the notes"
        work = Task {
            do { try await listen(to: recording, source: source, again: true) } catch { if !Task.isCancelled, !(error is CancellationError) { fail(error) } }
        }
    }

    private func listen(to r: Recording, source: Source, again: Bool = false) async throws {
        let known = recognizer, before = again ? heard : nil, report = reporter()
        let job = Task.detached(priority: .userInitiated) { () throws -> (Recognizer, Heard) in
            let rec = try known ?? Recognizer()
            return (rec, try rec.hear(r, source: source, known: before, progress: report))
        }
        let (rec, result) = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
        try Task.checkCancellation()
        recognizer = rec
        // Only now is the old recording replaced: cancelling before this point leaves it as it was.
        recording = r
        heard = result
        automatic = result.automatic
        heardSource = source
        quietly { self.source = source }
        if !again {
            editing = false
            newLength = 0.5
            (zoom, scroll) = (90, 0)
            let whole = MelodyTracker.Options.wholeRange
            quietly { (lowest, highest, joinRepeats) = (whole.lowerBound, whole.upperBound, false) }
        }
        if again { showNotes() } else { findNotes(keepKey: false) }
        stage = .ready
        if !again { loop = nil }
        hint = notes.isEmpty ? nothing : nil
    }

    private let nothing = "I found no clear notes here. Try another choice above, or a wider range or more quiet notes under Recognition."

    func startBarOne(at time: Double) { tempo.startBarOne(at: min(duration, max(0, time))) }

    func setRange(_ r: ClosedRange<Int>) {
        guard r != lowest...highest else { return }
        quietly { (lowest, highest) = (r.lowerBound, r.upperBound) }
        findNotes(keepKey: true)
    }

    /// The notes for `source`, with the corrections made to them before.
    private func showNotes() {
        let known = corrected
        findNotes(keepKey: true)
        corrected = known
        guard let c = known[source] else { return }
        (notes, edited, muted) = c.now
        history = c.history
        refit()
    }

    private func findNotes(keepKey: Bool) {
        guard let heard else { return }
        corrected = [:]
        var o = MelodyTracker.Options()
        o.sensitivity = sensitivity
        o.lowestPitch = lowest
        o.highestPitch = highest
        let found = heard.notes(o, for: source, joinRepeats: joinRepeats)
        history = []
        (edited, muted) = ([], [])
        selected = nil
        if !keepKey {
            quietly {
                key = KeyFinder.detect(notes: found, accompaniment: heard.everything.profile) ?? key
                tempo = Rhythm.detect(map: heard.everything, notes: found)
            }
        }
        notes = key.fit(found, mode: fit)
        if hasBass, bassSound.working == nil, !bassSound.loading {
            // Loaded when it's first needed.
            let saved = UserDefaults.standard.string(forKey: "chosenBass"), basses = library.picks.flatMap(\.items).filter { $0.program == 33 }
            use(([library.all.first { $0.id == saved }].compactMap { $0 } + basses).filter(\.hasItsSamples) + [InstrumentLibrary.basic[0]], bass: true, picked: false)
        }
        // With the same recording it goes on playing, so that the changes can be compared by ear.
        if keepKey { pushNotes(); return }
        player.set(recording: recording, notes: soundingNotes)
        player.set(loop: loop)
    }

    private func quietly(_ change: () -> Void) { quiet = true; change(); quiet = false }

    private func fail(_ error: Error) {
        problem = error.localizedDescription
        quietly { source = heardSource }
        stage = recording == nil ? .empty : .ready
    }

    // MARK: scale and corrections

    private func refit() {
        // Notes the user corrected stay as they are.
        let fitted = key.fit(notes, mode: fit)
        notes = zip(notes, fitted).map { edited.contains($0.id) ? $0 : $1 }
        pushNotes()
    }

    private func pushNotes() { player.set(notes: soundingNotes) }

    private func remember() {
        history.append((notes, edited, muted))
        if history.count > 100 { history.removeFirst() }
    }

    private func startOrStopEditing() {
        if !editing, selection.count > 1 { selection = [] }
        guard editing, tidyRhythm else { return }
        // What is dragged has to be what is shown, so the notes are lined up for good now. Undo brings the old ones back.
        remember()
        notes = shownNotes
        tidyRhythm = false
    }

    func move(_ id: Int, by semitones: Int) { move([id], by: semitones) }

    /// Moves notes up or down and in time. Nothing leaves the keyboard or the recording.
    func move(_ ids: Set<Int>, by semitones: Int, seconds: Double = 0) {
        let some = notes.filter { ids.contains($0.id) }
        guard let first = some.map(\.start).min(), let last = some.map(\.end).max(), semitones != 0 || abs(seconds) > 1e-6,
              some.allSatisfy({ (21...108).contains($0.pitch + semitones) }) else { return }
        let seconds = max(-first, min(max(0, duration - last), seconds))
        remember()
        for i in notes.indices where ids.contains(notes[i].id) {
            notes[i].pitch += semitones
            notes[i].start += seconds
            notes[i].end += seconds
        }
        if semitones != 0 { edited.formUnion(ids) }
        if seconds != 0 { notes.sort { ($0.start, $0.pitch) < ($1.start, $1.pitch) } }
        pushNotes()
        if semitones != 0, let n = notes.first(where: { ids.contains($0.id) }) { player.preview(n.pitch, bass: n.isBass) }
    }

    func delete(_ id: Int) { delete([id]) }
    func delete(_ ids: Set<Int>) {
        guard notes.contains(where: { ids.contains($0.id) }) else { return }
        remember()
        notes.removeAll { ids.contains($0.id) }
        selection = []
        pushNotes()
    }

    /// A new number that no note has, not even a deleted one that was muted.
    private var newID: Int { max(notes.map(\.id).max() ?? -1, muted.max() ?? -1, edited.max() ?? -1) + 1 }

    /// A note for this place, not added yet. It belongs to the line that is nearer.
    func newNote(_ pitch: Int, at time: Double) -> Note? {
        let start = max(0, tempo.snapped(time, grid: grid, .down)), end = min(duration, start + max(grid, newLength) * tempo.beat)
        guard (21...108).contains(pitch), end - start > 0.03 else { return nil }
        func away(_ isBass: Bool) -> Int {
            let line = notes.filter { $0.isBass == isBass }, near = line.filter { $0.start < time + 4 && $0.end > time - 4 }
            return (near.isEmpty ? line : near).map { abs($0.pitch - pitch) }.min() ?? 100
        }
        var n = Note(id: newID, pitch: pitch, start: start, end: end)
        n.isBass = hasBass && away(true) < away(false)
        return n
    }

    func add(_ n: Note) {
        remember()
        notes.append(n)
        notes.sort { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        edited.insert(n.id)         // the user chose this pitch
        selection = [n.id]
        newLength = n.duration / tempo.beat
        pushNotes()
    }

    /// Puts copies of notes at another place. The copies are picked then.
    func copy(_ ids: Set<Int>, by semitones: Int, seconds: Double) {
        let some = notes.filter { ids.contains($0.id) }
        guard !some.isEmpty, semitones != 0 || abs(seconds) > 1e-6 else { return }
        remember()
        var new: Set<Int> = []
        for n in some {
            var c = n
            c.id = newID
            c.pitch += semitones
            c.start += seconds
            c.end += seconds
            notes.append(c)
            edited.insert(c.id)
            if muted.contains(n.id) { muted.insert(c.id) }
            new.insert(c.id)
        }
        notes.sort { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        selection = new
        pushNotes()
    }

    /// Moves the starts or the ends of notes.
    func stretch(_ ids: Set<Int>, start: Double, end: Double) {
        let new = notes.stretching(ids, start: start, end: end, duration: duration)
        guard new != notes else { return }
        remember()
        notes = new
        if ids.count == 1, let n = notes.first(where: { ids.contains($0.id) }) { newLength = n.duration / tempo.beat }
        pushNotes()
    }

    /// Moves the picked notes to the grid, or all of them when none is picked.
    func quantize() {
        guard grid > 0 else { return }
        let new = Rhythm.quantize(notes, only: selection.isEmpty ? Set(notes.map(\.id)) : selection, tempo: tempo, grid: grid)
        guard new != notes else { return }
        remember()
        notes = new
        selection.formIntersection(notes.map(\.id))
        pushNotes()
    }

    func selectAll() { if editing { selection = Set(notes.map(\.id)) } }

    /// Mutes a note, or brings it back.
    func toggleMute(_ n: Note) {
        let mute = !muted.contains(n.id)
        setMuted(mute, n.id)
        selected = n.id
    }

    /// The same for all picked notes. Brings them back when they were all muted.
    func toggleMuteOfSelection() {
        let mute = !selection.isSubset(of: muted)
        var first = true
        for n in notes where selection.contains(n.id) && muted.contains(n.id) != mute {
            setMuted(mute, n.id, first: first)
            first = false
        }
    }

    /// `first` is false for the further notes of one drag, which are undone together.
    func setMuted(_ mute: Bool, _ id: Int, first: Bool = true) {
        guard muted.contains(id) != mute, notes.contains(where: { $0.id == id }) else { return }
        if first { remember() }
        if mute { muted.insert(id) } else { muted.remove(id) }
        pushNotes()
    }

    func undo() {
        guard stage == .ready, let (n, e, m) = history.popLast() else { return }
        notes = n
        (edited, muted) = (e, m)
        selection.formIntersection(n.map(\.id))
        pushNotes()
    }

    func selectNext(_ step: Int) {
        guard !notes.isEmpty else { return }
        let picked = notes.indices.filter { selection.contains(notes[$0].id) }
        let i = (step > 0 ? picked.last : picked.first) ?? (step > 0 ? -1 : notes.count)
        select(notes[max(0, min(notes.count - 1, i + step))])
    }

    func select(_ n: Note) {
        selected = n.id
        if !playing { seek(to: n.start); player.preview(n.pitch, bass: n.isBass) }
    }

    // MARK: playing

    func togglePlay() {
        if player.isPlaying { stopPlaying(); return }
        guard stage == .ready else { return }
        do { try player.play() } catch { problem = "The sound didn't start: \(error.localizedDescription)"; return }
        playing = true
        watcher = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playing, !self.player.isPlaying else { return }
                self.stopPlaying()
            }
        }
    }

    /// Moves the playhead, and redraws it when nothing is playing.
    func seek(to t: Double) {
        player.seek(to: t)
        objectWillChange.send()
    }

    func stopPlaying() {
        player.pause()
        playing = false
        watcher?.invalidate()
        watcher = nil
    }

    /// The user picked a sound.
    func choose(_ i: Instrument, bass: Bool = false) {
        use([i] + [bass ? bassSound.working : melodySound.working, InstrumentLibrary.basic[0]].compactMap { $0 }, bass: bass, picked: true)
    }

    /// Loads the first of these sounds that works.
    private func use(_ wanted: [Instrument], bass: Bool, picked: Bool) {
        let sound: ReferenceWritableKeyPath<Studio, Sound> = bass ? \.bassSound : \.melodySound
        var seen = Set<String>()
        let candidates = wanted.filter { seen.insert($0.id).inserted }
        let first = candidates[0]
        let player = player, turn = player.newChoice(bass: bass)
        self[keyPath: sound] = Sound(instrument: first, loading: true, working: self[keyPath: sound].working, turn: turn)
        Task {
            var failure: Error?
            for i in candidates {
                let result = await Task.detached(priority: .userInitiated) { () -> Error? in
                    do { try player.load(i, for: turn, bass: bass); return nil } catch { return error }
                }.value
                if let result {
                    soundLog.error("\(i.id, privacy: .public) didn't load, may open \(OpenFiles.limit) files: \(String(describing: result), privacy: .public)")
                    // Too many open files (-42) says nothing about the sound.
                    if i.isSampled, (result as NSError).code != -42 { Failed.add(i); library = library.without([i.id]) }
                }
                guard turn == self[keyPath: sound].turn else { return }        // another one was chosen meanwhile
                if let result { failure = failure ?? result; continue }
                self[keyPath: sound].working = i
                self[keyPath: sound].instrument = i
                self[keyPath: sound].loading = false
                if let failure {
                    if picked { problem = "“\(first.name)” didn't load, so I kept \(i.name). \(soundProblem(failure))" }
                    else { self[keyPath: sound].note = "\(first.name) didn't load" }
                } else if picked {
                    // Only the user's own choice is remembered, never a stand-in.
                    UserDefaults.standard.set(i.id, forKey: bass ? "chosenBass" : "chosenInstrument")
                }
                return
            }
            self[keyPath: sound].loading = false
            self[keyPath: sound].note = "No sound could be loaded"
            if picked, let failure { problem = "“\(first.name)” didn't load, and neither did the basic piano. \(soundProblem(failure))" }
        }
    }

    // MARK: getting the melody out

    var midi: Data { MIDIFile.data(notes: soundingNotes, tempo: tempo, key: key, name: recording?.name ?? "Melody", program: instrument.program, bassProgram: bassSound.instrument.program) }

    private var fileName: String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let n = (recording?.name ?? "Melody").components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String((n.isEmpty ? "Melody" : n).prefix(80)) + ".mid"
    }

    func exportMIDI() {
        guard stage == .ready, !notes.isEmpty else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.midi]
        p.nameFieldStringValue = fileName
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try midi.write(to: url) } catch { problem = error.localizedDescription }
    }

    /// The app that opens the melody, if it's installed.
    private var musicApp: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.logic10") }
    var musicAppName: String? {
        musicApp.map { Bundle(url: $0)?.infoDictionary?["CFBundleName"] as? String ?? $0.deletingPathExtension().lastPathComponent }
    }

    func openInMusicApp() {
        guard let app = musicApp else { return }
        do {
            let dir = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("Melody Finder")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let stem = String(fileName.dropLast(4))
            var url = dir.appendingPathComponent(fileName), n = 2
            while FileManager.default.fileExists(atPath: url.path) { url = dir.appendingPathComponent("\(stem) \(n).mid"); n += 1 }
            try midi.write(to: url)
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } catch { problem = error.localizedDescription }
    }

    private var noteNames: String {
        func names(_ n: [Note]) -> String {
            n.map { "\(fullNoteName($0.pitch, flats: key.usesFlats)) (\(Rhythm.lengthName(beats: $0.duration / tempo.beat)))" }.joined(separator: "  ")
        }
        let all = soundingNotes
        let text = hasBass ? "Melody: " + names(all.filter { !$0.isBass }) + "\nBass: " + names(all.filter(\.isBass)) : names(all)
        let head = "\(recording?.name ?? "Melody") · \(key.name) · \(Int(tempo.bpm.rounded())) BPM\n"
        return head + text
    }

    func copyNotes() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(noteNames, forType: .string)
    }
}
