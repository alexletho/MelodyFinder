import MelodyCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var studio: Studio
    @State private var dropping = false

    var body: some View {
        Group {
            switch studio.stage {
            case .empty: StartView()
            case .recording: RecordingView()
            case .working: WorkingView()
            case .ready: MelodyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay { if dropping { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3).padding(6) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first(where: \.isFileURL), studio.stage != .recording else { return false }
            studio.open(u)
            return true
        } isTargeted: { dropping = $0 }
        .alert("Something went wrong", isPresented: .init(get: { studio.problem != nil }, set: { if !$0 { studio.problem = nil } })) {
            Button("OK") {}
        } message: { Text(studio.problem ?? "") }
        .navigationTitle(studio.stage == .ready ? studio.recording?.name ?? "Melody Finder" : "Melody Finder")
    }
}

struct StartView: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let current = studio.recording {
                Button { studio.goBack() } label: { Label("Back to “\(current.name)”", systemImage: "chevron.left").lineLimit(1) }
                    .keyboardShortcut(.cancelAction)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Which melody do you want to play?").font(.largeTitle.weight(.semibold))
                Text("Give me a piece of music and I'll write down its melody, note by note.").font(.title3).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("YouTube link").font(.headline)
                HStack {
                    TextField("https://www.youtube.com/watch?v=…", text: $studio.link)
                        .textFieldStyle(.roundedBorder).controlSize(.large).onSubmit(go)
                    Button("Find Melody", action: go).controlSize(.large).buttonStyle(.borderedProminent).disabled(studio.link.isEmpty)
                }
                HStack(spacing: 8) {
                    Text("From")
                    TextField("0:00", text: $studio.linkFrom).frame(width: 74).onSubmit(go).accessibilityLabel("Start time in the video")
                    Text("to")
                    TextField("end", text: $studio.linkTo).frame(width: 74).onSubmit(go).accessibilityLabel("End time in the video")
                    Text("Or paste them with the link: … 1:20-2:05").foregroundStyle(.secondary).padding(.leading, 6)
                }
                .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 12) {
                Button { studio.chooseFile() } label: { Label("Choose a File…", systemImage: "folder").frame(maxWidth: .infinity) }
                Button { studio.startRecording() } label: { Label("Hum or Play into the Microphone", systemImage: "mic").frame(maxWidth: .infinity) }
            }
            .controlSize(.large)
            Text("You can also drop an audio or video file anywhere in this window.").foregroundStyle(.secondary)
        }
        .frame(maxWidth: 560)
        .padding(40)
        .onChange(of: studio.link) { old, new in
            // Fill in the times that came with the link, but leave typed ones alone when it has none.
            let times = YouTubeLink.section(in: new)
            guard times != YouTubeLink.section(in: old) else { return }
            studio.linkFrom = times.map { clock($0.start) } ?? ""
            studio.linkTo = times?.end.map { clock($0) } ?? ""
        }
    }

    private func go() { if !studio.link.isEmpty { studio.openYouTube(studio.link, from: studio.linkFrom, to: studio.linkTo) } }
}

struct WorkingView: View {
    @EnvironmentObject var studio: Studio
    var body: some View {
        VStack(spacing: 16) {
            Text(studio.status).font(.title3)
            ProgressView(value: studio.progress).frame(width: 320)
            Button("Cancel") { studio.cancel() }.keyboardShortcut(.cancelAction)
        }
    }
}

struct RecordingView: View {
    @EnvironmentObject var studio: Studio
    var body: some View {
        VStack(spacing: 18) {
            Text(studio.livePitch.map { fullNoteName(Int($0.rounded())) } ?? "–")
                .font(.system(size: 120, weight: .semibold, design: .rounded)).monospacedDigit().frame(height: 140)
            Text(tuning).foregroundStyle(.secondary)
            Capsule().fill(.quaternary).frame(width: 320, height: 6)
                .overlay(alignment: .leading) { Capsule().fill(Color.accentColor).frame(width: 320 * studio.liveLevel) }
            Text(clock(studio.liveSeconds)).monospacedDigit()
            HStack {
                Button("Cancel") { studio.cancelRecording() }.keyboardShortcut(.cancelAction)
                Button("Done") { studio.finishRecording() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
    }

    private var tuning: String {
        guard let p = studio.livePitch else { return "Hum, sing, whistle or play one note at a time" }
        let cents = Int(((p - p.rounded()) * 100).rounded())
        return abs(cents) < 12 ? "In tune" : cents > 0 ? "\(cents)% of a semitone too high" : "\(-cents)% of a semitone too low"
    }
}

struct MelodyView: View {
    @EnvironmentObject var studio: Studio
    @AppStorage("showGuitar") private var guitar = false
    @AppStorage("showBars") private var bars = true
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            SourceBar().padding(.horizontal, 16).padding(.top, 10)
            ScaleBar().padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if let hint = studio.hint {
                HStack {
                    Text(hint)
                    Spacer()
                    Button("OK") { studio.hint = nil }
                }
                .padding(.horizontal, 16).padding(.vertical, 8).background(Color.accentColor.opacity(0.12))
            }
            if studio.editing { EditBar().padding(.horizontal, 16).padding(.vertical, 8).background(Color.accentColor.opacity(0.10)); Divider() }
            PianoRoll(part: studio.part).frame(maxHeight: .infinity)
            Divider()
            HStack {
                Toggle("Guitar neck", isOn: $guitar).toggleStyle(.checkbox).fixedSize()
                NowPlaying()
                Spacer()
                Toggle("Bars", isOn: $bars).toggleStyle(.checkbox).fixedSize().help("Count in bars and beats: 5.2 is the second beat of bar 5. Off shows the time.")
                Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
                ZoomSlider(part: studio.part)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            if guitar { Fretboard().frame(height: 104).padding(.horizontal, 16).padding(.bottom, 8) }
            Divider()
            Transport().padding(.horizontal, 16).padding(.vertical, 10)
        }
        .focusable().focusEffectDisabled().focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.space) { studio.togglePlay(); return .handled }
        .onKeyPress(.leftArrow) { studio.selectNext(-1); return .handled }
        .onKeyPress(.rightArrow) { studio.selectNext(1); return .handled }
        .onKeyPress(.upArrow) { nudge(1) }
        .onKeyPress("m") { mute() }
        .onKeyPress(.downArrow) { nudge(-1) }
        // The Mac's delete key sends 7F, which `.delete` doesn't match.
        .onKeyPress(keys: ["\u{7F}", .delete, .deleteForward]) { _ in remove() }
        .onKeyPress(.escape) { stopEditing() }
        .onCommand(#selector(NSResponder.selectAll(_:))) { studio.selectAll() }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { studio.startNew() } label: { Label("New Melody", systemImage: "plus").labelStyle(.titleAndIcon) }
                    .help("Find the melody of another song, video or recording (Command-N)")
            }
            ToolbarItemGroup {
                Toggle(isOn: $studio.editing) { Label("Edit Notes", systemImage: "pencil").labelStyle(.titleAndIcon) }
                    .help("Move, add, copy, stretch or delete notes, and line them up with the beat")
                Menu {
                    if let name = studio.musicAppName { Button("Open in \(name)") { studio.openInMusicApp() } }
                    Button("Save MIDI File…") { studio.exportMIDI() }
                    Button("Copy Note Names") { studio.copyNotes() }
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .disabled(studio.notes.isEmpty)
            }
        }
    }

    private func nudge(_ by: Int) -> KeyPress.Result {
        guard !studio.selection.isEmpty else { return .ignored }
        studio.move(studio.selection, by: by)
        return .handled
    }
    private func mute() -> KeyPress.Result {
        guard !studio.selection.isEmpty else { return .ignored }
        studio.toggleMuteOfSelection()
        return .handled
    }
    private func remove() -> KeyPress.Result {
        guard !studio.selection.isEmpty else { return .ignored }
        studio.delete(studio.selection)
        return .handled
    }
    private func stopEditing() -> KeyPress.Result {
        guard studio.editing else { return .ignored }
        studio.editing = false
        return .handled
    }
}

struct ZoomSlider: View {
    @EnvironmentObject var studio: Studio
    @ObservedObject var part: Studio.Part
    var body: some View {
        // Each step to the right zooms by the same factor.
        Slider(value: Binding { log(part.zoom) } set: { studio.zoom(to: exp($0)) }, in: log(Studio.zooms.lowerBound)...log(Studio.zooms.upperBound))
            .frame(width: 130).accessibilityLabel("Zoom").help("Zoom. You can also pinch on the trackpad, or scroll with Option held down.")
    }
}

/// What can be done with the picked notes in edit mode.
struct EditBar: View {
    @EnvironmentObject var studio: Studio
    var body: some View {
        HStack(spacing: 10) {
            Text("Grid").foregroundStyle(.secondary).fixedSize()
            Picker("Grid", selection: $studio.grid) {
                Text("1/4").tag(1.0)
                Text("1/8").tag(0.5)
                Text("1/16").tag(0.25)
                Text("Off").tag(0.0)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().help("Where dragged notes snap to")
            Button(studio.selection.isEmpty ? "Quantize All" : "Quantize") { studio.quantize() }.disabled(studio.grid == 0)
                .help("Moves the picked notes to the grid, or all notes when none is picked")
            Button("Delete") { studio.delete(studio.selection) }.disabled(studio.selection.isEmpty)
            Button("Undo") { studio.undo() }.disabled(!studio.canUndo)
            Text(studio.selection.count > 1 ? "\(studio.selection.count) notes picked" : "Drag a note to move it. Drag over an empty place to pick several.")
                .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Button("Done") { studio.editing = false }
        }
    }
}

/// Which part of the music to write down.
struct SourceBar: View {
    @EnvironmentObject var studio: Studio
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Listen for").foregroundStyle(.secondary).fixedSize()
                Picker("Listen for", selection: $studio.source) { ForEach(Source.allCases) { Text($0.rawValue).tag($0).help($0.help) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
                Text("\(studio.tempo.bpm.formatted(.number.precision(.fractionLength(0...1)))) BPM").fontWeight(.semibold).monospacedDigit().fixedSize()
                    .help("The tempo of this recording. If it's half or twice as fast as it should be, change it under Recognition.")
            }
            explained.font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private var explained: Text {
        guard studio.source == .both, studio.hasBass else { return Text(explanation) }
        return Text("Melody").foregroundStyle(Color.accentColor).bold() + Text(" and ") + Text("bass").foregroundStyle(bassColor).bold()
            + Text(" together, each with its own sound. Orange notes are outside the scale.")
    }

    private var explanation: String {
        guard studio.source == .auto, let a = studio.automatic else { return studio.source.help + "." }
        return switch a {
        case .voice: "Following the singer. Choose something else only if you want another part."
        case .bass: "Following the bass, which has the clearest melody here. Choose something else only if you want another part."
        case .solo: "This sounds like one voice or instrument, so I took it as it is."
        default: "Following the melody. Choose something else only if you want another part."
        }
    }
}

/// Key, scale and how strictly to follow it.
struct ScaleBar: View {
    @EnvironmentObject var studio: Studio
    @State private var showMore = false

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Text("Key").foregroundStyle(.secondary).fixedSize()
                Picker("Key", selection: $studio.key.tonic) {
                    ForEach(0..<12, id: \.self) { Text(noteName($0, flats: Key(tonic: $0, scale: studio.key.scale).usesFlats)).tag($0) }
                }
                .labelsHidden().frame(width: 66)
                Picker("Scale", selection: $studio.key.scale) { ForEach(ScaleKind.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().frame(width: 190)
            }
            Picker("Notes", selection: $studio.fit) { ForEach(ScaleFit.allCases) { Text($0.rawValue).tag($0) } }
                .frame(width: 220).help("Compare the notes with the scale, and move the ones that don't belong")
            if outside > 0 { Text("\(outside) outside the scale").foregroundStyle(.orange).lineLimit(1) }
            Spacer()
            Button { showMore.toggle() } label: { Label("Recognition", systemImage: "slider.horizontal.3") }
                .popover(isPresented: $showMore, arrowEdge: .bottom) { RecognitionSettings().environmentObject(studio) }
        }
    }

    private var outside: Int { studio.notes.filter { !studio.key.contains($0.pitch) }.count }
}

struct RecognitionSettings: View {
    @EnvironmentObject var studio: Studio
    @State private var quietNotes = 0.5

    var body: some View {
        Form {
            LabeledContent("Notes from") {
                HStack {
                    pitches("Lowest note", $studio.lowest)
                    Text("to").foregroundStyle(.secondary)
                    pitches("Highest note", $studio.highest)
                    Button("All") { studio.setRange(whole) }
                }
            }
            Toggle("Join repeats into one long note", isOn: $studio.joinRepeats).disabled(studio.source == .all)
                .help("For dance music and echoes, where a held note seems to start again on every beat")
            LabeledContent("Quiet notes") {
                HStack {
                    Text("Skip").foregroundStyle(.secondary)
                    Slider(value: $quietNotes, in: 0.1...0.9) { editing in if !editing { studio.sensitivity = quietNotes } }.frame(width: 130)
                    Text("Include").foregroundStyle(.secondary)
                }
            }
            LabeledContent("Tempo") {
                HStack {
                    TextField("", value: $studio.tempo.bpm, format: .number.precision(.fractionLength(0...2)))
                        .labelsHidden().frame(width: 56).onSubmit { studio.tempo.bpm = min(300, max(30, studio.tempo.bpm)) }
                    Text("BPM").foregroundStyle(.secondary)
                    Button("Half") { studio.tempo.bpm = max(30, studio.tempo.bpm / 2) }
                    Button("Double") { studio.tempo.bpm = min(300, studio.tempo.bpm * 2) }
                }
            }
            LabeledContent("Bar 1") {
                Button("Starts at the Playhead") { studio.startBarOne(at: studio.player.position) }
                    .help("The app hears the beat, but not which beat is the first of a bar. You can also right-click the ruler where bar 1 starts.")
            }
            Toggle("Line notes up with the beat", isOn: $studio.tidyRhythm).disabled(studio.editing)
                .help(studio.editing ? "While editing, use Quantize" : "Moves all notes to the nearest sixteenth")
            Text("Changing any of the first three finds the notes again and drops your corrections.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18).frame(width: 420)
        .onAppear { quietNotes = studio.sensitivity }
    }

    private let whole = MelodyTracker.Options.wholeRange

    private func pitches(_ name: String, _ value: Binding<Int>) -> some View {
        Picker(name, selection: value) {
            ForEach(whole.reversed(), id: \.self) { Text(fullNoteName($0, flats: studio.key.usesFlats)).tag($0) }
        }
        .labelsHidden().frame(width: 72)
    }
}

struct NowPlaying: View {
    @EnvironmentObject var studio: Studio
    var body: some View {
        TimelineView(.animation(paused: !studio.playing)) { _ in
            if let n = focus {
                HStack(spacing: 8) {
                    Text(fullNoteName(n.pitch, flats: studio.key.usesFlats)).font(.title2.weight(.semibold)).monospacedDigit()
                    Text(detail(n)).foregroundStyle(.secondary)
                }
            } else {
                Text(studio.editing ? "Command-click adds a note, Option-drag copies it. Drag the end of a note to stretch it."
                     : "Click a note to hear it, right-click to mute it. Up and down arrows correct it.").foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 8)
    }

    private var focus: Note? {
        studio.playing ? studio.note(at: studio.player.position) : studio.shownNotes.first { $0.id == studio.selected }
    }

    private func detail(_ n: Note) -> String {
        var s = Rhythm.lengthName(beats: n.duration / studio.tempo.beat)
        if let d = studio.key.degree(of: n.pitch) { s += ", note \(d) of the scale" } else { s += ", outside the scale" }
        if studio.muted.contains(n.id) { s += ", muted" }
        if n.pitch != n.heardPitch { s += ", heard as \(fullNoteName(n.heardPitch, flats: studio.key.usesFlats))" }
        return s
    }
}

struct Transport: View {
    @EnvironmentObject var studio: Studio
    var body: some View {
        // A small window has no room for everything while a part is repeated.
        ViewThatFits(in: .horizontal) {
            row(narrow: false)
            row(narrow: true)
        }
    }

    private func row(narrow: Bool) -> some View {
        HStack(spacing: narrow ? 12 : 18) {
            Button { studio.seek(to: studio.loop?.lowerBound ?? 0) } label: { Image(systemName: "backward.end.fill") }
                .help("Back to the start").accessibilityLabel("Back to the start")
            Button { studio.togglePlay() } label: { Image(systemName: studio.playing ? "pause.fill" : "play.fill").frame(width: 26, height: 20) }
                .buttonStyle(.borderedProminent).controlSize(.large).help("Play or pause (Space)").accessibilityLabel(studio.playing ? "Pause" : "Play")
            TimelineView(.animation(minimumInterval: 0.1, paused: !studio.playing)) { _ in
                Text("\(clock(studio.offset + studio.player.position)) / \(clock(studio.offset + studio.duration))").monospacedDigit().foregroundStyle(.secondary)
            }
            .frame(width: studio.offset + studio.duration < 3600 ? 92 : 124)
            if narrow { speed.labelsHidden().frame(width: 78).help("Speed") } else { speed.frame(width: 125) }
            if studio.loop != nil { Button("Stop Repeating") { studio.loop = nil }.fixedSize() }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Text("Original").foregroundStyle(.secondary).fixedSize()
                Slider(value: $studio.balance, in: 0...1).frame(width: narrow ? 80 : 130).accessibilityLabel("Balance between original and melody")
                Text("Melody").foregroundStyle(.secondary).fixedSize()
            }
            if studio.hasBass {
                VStack(spacing: 4) {
                    InstrumentMenu(width: narrow ? 170 : 200)
                    InstrumentMenu(isBass: true, width: narrow ? 170 : 200)
                }
                .controlSize(.small)
            } else { InstrumentMenu(width: narrow ? 170 : 200) }
        }
    }

    private var speed: some View {
        Picker("Speed", selection: $studio.speed) {
            ForEach([0.25, 0.5, 0.75, 1.0], id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
        }
    }
}

struct InstrumentMenu: View {
    @EnvironmentObject var studio: Studio
    var isBass = false
    var width: CGFloat = 200
    private var sound: Studio.Sound { isBass ? studio.bassSound : studio.melodySound }

    var body: some View {
        HStack {
            Menu {
                ForEach(studio.library.picks, id: \.group) { g in
                    Section(g.group) { ForEach(g.items) { item($0) } }
                }
                if !studio.library.folders.isEmpty {
                    Menu("All Sampled Instruments") {
                        ForEach(studio.library.folders, id: \.name) { f in Menu(f.name) { ForEach(f.items) { item($0) } } }
                    }
                }
            } label: {
                Label(sound.instrument.name, systemImage: isBass ? "guitars" : "pianokeys")
            }
            .frame(width: width)
            .help(isBass ? "The sound of the bass" : "The sound of the melody")
            .overlay(alignment: .trailing) { if sound.loading { ProgressView().controlSize(.small).padding(.trailing, 24) } }
            if let note = sound.note {
                Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth: 110, alignment: .leading).help(note)
            }
        }
    }

    private func item(_ i: Instrument) -> some View {
        Button { studio.choose(i, bass: isBass) } label: {
            if i == sound.instrument { Label(i.name, systemImage: "checkmark") } else { Text(i.name) }
        }
    }
}
