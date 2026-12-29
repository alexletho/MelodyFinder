#if TOUR
import AppKit
import MelodyCore
import SwiftUI

/// Developer test of the window, only in builds made with `-Xswiftc -DTOUR`: sends clicks and keys to the app's own
/// window, without sound, and prints what they did. For pictures it prints `SHOT name window-id` and waits for that file.
@MainActor
enum Tour {
    static var folder: URL? {
        let a = CommandLine.arguments
        return a.firstIndex(of: "--tour").map { URL(fileURLWithPath: a[$0 + 1]) }
    }

    static func say(_ s: String) { print(s); fflush(stdout) }
    static func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    static func shot(_ name: String, _ w: NSWindow) async {
        if ProcessInfo.processInfo.environment["QUICK"] != nil { return }
        await wait(0.5)
        say("SHOT \(name) \(w.windowNumber)")
        let file = folder!.appendingPathComponent(name + ".png")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: file.path) { await wait(0.05) }
        await wait(0.2)
    }

    static func key(_ w: NSWindow, _ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) async {
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                     context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            if flags.contains(.command) {
                NSApp.postEvent(e, atStart: false)
            } else { w.sendEvent(e) }
        }
        await wait(0.25)
    }

    /// Points from the top left of the content.
    static func mouse(_ w: NSWindow, _ points: [CGPoint]) async {
        let h = w.contentView!.bounds.height
        func send(_ t: NSEvent.EventType, _ p: CGPoint) {
            w.sendEvent(NSEvent.mouseEvent(with: t, location: CGPoint(x: p.x, y: h - p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        send(.leftMouseDown, points[0])
        for p in points.dropFirst() { await wait(0.03); send(.leftMouseDragged, p) }
        await wait(0.03)
        send(.leftMouseUp, points.last!)
        await wait(0.3)
    }

    nonisolated final class FakeScroll: NSEvent {
        private let w: NSWindow, number: Int, at: CGPoint, dx: CGFloat, flags: NSEvent.ModifierFlags, pinch: CGFloat?
        /// With `pinch` it is two fingers moving apart instead.
        @MainActor init(_ w: NSWindow, _ at: CGPoint, _ dx: CGFloat, _ flags: NSEvent.ModifierFlags = [], pinch: CGFloat? = nil) {
            self.w = w; number = w.windowNumber; self.at = at; self.dx = dx; self.flags = flags; self.pinch = pinch; super.init()
        }
        required init?(coder: NSCoder) { nil }
        override var type: NSEvent.EventType { pinch == nil ? .scrollWheel : .magnify }
        override var modifierFlags: NSEvent.ModifierFlags { flags }
        override var magnification: CGFloat { pinch ?? 0 }
        override var window: NSWindow? { w }
        override var windowNumber: Int { number }
        override var locationInWindow: NSPoint { at }
        override var scrollingDeltaX: CGFloat { dx }
        override var scrollingDeltaY: CGFloat { 0 }
        override var hasPreciseScrollingDeltas: Bool { true }
    }

    /// Longest time the main thread was too busy to answer, in milliseconds.
    @MainActor final class Pulse {
        private var last = ProcessInfo.processInfo.systemUptime, worst = 0.0, timer: Timer?
        init() {
            let t = Timer(timeInterval: 0.005, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.beat() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        private func beat() { let n = ProcessInfo.processInfo.systemUptime; worst = max(worst, n - last); last = n }
        func take() -> Int { beat(); defer { worst = 0 }; return Int(worst * 1000) }
    }

    /// `--tour <folder> --open <file> --mixed`: progress, cancelling, "Listen for", "Quiet notes" and playback with a mixed song.
    static func mixed(_ studio: Studio, _ file: URL, _ w: NSWindow, _ tag: String) async {
        let pulse = Pulse(), apart = "Taking the song apart"
        func follow(_ what: String) async {
            let t = Date()
            var seen: [String] = [], last = 0.0, back = 0
            _ = pulse.take()
            while studio.stage == .working {
                if studio.status != seen.last?.components(separatedBy: " @").first { seen.append("\(studio.status) @\(Int(studio.progress * 100))%") }
                if studio.progress < last - 0.001 { back += 1 }
                last = studio.progress
                await wait(0.01)
            }
            say(String(format: "%@: %.1f s, ", what, Date().timeIntervalSince(t)) + seen.joined(separator: " > ")
                + "; went back \(back)x, longest freeze \(pulse.take()) ms; \(studio.stage), \(studio.notes.count) notes, automatic \(studio.automatic?.rawValue ?? "none"), listen for \(studio.source.rawValue), problem \(studio.problem ?? "none")")
        }
        func untilApart() async { for _ in 0..<3000 where studio.stage == .working && studio.status != apart { await wait(0.005) }; await wait(0.15) }

        studio.open(file); await follow("open")
        let old = studio.notes, name = studio.recording?.name
        studio.open(file); await untilApart()
        say("cancelling during: \(studio.status) \(Int(studio.progress * 100))%")
        await shot("\(tag)-apart", w)
        studio.cancel(); _ = pulse.take(); await wait(1.5)
        say("cancelled: \(studio.stage), same melody \(studio.notes == old && studio.recording?.name == name), problem \(studio.problem ?? "none"), freeze \(pulse.take()) ms")
        studio.open(file); await untilApart(); studio.cancel(); studio.open(file); await follow("cancel and open again at once")
        say("same melody \(studio.notes == old)")

        for s in [Source.solo, .voice, .lead] { studio.source = s; await follow("listen for \(s.rawValue)") }
        let lead = studio.notes
        studio.source = .voice; await untilApart(); studio.cancel(); await wait(0.5)
        say("cancelled a change: listen for \(studio.source.rawValue), same melody \(studio.notes == lead)")
        studio.source = .auto; await follow("back to automatic")

        for v in [0.1, 0.9, 0.5] {
            _ = pulse.take(); let t = Date()
            studio.sensitivity = v
            let ms = Int(Date().timeIntervalSince(t) * 1000); await wait(0.3)
            say("quiet notes \(v): \(studio.notes.count) notes in \(ms) ms, freeze \(pulse.take()) ms")
        }

        // The popover only opens in a window that is in front, so that part has to be asked for.
        if CommandLine.arguments.contains("--front") { await popover(studio, w, tag) } else { say("popover skipped (needs --front); --range draws it") }

        studio.seek(to: 0); studio.togglePlay(); _ = pulse.take()
        let p = studio.player.position; await wait(1.5)
        say(String(format: "playing %@, moved %.2f s in 1.5 s, freeze %d ms", studio.playing ? "yes" : "NO", studio.player.position - p, pulse.take()))
        studio.togglePlay(); say("stopped: \(!studio.playing)")
        say("never took the focus: \(!NSApp.isActive)")
    }

    private static func popover(_ studio: Studio, _ w: NSWindow, _ tag: String) async {
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); await wait(0.5)
        let size = w.contentView!.bounds.size, top = size.height - w.contentLayoutRect.height
        let already = Set(NSApp.windows.map(\.windowNumber))
        await mouse(w, [CGPoint(x: size.width - 70, y: top + 22)]); await wait(0.5)
        func slider(_ v: NSView) -> NSSlider? { (v as? NSSlider) ?? v.subviews.lazy.compactMap(slider).first }
        if let pop = NSApp.windows.first(where: { $0.isVisible && !already.contains($0.windowNumber) }), let c = pop.contentView {
            await shot("\(tag)-popover", pop)
            if let s = slider(c) {
                let r = s.convert(s.bounds, to: nil), before = studio.sensitivity
                for (t, x) in [(NSEvent.EventType.leftMouseDown, 0.5), (.leftMouseDragged, 0.7), (.leftMouseDragged, 0.9), (.leftMouseUp, 0.9)] {
                    NSApp.postEvent(NSEvent.mouseEvent(with: t, location: CGPoint(x: r.minX + r.width * x, y: r.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: pop.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
                }
                await wait(0.8)
                say("dragged the slider: \(before) -> \(studio.sensitivity), \(studio.notes.count) notes")
            } else { say("no slider found in the popover") }
            pop.close()
        } else { say("popover didn't open") }
    }

    /// `--tour <folder> --open <file> --sounds`: the sound chosen at launch, then every picked sound chosen by the user.
    /// Works while the app is hidden: the window draws its own pictures. Ends with a normal quit.
    static func sounds(_ studio: Studio, _ file: URL) async {
        func picture(_ name: String) async {
            await wait(0.5)
            for (n, w) in NSApp.windows.enumerated() {
                guard let v = w.contentView, v.bounds.width > 100, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: folder!.appendingPathComponent("\(name)-\(n).png"))
            }
        }
        func loaded() async { for _ in 0..<1000 where studio.loadingInstrument { await wait(0.01) } }
        func state(_ what: String) {
            say("\(what): \(studio.instrument.name), note \(studio.melodySound.note ?? "none"), problem \(studio.problem ?? "none"), saved \(UserDefaults.standard.string(forKey: "chosenInstrument") ?? "none")")
        }
        await loaded()
        state("may open \(OpenFiles.limit) files, at launch")
        studio.open(file)
        while studio.stage == .working { await wait(0.1) }
        await picture("launch")
        for i in studio.library.picks.flatMap(\.items) {
            studio.choose(i); await loaded()
            state("chose \(i.name)")
            if studio.problem != nil { await picture("problem"); studio.problem = nil; await wait(0.5) }
        }
        for i in studio.library.picks.flatMap(\.items) { studio.choose(i) }
        await loaded()
        state("after quick changes")
    }

    /// `--tour <folder> --open <file> --menus [name of a sound that can't load]`: only sounds that play are offered.
    /// The environment variable SAMPLERS replaces the folder of sampled instruments.
    static func menus(_ studio: Studio, _ file: URL, broken: String?) async {
        // Closing a message would quit the hidden app, as in `times`.
        let stay: @convention(block) (AnyObject, AnyObject) -> Bool = { _, _ in false }
        class_replaceMethod(type(of: NSApp.delegate!), #selector(NSApplicationDelegate.applicationShouldTerminateAfterLastWindowClosed(_:)), imp_implementationWithBlock(stay), "B@:@")
        func check(_ what: String, _ ok: Bool, _ saw: String) { say("\(ok ? "ok  " : "FAIL") \(what): \(saw)") }
        func loaded() async { for _ in 0..<1000 where studio.loadingInstrument { await wait(0.01) } }
        let pulse = Pulse(), t = Date(), all = InstrumentLibrary.scan(), scanned = Date().timeIntervalSince(t)
        let missing = await Task.detached { all.all.filter { !$0.hasItsSamples }.map(\.id) }.value
        say(String(format: "listed in %.0f ms, samples looked up in %.0f ms, longest wait of the window %d ms", scanned * 1000, (Date().timeIntervalSince(t) - scanned) * 1000, pulse.take()))
        await loaded()
        let saved = UserDefaults.standard.string(forKey: "chosenInstrument") ?? "none"
        say("saved \(saved), plays \(studio.instrument.name)")
        if saved != "none", !studio.library.all.contains(where: { $0.id == saved }) {
            check("a hidden choice is replaced quietly", studio.melodySound.note == nil && studio.problem == nil && !studio.loadingInstrument, studio.instrument.name)
        }
        studio.open(file)
        while studio.stage == .working { await wait(0.1) }
        await wait(1)
        check("sounds without samples are hidden", !studio.library.all.contains { missing.contains($0.id) }, "\(missing.count) of \(all.folders.flatMap(\.items).count)")
        if let broken, let i = studio.library.all.first(where: { $0.name == broken }) {
            let before = studio.instrument
            studio.choose(i); await loaded(); await wait(0.3)
            check("a sound that fails is replaced and hidden", studio.instrument == before && studio.problem != nil && !studio.library.all.contains(i) && InstrumentLibrary.scan().all.contains(i), studio.problem ?? "no message")
        }
        check("no empty groups", studio.library.folders.allSatisfy { !$0.items.isEmpty } && studio.library.picks.allSatisfy { !$0.items.isEmpty }, "")
        check("the basic sounds stay", InstrumentLibrary.basic.allSatisfy(studio.library.all.contains), "")
        // The menu itself is filled only when it opens on the screen, so this lists what it's made from.
        for g in studio.library.picks { say("PICKS \(g.group): \(g.items.map(\.name).joined(separator: ", "))") }
        for f in studio.library.folders { say("GROUP \(f.name): \(f.items.count)") }
    }

    /// `--tour <folder> --times <link of a video of about 30 s>`: times typed or pasted with a link, and a melody that
    /// doesn't begin at 0:00. Works while the app is hidden, and leaves the clipboard alone.
    static func times(_ studio: Studio, _ link: String) async {
        // Closing a message counts as closing the last window while the app is hidden, and that would quit it.
        let stay: @convention(block) (AnyObject, AnyObject) -> Bool = { _, _ in false }
        class_replaceMethod(type(of: NSApp.delegate!), #selector(NSApplicationDelegate.applicationShouldTerminateAfterLastWindowClosed(_:)), imp_implementationWithBlock(stay), "B@:@")
        func check(_ what: String, _ ok: Bool, _ saw: String) { say("\(ok ? "ok  " : "FAIL") \(what): \(saw)") }
        await wait(1)
        guard let w = NSApp.windows.first(where: { ($0.contentView?.bounds.width ?? 0) > 500 }) else { say("FAIL no window"); return }
        func picture(_ name: String) async {
            await wait(0.4)
            guard let v = w.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: folder!.appendingPathComponent(name + ".png"))
        }
        func fields(_ v: NSView) -> [NSTextField] { ((v as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + v.subviews.flatMap(fields) }
        /// Replaces the text of a field the way typing or pasting does.
        func enter(_ placeholder: String, _ text: String) async {
            guard let f = fields(w.contentView!).first(where: { ($0.placeholderString ?? $0.placeholderAttributedString?.string ?? "").hasPrefix(placeholder) }),
                  w.makeFirstResponder(f), let e = f.currentEditor() as? NSTextView else { say("FAIL no field \(placeholder)"); return }
            e.selectAll(nil)
            e.insertText(text, replacementRange: e.selectedRange())
            await wait(0.3)
        }
        func shown() -> String { "\(studio.linkFrom)|\(studio.linkTo)" }
        func finish() async -> [String] {
            var seen: [String] = []
            for _ in 0..<9000 { if studio.status != seen.last { seen.append(studio.status) }; if studio.stage != .working { break }; await wait(0.01) }
            return seen
        }

        for (n, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] { NSApp.appearance = NSAppearance(named: a); await picture("start-\(n)") }
        await enter("http", link + " 1:20-2:05")
        check("link with times", shown() == "1:20|2:05", shown())
        await picture("start-filled")
        await enter("http", link)
        check("then without", shown() == "|", shown())
        await enter("http", "")
        await enter("0:00", "0:12"); await enter("end", "0:24")
        await enter("http", link)
        check("typed times stay", shown() == "0:12|0:24", shown())
        await enter("http", link + (link.contains("?") ? "&" : "?") + "t=75")
        check("time inside the link", shown() == "1:15|", shown())

        for (from, to) in [("1:99", ""), ("abc", ""), ("0:20", "0:10")] {
            await enter("http", link); await enter("0:00", from); await enter("end", to)
            await key(w, "\r", 36)
            check("wrong times \(from)|\(to)", studio.problem != nil && studio.link == link && shown() == "\(from)|\(to)" && studio.stage == .empty, "\(studio.problem ?? "no message"), \(shown()), \(studio.stage)")
            studio.problem = nil; await wait(0.6)
        }
        await enter("0:00", "0:40"); await enter("end", "")
        await key(w, "\r", 36)
        var seen = await finish()
        check("start past the end", studio.problem != nil && studio.link == link && shown() == "0:40|" && !seen.contains { $0.contains("Updating") }, "\(studio.problem ?? "no message"), \(seen)")
        studio.problem = nil; await wait(0.6)

        await enter("0:00", "0:12"); await enter("end", "0:24")
        await key(w, "\r", 36)
        seen = await finish(); await wait(0.6)
        check("a part of the video", studio.stage == .ready && studio.offset == 12 && abs(studio.duration - 12) < 0.1, "\(studio.recording?.name ?? "nothing"), from \(studio.offset), \(studio.duration) s, \(studio.notes.count) notes, problem \(studio.problem ?? "none")")
        guard studio.stage == .ready, studio.shownNotes.count > 3 else { return }
        check("fields emptied", studio.link == "" && shown() == "|", "\(studio.link) \(shown())")
        await picture("part-dark"); NSApp.appearance = NSAppearance(named: .aqua); await picture("part-light")

        // A hidden window takes no clicks, so this does what a click on a note and a drag on the ruler do.
        let notes = studio.shownNotes, n = notes[2]
        studio.select(n); await wait(0.2)
        check("selecting a note", studio.selected == n.id && abs(studio.player.position - n.start) < 0.01, "position \(studio.player.position), it starts at \(n.start)")
        studio.loop = 1...3
        await picture("part-loop")
        studio.togglePlay()
        var outside = 0.0, back = 0, last = 1.0
        for _ in 0..<250 { await wait(0.02); let p = studio.player.position; if p < last - 0.5 { back += 1 }; outside = max(outside, 1 - p, p - 3); last = p }
        check("repeating", studio.playing && back >= 2 && outside < 0.05, "jumped back \(back)x in 5 s, at most \(Int(outside * 1000)) ms outside")
        studio.togglePlay(); studio.loop = nil
        studio.seek(to: 5); await wait(0.2)
        await picture("part-at-0.17")
        studio.togglePlay(); await wait(1); let p = studio.player.position; studio.togglePlay()
        say("took the focus: \(NSApp.isActive)")
        check("playing on from 0:17", p > 5.7 && p < 6.2, "at \(p) after 1 s")
        try? studio.midi.write(to: folder!.appendingPathComponent("part.mid"))
        say("first note starts at \(notes[0].start) s, tempo \(studio.tempo.bpm)")
    }

    /// `--tour <folder> --open <file> --fresh <another file>`: the New Melody button, the way back and Command-N.
    /// Works while the app is hidden. Give the first file a long name.
    static func fresh(_ studio: Studio, _ file: URL, _ other: URL) async {
        func check(_ what: String, _ ok: Bool, _ saw: String = "") { say("\(ok ? "ok  " : "FAIL") \(what) \(saw)") }
        await wait(1)
        guard let w = NSApp.windows.first(where: { ($0.contentView?.bounds.width ?? 0) > 500 }) else { say("FAIL no window"); return }
        // With where it came from: a test copy must stay in the background.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
            print("     became active, hidden \(NSApp.isHidden)\n" + Thread.callStackSymbols.prefix(30).joined(separator: "\n")); fflush(stdout)
        }
        /// The whole window, with its toolbar.
        func picture(_ name: String) async {
            for (n, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: a)
                await wait(0.5)
                guard let v = w.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: folder!.appendingPathComponent("\(name)-\(n).png"))
            }
        }
        func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
        /// New Melody is in the toolbar, Back is the highest button of the start screen.
        func press(_ label: String) async {
            let b = label == "New Melody" ? w.toolbar?.items.first { $0.label == label && $0.isVisible }?.view.flatMap { buttons($0).first }
                : buttons(w.contentView!).max { $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY }
            guard let b else { say("FAIL no button \(label)"); return }
            say("     \(label): \(b.frame.size), enabled \(b.isEnabled)")
            b.performClick(nil)
            await wait(0.4)
        }
        func event(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                             context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        }
        func commandN(_ pause: Double = 0.4) async -> Bool { let used = NSApp.mainMenu!.performKeyEquivalent(with: event("n", 45, .command)); await wait(pause); return used }
        func escape() async { let e = event("\u{1B}", 53); if !w.performKeyEquivalent(with: e) { w.sendEvent(e) }; await wait(0.4) }
        func fields(_ v: NSView) -> [NSTextField] { ((v as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + v.subviews.flatMap(fields) }
        func finish() async { for _ in 0..<1200 where studio.stage == .working { await wait(0.05) }; await wait(0.5) }

        studio.open(file); await wait(0.03)
        let used = await commandN(0.03)
        check("Command-N while recognizing", used && studio.stage == .working, "taken \(used), \(studio.stage)")
        await finish()
        guard studio.stage == .ready, studio.notes.count > 4 else { say("FAIL \(studio.stage), \(studio.notes.count) notes, \(studio.problem ?? "")"); return }
        w.setContentSize(NSSize(width: 940, height: 620)); await wait(0.5)
        say("     window \(w.frame.size), title \(w.title)")
        await picture("button-small")
        w.setContentSize(NSSize(width: 1180, height: 760)); await picture("button-large")

        // Corrections, key, view and position to find again.
        studio.select(studio.notes[1]); studio.move(studio.notes[1].id, by: 1); studio.delete(studio.notes[3].id)
        studio.key = Key(tonic: 3, scale: .minor)
        studio.zoom = 200; await wait(0.3)
        studio.select(studio.notes.last!); await wait(0.3)
        func state() -> String {
            let n = studio.notes.map { "\($0.id):\($0.pitch)" }.joined(separator: ",")
            return "\(studio.recording?.name ?? "-") [\(n)] \(studio.key.name) sel \(studio.selected ?? -1) at \(String(format: "%.2f", studio.player.position)) zoom \(studio.zoom) scroll \(String(format: "%.2f", studio.scroll)) undo \(studio.canUndo)"
        }
        let before = state()
        say("     before: \(before)")
        check("scrolled away from the start", studio.scroll > 0)
        await picture("before")
        func same(_ how: String) { check("\(how) returns to the same melody", studio.stage == .ready && state() == before, state() == before ? "" : state()) }

        // The window must keep its place and size, also one the user dragged.
        for how in ["set", "dragged"] {
            var r = w.frame; r.size = NSSize(width: 1010, height: 730)
            if how == "dragged" { NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: w); w.setFrame(r, display: true); NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: w) }
            else { w.setFrame(r, display: true) }
            await wait(0.5); let a = w.frame
            studio.startNew(); await wait(0.5); let b = w.frame
            studio.goBack(); await wait(0.5); let c = w.frame
            check("window size stays (\(how))", a == b && a == c, "\(a) > \(b) > \(c)")
        }
        await press("New Melody"); check("New Melody shows the start screen", studio.stage == .empty, "\(studio.stage)")
        await picture("start")
        await press("Back to"); same("Back"); await picture("after")
        _ = await commandN(); check("Command-N shows the start screen", studio.stage == .empty)
        await escape(); same("Escape")
        await press("New Melody")
        if let f = fields(w.contentView!).first { check("link field has the cursor", w.makeFirstResponder(f)) }
        await escape(); if studio.stage == .empty { say("     needed a second Escape"); await escape() }
        same("Escape from the link field")

        studio.seek(to: 0); studio.togglePlay(); await wait(0.6)
        let played = studio.playing && studio.player.isPlaying
        await press("New Melody")
        check("New Melody stops playback", played && !studio.playing && !studio.player.isPlaying && studio.stage == .empty, "was playing \(played)")
        // Only the look of recording: the microphone is never opened.
        studio.stage = .recording; await wait(0.3); _ = await commandN()
        check("Command-N while recording", studio.stage == .recording, "\(studio.stage)")
        studio.stage = .empty; await wait(0.3)

        let old = studio.notes, name = studio.recording?.name
        studio.open(other); await wait(0.03); let was = studio.stage
        studio.cancel(); await wait(1.5)
        check("cancelling keeps the old one", was == .working && studio.stage == .ready && studio.notes == old && studio.recording?.name == name)
        await press("New Melody"); studio.open(other); await finish()
        check("another file replaces the melody", studio.stage == .ready && studio.recording?.name != name && studio.scroll == 0 && studio.zoom == 90 && !studio.canUndo && !studio.notes.isEmpty, "\(studio.recording?.name ?? "-"), \(studio.notes.count) notes")
        check("never took the focus", !NSApp.isActive)
    }

    /// `--tour <folder> --open <song> --range <solo file> <singing file>`: the range of notes and joining repeats.
    /// Works while the app is hidden.
    static func range(_ studio: Studio, _ song: URL, _ others: [URL]) async {
        func check(_ what: String, _ ok: Bool, _ saw: String = "") { say("\(ok ? "ok  " : "FAIL") \(what) \(saw)") }
        func finish() async { for _ in 0..<1200 where studio.stage == .working { await wait(0.05) }; await wait(0.3) }
        func span() -> String { (studio.shownNotes.map(\.pitch).min().map { "\(fullNoteName($0))" } ?? "-") + " to " + (studio.shownNotes.map(\.pitch).max().map { "\(fullNoteName($0))" } ?? "-") }
        func inside() -> Bool { !studio.notes.isEmpty && studio.shownNotes.allSatisfy { (studio.lowest...studio.highest).contains($0.pitch) } }
        let whole = MelodyTracker.Options.wholeRange, pulse = Pulse()
        var slowest = 0.0
        /// How long the change itself takes, and the longest time the window didn't answer.
        func timed(_ what: String, _ change: () -> Void) async {
            await wait(0.2); _ = pulse.take()
            let t = Date(); change(); let ms = Date().timeIntervalSince(t) * 1000
            slowest = max(slowest, ms)
            await wait(0.3)
            say(String(format: "     %@: %.0f ms, longest freeze %d ms, %d notes, %@", what, ms, pulse.take(), studio.notes.count, span()))
        }
        await wait(1)
        guard let w = NSApp.windows.first(where: { ($0.contentView?.bounds.width ?? 0) > 500 }) else { say("FAIL no window"); return }

        studio.open(song); await finish()
        guard studio.stage == .ready else { say("FAIL \(studio.stage) \(studio.problem ?? "")"); return }
        let first = studio.notes, key = studio.key, tempo = studio.tempo
        say("     first melody: \(first.count) notes, \(span()), \(key.name)")
        await timed("High") { studio.setRange(72...whole.upperBound) }
        let high = studio.notes
        check("High is C5 to E7 and every note is within", studio.lowest == 72 && studio.highest == 100 && inside(), span())
        check("key and tempo stay", studio.key == key && studio.tempo == tempo)
        for f in ScaleFit.allCases { studio.fit = f; check("within the range with “\(f.rawValue)”", inside(), span()) }
        studio.fit = .gentle; studio.setRange(whole); studio.setRange(72...100)
        await timed("Join repeats") { studio.joinRepeats = true }
        let joined = studio.notes
        func mean(_ n: [Note]) -> Double { n.reduce(0) { $0 + $1.duration } / Double(max(1, n.count)) }
        check("far fewer, longer notes", joined.count < high.count * 2 / 3 && mean(joined) > 1.3 * mean(high),
              String(format: "%d > %d, mean %.2f > %.2f s", high.count, joined.count, mean(high), mean(joined)))

        guard joined.count > 5 else { say("FAIL this song has too few high notes for the rest of the test"); return }
        // Everything else after a change.
        let n = joined[2]
        studio.select(n); await wait(0.2)
        check("selecting", studio.selected == n.id && abs(studio.player.position - n.start) < 0.01)
        studio.move(n.id, by: 1); studio.delete(joined[4].id)
        check("corrections", studio.notes.count == joined.count - 1 && studio.canUndo)
        studio.undo(); studio.undo()
        check("undo", studio.notes == joined && !studio.canUndo)
        studio.key = Key(tonic: 3, scale: .minor); studio.key = key
        check("key there and back", studio.notes.count == joined.count && inside())
        studio.tidyRhythm = true; studio.tempo.bpm = tempo.bpm / 2
        check("tempo and lining up", studio.shownNotes.count > 0 && inside()); studio.tempo = tempo; studio.tidyRhythm = false
        studio.loop = 1...3; studio.seek(to: 1); studio.togglePlay()
        var last = 1.0, back = 0, outside = 0.0
        func follow(_ s: Double) async {
            for _ in 0..<Int(s * 50) { await wait(0.02); let p = studio.player.position; if p < last - 0.5 { back += 1 }; outside = max(outside, 1 - p, p - 3); last = p }
        }
        await follow(4.5)
        check("repeating", studio.playing && back == 2 && outside < 0.05, "\(back)x, \(Int(outside * 1000)) ms outside")
        await timed("changed while playing") { studio.setRange(60...100) }
        last = studio.player.position; await follow(1)
        check("goes on playing and repeating", studio.playing && studio.player.isPlaying && studio.loop == 1...3 && outside < 0.05, "at \(studio.player.position)")
        if studio.playing { studio.togglePlay() }
        studio.loop = nil; studio.seek(to: 5); studio.togglePlay(); await wait(1); let p = studio.player.position; studio.togglePlay()
        check("playing on", p > 5.7 && p < 6.2, "at \(p) after 1 s")

        studio.lowest = 90; studio.highest = 100; studio.highest = 70
        check("highest below lowest moves lowest", studio.lowest == 70 && studio.highest == 70)
        studio.lowest = 84
        check("lowest above highest moves highest", studio.lowest == 84 && studio.highest == 84)
        studio.joinRepeats = false
        await timed("All") { studio.setRange(whole) }
        check("All gives the first melody back", studio.notes == first)
        studio.setRange(33...33); check("nothing there", studio.stage == .ready, "\(studio.notes.count) notes"); studio.togglePlay(); await wait(0.3); if studio.playing { studio.togglePlay() }

        // The popover, drawn without showing it.
        studio.setRange(72...100); studio.joinRepeats = true
        for (name, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: a)
            let host = NSHostingView(rootView: RecognitionSettings().environmentObject(studio).background(Color(nsColor: .windowBackgroundColor)))
            let off = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            off.isReleasedWhenClosed = false
            off.contentView = host
            await wait(0.4)
            if name == "light" { check("popover width", host.fittingSize.width == 420, "\(host.fittingSize)") }
            for (view, file) in [(host as NSView, "popover"), (w.contentView!.superview!, "window")] {
                guard let r = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: folder!.appendingPathComponent("\(file)-\(name).png"))
            }
        }

        studio.source = .solo; await finish()
        check("Listen for keeps the range", studio.lowest == 72 && studio.joinRepeats && inside(), "\(studio.notes.count) notes, \(span())")
        for url in others {
            studio.open(url); await finish()
            check("\(url.lastPathComponent) resets it", studio.lowest == whole.lowerBound && studio.highest == whole.upperBound && !studio.joinRepeats && studio.stage == .ready, "\(studio.notes.count) notes, automatic \(studio.automatic?.rawValue ?? "none"), \(span())")
            let all = studio.notes, middle = all.map(\.pitch).sorted()[all.count / 2]
            await timed("upper half") { studio.setRange(middle...100) }
            check("range in \(url.lastPathComponent)", inside() && studio.notes != all)
            studio.setRange(whole)
            check("All in \(url.lastPathComponent)", studio.notes == all)
        }
        check("feels instant", slowest < 100, String(format: "slowest change %.0f ms", slowest))
        check("never took the focus", !NSApp.isActive)
    }

    /// `--tour <folder> --open <song> --choices <solo file>`: every choice of the "Listen for" bar, twice, and all notes at once.
    /// Works while the app is hidden.
    static func choices(_ studio: Studio, _ song: URL, _ solo: URL) async {
        func check(_ what: String, _ ok: Bool, _ saw: String = "") { say("\(ok ? "ok  " : "FAIL") \(what) \(saw)") }
        func finish() async { for _ in 0..<2400 where studio.stage == .working { await wait(0.025) }; await wait(0.3) }
        await wait(1)
        guard let w = NSApp.windows.first(where: { ($0.contentView?.bounds.width ?? 0) > 500 }) else { say("FAIL no window"); return }
        func picture(_ name: String) async {
            for (n, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: a); await wait(0.4)
                guard let v = w.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: folder!.appendingPathComponent("\(name)-\(n).png"))
            }
        }
        func bars(_ v: NSView) -> [NSSegmentedControl] { ((v as? NSSegmentedControl).map { [$0] } ?? []) + v.subviews.flatMap(bars) }
        /// Presses a part of the bar, as a click does.
        func press(_ s: Source) {
            guard let b = bars(w.contentView!).first(where: { $0.segmentCount == Source.allCases.count }) else { say("FAIL no bar"); return }
            b.selectedSegment = Source.allCases.firstIndex(of: s)!
            _ = b.sendAction(b.action, to: b.target)
        }

        studio.open(song); await finish()
        check("a new file starts at Automatic", studio.stage == .ready && studio.source == .auto, "\(studio.notes.count) notes, chose \(studio.automatic?.rawValue ?? "nothing"), \(studio.problem ?? "")")
        guard studio.stage == .ready else { return }
        w.setContentSize(NSSize(width: 940, height: 620)); await wait(0.5)
        if let b = bars(w.contentView!).first(where: { $0.segmentCount == Source.allCases.count }) {
            let r = b.convert(b.bounds, to: nil)
            check("the bar fits at 940", r.minX >= 0 && r.maxX <= 940 && w.contentView!.bounds.width == 940, "from \(Int(r.minX)) to \(Int(r.maxX)), window \(w.contentView!.bounds.size)")
        }
        /// The line under the bar at its full size, in the smallest window (908 points without its margins).
        func explained(_ what: String) {
            let free = NSHostingController(rootView: SourceBar().environmentObject(studio).fixedSize()).sizeThatFits(in: CGSize(width: 5000, height: 500))
            let small = NSHostingController(rootView: SourceBar().environmentObject(studio)).sizeThatFits(in: CGSize(width: 908, height: 500))
            check("explanation fits at 940: \(what)", free.width <= 908 && small.height == free.height, "needs \(free), gets \(small)")
        }
        explained("Automatic, \(studio.automatic?.rawValue ?? "none")")
        await picture("bar")

        // The tempo at the end of that row, also after it was changed. Three digits and a decimal are the widest it gets.
        let heardTempo = studio.tempo
        for (what, bpm) in [("as heard", heardTempo.bpm), ("half", heardTempo.bpm / 2), ("double", min(300, heardTempo.bpm * 2)), ("widest", 288.8)] {
            studio.tempo.bpm = bpm; await wait(0.2)
            let free = NSHostingController(rootView: SourceBar().environmentObject(studio).fixedSize()).sizeThatFits(in: CGSize(width: 5000, height: 500))
            let small = NSHostingController(rootView: SourceBar().environmentObject(studio)).sizeThatFits(in: CGSize(width: 908, height: 500))
            check("the row with the tempo fits at 940: \(what)", free.width <= 908 && small.width <= 908 && small.height == free.height && w.contentView!.bounds.width == 940,
                  String(format: "%.1f BPM, needs %.0f of 908, window %.0f", bpm, free.width, w.contentView!.bounds.width))
            if what == "double" { await picture("bar-double") }
        }
        studio.tempo = heardTempo; await wait(0.2)

        // The play bar in the smallest window, 908 points without its margins.
        func playBar(_ width: CGFloat) -> CGSize { NSHostingController(rootView: Transport().environmentObject(studio)).sizeThatFits(in: CGSize(width: width, height: 500)) }
        let height = playBar(908).height
        for (what, offset, note) in [("", 0.0, nil), (" of a long video", 7200, nil), (" of a long video with a stand-in sound", 7200, "Yamaha Grand Piano didn't load")] as [(String, Double, String?)] {
            studio.pretend(offset: offset, note: note)
            for loop in [nil, 2.0...6.0] {
                studio.loop = loop; await wait(0.3)
                let small = playBar(908), large = playBar(1148)
                check("play bar\(what)\(loop == nil ? "" : ", repeating")", small.width <= 908 && small.height <= height && large.height <= height, "\(small) at 940, \(large) at 1180")
                if loop != nil { await picture("repeating\(what)".replacingOccurrences(of: " ", with: "-")) }
            }
        }
        studio.pretend(offset: 0, note: nil)

        studio.key = Key(tonic: 3, scale: .minor); studio.tempo.bpm = 91; studio.setRange(40...90); studio.loop = 2...6; studio.zoom = 180
        await wait(0.2); studio.select(studio.notes.last!); await wait(0.4)
        func settings() -> String { String(format: "%@, %.1f BPM, %d-%d, loop %@, zoom %.0f, scroll %.2f", studio.key.name, studio.tempo.bpm, studio.lowest, studio.highest, "\(studio.loop.map { "\($0)" } ?? "none")", studio.zoom, studio.scroll) }
        let before = settings()
        say("     \(before)")
        check("scrolled", studio.scroll > 0)
        var first: [Source: [Note]] = [.auto: studio.notes]
        for s in Source.allCases where s != .auto {
            let t = Date(); press(s); await wait(0.02); let worked = studio.stage == .working; await finish()
            first[s] = studio.notes
            check("\(s.rawValue)", studio.stage == .ready && studio.source == s && settings() == before && (s == .solo || !studio.notes.isEmpty),
                  String(format: "%d notes, %.1f s%@%@", studio.notes.count, Date().timeIntervalSince(t) - 0.3, worked ? "" : " (known)", settings() == before ? "" : ", settings now " + settings()))
            explained(s.rawValue); await picture("choice-\(s)")
        }
        studio.seek(to: 2); studio.togglePlay(); await wait(0.4)
        let pulse = Pulse()
        for s in Source.allCases {
            _ = pulse.take(); let p = studio.player.position, t = Date()
            press(s); let ms = Date().timeIntervalSince(t) * 1000
            let kept = studio.stage == .ready && studio.playing && studio.player.isPlaying
            await wait(0.4); let q = studio.player.position
            check("again \(s.rawValue)", kept && studio.playing && studio.notes == first[s] && settings().components(separatedBy: ", scroll")[0] == before.components(separatedBy: ", scroll")[0] && (q > p || q < 3),
                  String(format: "%.0f ms, longest freeze %d ms, from %.2f to %.2f s", ms, pulse.take(), p, q))
        }
        studio.togglePlay()

        // Cancelling, with a recording in which nothing else was heard yet.
        studio.open(song); await finish()
        let old = studio.notes, was = studio.source
        // Automatic has heard some of them already. One Instrument is too quick to be cancelled.
        let unknown = Source.allCases.filter { $0 != .solo && !studio.knows($0) }
        check("something is left to cancel", !unknown.isEmpty, unknown.map(\.rawValue).joined(separator: ", "))
        for s in unknown {
            press(s); await wait(0.05); let worked = studio.stage == .working; studio.cancel(); await wait(1)
            check("cancelling \(s.rawValue)", worked && studio.stage == .ready && studio.source == was && studio.notes == old && studio.problem == nil, "worked \(worked), \(studio.source.rawValue)")
        }

        // All notes at once.
        press(.all); await finish()
        let notes = studio.shownNotes
        func most(_ n: [Note]) -> (Int, Double) { n.map { a in (n.filter { $0.start <= a.start + 0.05 && $0.end > a.start + 0.25 }.count, a.start) }.max { $0.0 < $1.0 } ?? (0, 0) }
        let (many, at) = most(notes)
        check("several at once", many > 1, "\(many) at \(at) s")
        func clashes(_ n: [Note]) -> Int { Dictionary(grouping: n, by: \.pitch).values.reduce(0) { sum, g in let g = g.sorted { $0.start < $1.start }; return sum + zip(g, g.dropFirst()).filter { $0.end > $1.start + 0.001 }.count } }
        check("no key pressed twice at the same time", clashes(notes) == 0, "\(clashes(notes))")
        let chord = Set(notes.filter { $0.start <= at + 0.05 && $0.end > at + 0.25 }.map(\.pitch))
        for _ in 0..<500 where studio.loadingInstrument { await wait(0.02) }
        studio.balance = 1; studio.seek(to: at); await wait(0.2)
        let tape = studio.player.tape(); studio.togglePlay(); await wait(0.2)
        let lit = Set(studio.notes(at: studio.player.position).map(\.pitch))
        guard let v = w.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: folder!.appendingPathComponent("chord.png"))
        check("keys light up together", lit.isSuperset(of: chord), "\(lit.sorted()) for \(chord.sorted())")
        await wait(0.6); studio.togglePlay(); studio.balance = 0.5
        let x = tape.melody.sound(tape.melody.start, min(44100, tape.melody.end - tape.melody.start))
        func strength(_ p: Double) -> Double { let f = 440 * pow(2, (p - 69) / 12) * 2 * .pi / 44100; var a = 0.0, b = 0.0; for (i, s) in x.enumerated() { a += Double(s) * cos(f * Double(i)); b += Double(s) * sin(f * Double(i)) }; return (a * a + b * b).squareRoot() }
        let heard = chord.sorted().map { p in String(format: "%d: %.0f", p, strength(Double(p)) / max(1e-9, (strength(Double(p) - 0.5) + strength(Double(p) + 0.5)) / 2)) }
        say("     \(studio.instrument.name) sounds this much stronger on the note than between notes: \(heard)")

        try? studio.midi.write(to: folder!.appendingPathComponent("all.mid"))
        studio.tidyRhythm = true; await wait(0.2)
        check("lined up with the beat", studio.shownNotes.count > notes.count * 9 / 10 && most(studio.shownNotes).0 > 1 && clashes(studio.shownNotes) == 0, "\(studio.shownNotes.count) of \(notes.count), at once \(most(studio.shownNotes).0), same key overlapping \(clashes(studio.shownNotes))")
        try? studio.midi.write(to: folder!.appendingPathComponent("all-tidy.mid"))
        studio.tidyRhythm = false
        let n = studio.notes[3]
        studio.select(n); await wait(0.2)
        check("selecting", studio.selected == n.id && abs(studio.player.position - n.start) < 0.01)
        studio.move(n.id, by: 2); studio.delete(studio.notes[5].id)
        check("corrections", studio.notes.count == notes.count - 1 && studio.canUndo); studio.undo(); studio.undo()
        check("undo", studio.notes == notes && !studio.canUndo)

        if let r = try? await Recording.load(solo) {
            studio.pretendRecorded(r); await finish()
            check("a microphone recording uses One Instrument", studio.stage == .ready && studio.source == .solo && !studio.notes.isEmpty, "\(studio.source.rawValue), \(studio.notes.count) notes")
            press(.auto); await finish(); check("then Automatic", studio.stage == .ready && studio.source == .auto, "\(studio.automatic?.rawValue ?? "none")")
        }
        studio.source = .all; await finish()
        studio.open(solo); await finish()
        check("a new file goes back to Automatic", studio.source == .auto && studio.automatic == .solo && studio.loop == nil && !studio.notes.isEmpty, "\(studio.notes.count) notes")
        await picture("solo")
        check("never took the focus", !NSApp.isActive)
    }

    static func roll(in w: NSWindow) -> NSView? {
        func find(_ v: NSView) -> NSView? { v is MouseCatcher.Catcher ? v : v.subviews.lazy.compactMap(find).first }
        return w.contentView.flatMap(find)
    }

    /// Clicks and right-clicks on notes, and pictures of the piano at the side. Works while the app is hidden.
    static func muting(_ studio: Studio, _ song: URL) async {
        func check(_ what: String, _ ok: Bool, _ saw: String = "") { say("\(ok ? "ok  " : "FAIL") \(what) \(saw)") }
        await wait(1)
        guard let w = NSApp.windows.first(where: { ($0.contentView?.bounds.width ?? 0) > 500 }) else { say("FAIL no window"); return }
        func picture(_ name: String) async {
            for (n, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: a); await wait(0.4)
                guard let v = w.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: folder!.appendingPathComponent("\(name)-\(n).png"))
            }
        }
        studio.open(song)
        for _ in 0..<2400 where studio.stage == .working || studio.stage != .ready { await wait(0.025) }
        await wait(0.5)
        guard studio.stage == .ready, studio.notes.count > 6 else { say("FAIL no melody"); return }
        UserDefaults.standard.set(false, forKey: "showGuitar"); studio.zoom = 90
        w.setContentSize(NSSize(width: 1180, height: 760)); await wait(0.5)
        guard let view = roll(in: w) else { say("FAIL no roll"); return }
        /// The middle of a note, from the top left of the roll: same geometry as PianoRoll.
        func place(_ n: Note) -> CGPoint {
            let shown = studio.shownNotes
            var lo = shown.map(\.pitch).min()! - 2, hi = shown.map(\.pitch).max()! + 2
            while hi - lo < 16 { lo -= 1; hi += 1 }
            let row = PianoRoll.rowHeight(view.bounds.height, hi - lo + 1)
            return CGPoint(x: PianoRoll.gutter + ((n.start + min(n.end, n.start + 0.3)) / 2 - studio.scroll) * studio.zoom, y: PianoRoll.ruler + (Double(hi - n.pitch) + 0.5) * row)
        }
        func send(_ t: NSEvent.EventType, _ p: CGPoint, _ f: NSEvent.ModifierFlags = []) {
            NSApp.sendEvent(NSEvent.mouseEvent(with: t, location: view.convert(p, to: nil), modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        /// A plain click, handed to the view itself: the window of a hidden app swallows left clicks before any view sees them.
        func left(_ p: CGPoint) async {
            let q = view.convert(p, to: nil)
            guard let target = w.contentView?.superview?.hitTest(q) else { say("FAIL nothing to click"); return }
            func event(_ t: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: q, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            target.mouseDown(with: event(.leftMouseDown)); await wait(0.03); target.mouseUp(with: event(.leftMouseUp)); await wait(0.3)
        }
        func right(_ p: [CGPoint]) async {
            send(.rightMouseDown, p[0]); for q in p.dropFirst() { await wait(0.02); send(.rightMouseDragged, q) }
            send(.rightMouseUp, p.last!); await wait(0.2)
        }
        let all = studio.notes, a = all[1], b = all[2], c = all[3]
        await picture("side")
        await left(place(a))
        check("a click plays the note and doesn't mute it", studio.selected == a.id && studio.muted.isEmpty && abs(studio.player.position - a.start) < 0.02, "selected \(studio.selected.map(String.init) ?? "none"), at \(studio.player.position) for \(a.start)")
        await right([place(b)])
        check("a right click mutes", studio.muted == [b.id] && studio.soundingNotes.count == all.count - 1 && studio.notes == all, "\(studio.muted)")
        await picture("muted")
        studio.selected = nil; studio.seek(to: 0); await wait(0.1)
        await picture("muted-unselected")
        await left(place(b))
        check("a click on a muted note keeps it muted", studio.selected == b.id && studio.muted == [b.id] && abs(studio.player.position - b.start) < 0.02, "selected \(studio.selected.map(String.init) ?? "none"), at \(studio.player.position) for \(b.start)")
        let short = studio.midi.count
        await right([place(b)])
        check("a right click brings it back", studio.muted.isEmpty && studio.midi.count > short, "MIDI \(short) to \(studio.midi.count) bytes")
        await right([CGPoint(x: PianoRoll.gutter + 5, y: PianoRoll.ruler + 2), CGPoint(x: 10, y: 10)])
        check("a right click beside the notes does nothing", studio.muted.isEmpty)
        send(.leftMouseDown, place(c), .control); send(.leftMouseUp, place(c), .control); await wait(0.2)
        check("Control-click mutes too", studio.muted == [c.id]); studio.undo()
        check("undo brings it back", studio.muted.isEmpty)
        await right([place(a), place(b), place(c)])
        check("dragging with the right button mutes several", studio.muted == [a.id, b.id, c.id], "\(studio.muted.sorted())")
        studio.undo()
        check("one undo brings them all back", studio.muted.isEmpty && studio.notes == all, "\(studio.muted.sorted())")
        for _ in 0..<500 where studio.loadingInstrument { await wait(0.02) }
        await right([place(b)])
        studio.balance = 1; studio.seek(to: max(0, b.start - 0.1)); studio.togglePlay(); await wait(0.1 + min(0.2, b.duration / 2))
        let now = studio.player.position
        check("a muted note isn't played", studio.playing && now > b.start && !studio.notes(at: now).contains { $0.id == b.id }, "at \(now)")
        if studio.playing { studio.togglePlay() }
        // The longest note, so that it still sounds in both pictures.
        studio.selected = nil
        let long = all.filter { $0.id != b.id }.max { $0.duration < $1.duration }!
        // The pictures take about a second, so a short one is played slower.
        studio.speed = long.duration > 2 ? 1 : 0.25
        studio.seek(to: long.start + 0.02); studio.togglePlay(); await wait(0.1)
        check("the key of the note that plays is lit", studio.playing && litPitches(studio).contains(long.pitch), "\(litPitches(studio)) at \(studio.player.position)")
        await picture("playing")
        check("it was still lit after the pictures", litPitches(studio).contains(long.pitch), "at \(studio.player.position), note \(long.start) to \(long.end)")
        if studio.playing { studio.togglePlay() }
        studio.speed = 1
        UserDefaults.standard.set(true, forKey: "showGuitar"); await picture("guitar"); UserDefaults.standard.set(false, forKey: "showGuitar")
        w.setContentSize(NSSize(width: 940, height: 620)); await picture("small")
        check("never took the focus", !NSApp.isActive)
    }

    /// The melody and the bass together with their two sounds, and moving, lining up and deleting notes. Works while the app is hidden.
    static func editing(_ studio: Studio, _ song: URL) async {
        func check(_ what: String, _ ok: Bool, _ saw: String = "") { say("\(ok ? "ok  " : "FAIL") \(what) \(saw)") }
        func finish() async { for _ in 0..<2400 where studio.stage == .working { await wait(0.025) }; await wait(0.3) }
        await wait(1)
        guard let w = NSApp.windows.first(where: { ($0.contentView?.bounds.width ?? 0) > 500 }) else { say("FAIL no window"); return }
        func picture(_ name: String) async {
            for (n, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: a); await wait(0.4)
                guard let v = w.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: folder!.appendingPathComponent("\(name)-\(n).png"))
            }
        }
        studio.open(song); await finish()
        guard studio.stage == .ready else { say("FAIL no melody: \(studio.problem ?? "")"); return }
        let alone = studio.notes, t = Date()
        w.setContentSize(NSSize(width: 1180, height: 760)); UserDefaults.standard.set(false, forKey: "showGuitar"); studio.zoom = 90
        studio.source = .both; await finish()
        let bass = studio.notes.filter(\.isBass), melody = studio.notes.filter { !$0.isBass }
        check("melody and bass", studio.stage == .ready && !bass.isEmpty && !melody.isEmpty, String(format: "%d and %d notes (%@: %d), %.1f s", melody.count, bass.count, studio.automatic?.rawValue ?? "none", alone.count, Date().timeIntervalSince(t) - 0.3))
        for _ in 0..<1000 where studio.loadingInstrument { await wait(0.02) }
        check("two sounds", studio.bassSound.instrument.program == 33 && studio.bassSound.note == nil && studio.problem == nil, "\(studio.instrument.name) and \(studio.bassSound.instrument.name)")
        await picture("both")

        guard let low = bass.first(where: { b in b.duration > 0.4 && melody.contains { $0.start < b.start + 1 && $0.end > b.start } }) else { say("FAIL no place with both"); return }
        studio.balance = 1; studio.seek(to: max(0, low.start - 0.2)); await wait(0.2)
        let tape = studio.player.tape(); studio.togglePlay(); await wait(0.4)
        let lit = litKeys(studio); await wait(1); studio.togglePlay(); studio.balance = 0.5
        func loud(_ t: Player.Tape) -> Float { t.sound(t.start, max(0, t.end - t.start)).map(abs).max() ?? 0 }
        check("both are heard", loud(tape.melody) > 0.02 && loud(tape.bass) > 0.02, "melody \(loud(tape.melody)), bass \(loud(tape.bass))")
        check("the bass key is lit in its color", lit[low.pitch] == bassColor, "\(lit.keys.sorted()) for \(low.pitch)")
        for (width, name) in [(908.0, "small"), (1148, "large")] {
            for loop in [nil, 2.0...6.0] {
                studio.loop = loop; await wait(0.2)
                let s = NSHostingController(rootView: Transport().environmentObject(studio)).sizeThatFits(in: CGSize(width: width, height: 500))
                check("play bar with two sounds, \(name)\(loop == nil ? "" : ", repeating")", s.width <= width && s.height < 60, "\(s)")
            }
        }
        w.setContentSize(NSSize(width: 940, height: 620)); await picture("both-small"); studio.loop = nil
        w.setContentSize(NSSize(width: 1180, height: 760)); await wait(0.3)
        try? studio.midi.write(to: folder!.appendingPathComponent("both.mid"))
        studio.copyNotesForTour().split(separator: "\n").forEach { say("     \($0.prefix(150))") }

        studio.editing = true; studio.seek(to: 0); studio.scroll = 0; await wait(0.5)
        guard let view = roll(in: w) else { say("FAIL no roll"); return }
        func place(_ n: Note, _ part: Double = 0.5) -> CGPoint {
            let shown = studio.shownNotes
            var lo = shown.map(\.pitch).min()! - 2, hi = shown.map(\.pitch).max()! + 2
            while hi - lo < 16 { lo -= 1; hi += 1 }
            let row = PianoRoll.rowHeight(view.bounds.height, hi - lo + 1)
            return CGPoint(x: PianoRoll.gutter + (n.start + n.duration * part - studio.scroll) * studio.zoom, y: PianoRoll.ruler + (Double(hi - n.pitch) + 0.5) * row)
        }
        func row() -> Double { let n = studio.notes[0]; var m = n; m.pitch -= 1; return place(m).y - place(n).y }
        /// Handed to the view itself, as in `muting`.
        func drag(_ from: CGPoint, _ to: CGPoint, _ keys: NSEvent.ModifierFlags = [], during: () async -> Void = {}) async {
            guard let target = w.contentView?.superview?.hitTest(view.convert(from, to: nil)) else { say("FAIL nothing to drag"); return }
            func event(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: view.convert(p, to: nil), modifierFlags: keys, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            PianoRoll.keys = keys
            defer { PianoRoll.keys = [] }
            target.mouseDown(with: event(.leftMouseDown, from))
            for i in 1...8 {
                await wait(0.02); let f = Double(i) / 8
                target.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f)))
            }
            await wait(0.05); await during()
            target.mouseUp(with: event(.leftMouseUp, to)); await wait(0.3)
        }
        func note(_ id: Int) -> Note { studio.notes.first { $0.id == id } ?? Note(id: -1, pitch: 0, start: -1, end: -1) }
        let all = studio.notes, tempo = studio.tempo
        // One that can be reached: in view, and nothing over it.
        let free = all.filter { n in n.start > 0.5 && n.end < 9 && n.duration > 0.15 && !all.contains { $0.id != n.id && abs($0.pitch - n.pitch) < 1 && $0.start < n.end && $0.end > n.start } }
        guard let a = free.first(where: { !$0.isBass }), let b = free.first(where: { $0.isBass }) else { say("FAIL no free notes in view"); return }
        await picture("edit")

        var p = place(a)
        await drag(p, CGPoint(x: p.x + 1, y: p.y - 2 * row()))
        check("dragging up moves only the pitch", note(a.id).pitch == a.pitch + 2 && note(a.id).start == a.start && studio.selection == [a.id], "from \(a.pitch) to \(note(a.id).pitch), \(a.start) to \(note(a.id).start)")
        studio.undo(); check("undo", studio.notes == all)
        p = place(b)
        await drag(p, CGPoint(x: p.x + tempo.beat * studio.zoom, y: p.y + row()))
        let steps = tempo.beats(at: note(b.id).start) / studio.grid
        check("dragging sideways lands on the grid", note(b.id).pitch == b.pitch - 1 && abs(steps - steps.rounded()) < 1e-6 && abs(note(b.id).start - b.start - tempo.beat) <= tempo.beat * studio.grid / 2 + 0.02 && abs(note(b.id).duration - b.duration) < 1e-6 && note(b.id).isBass, "\(b.start) to \(note(b.id).start), step \(steps)")
        studio.undo()
        studio.grid = 0; await wait(0.2)
        await drag(p, CGPoint(x: p.x + 20, y: p.y))
        check("without a grid it goes where it's put", abs(note(b.id).start - b.start - 20 / studio.zoom) < 0.02, "\(note(b.id).start - b.start) for \(20 / studio.zoom)")
        studio.undo(); studio.grid = 0.25; studio.selection = []; await wait(0.2)

        // Adding, copying and stretching.
        func isOnGrid(_ t: Double) -> Bool { let s = tempo.beats(at: t) / 0.25; return abs(s - s.rounded()) < 1e-6 }
        func fake(_ pitch: Int, _ t: Double) -> Note { Note(id: -1, pitch: pitch, start: t, end: t) }
        let high = all.filter { !$0.isBass }.map(\.pitch).max()! + 1, deep = all.map(\.pitch).min()! - 1, spot = tempo.time(atBeat: (tempo.beats(at: 2) * 4).rounded() / 4) + tempo.beat * 0.15
        p = place(fake(high, spot))
        await drag(p, p, .command)
        var new = studio.notes.first { n in !all.contains { $0.id == n.id } } ?? fake(0, -1)
        check("Command-click adds a note", studio.notes.count == all.count + 1 && new.pitch == high && !new.isBass && isOnGrid(new.start) && new.start <= spot && spot - new.start < tempo.beat / 4 && abs(new.duration - tempo.beat / 2) < 1e-6 && studio.selection == [new.id], "pitch \(new.pitch) for \(high), \(new.start) for \(spot), \(new.duration) s long")
        await picture("added")
        studio.undo(); check("undo takes it away", studio.notes == all && studio.selection.isEmpty); await wait(0.2)
        p = place(fake(deep, spot))
        await drag(p, CGPoint(x: p.x + tempo.beat * 2 * studio.zoom, y: p.y + 2), .command)
        new = studio.notes.first { n in !all.contains { $0.id == n.id } } ?? fake(0, -1)
        check("Command-drag adds a long note, down here to the bass", new.pitch == deep && new.isBass && isOnGrid(new.end) && abs(new.duration - tempo.beat * 2) <= tempo.beat / 4 + 0.01, "\(new.duration) s for \(tempo.beat * 2)")
        p = place(fake(high, spot)); await drag(p, p, .command)
        check("the next one is as long", abs((studio.notes.last { $0.id > new.id } ?? fake(0, 0)).duration - new.duration) < 1e-6)
        studio.undo(); studio.undo(); await wait(0.2)      // the rows are drawn anew, as fewer pitches are needed
        p = place(a); await drag(p, p, .command)
        check("Command-click on a note adds nothing", studio.notes == all && studio.selection == [a.id], "\(studio.notes.count) of \(all.count) notes")

        p = place(a)
        await drag(p, CGPoint(x: p.x + tempo.beat * studio.zoom, y: p.y - row()), .option) { await picture("copying") }
        new = studio.notes.first { n in !all.contains { $0.id == n.id } } ?? fake(0, -1)
        check("Option-drag copies", studio.notes.count == all.count + 1 && all.allSatisfy { note($0.id) == $0 } && new.pitch == a.pitch + 1 && isOnGrid(new.start) && abs(new.duration - a.duration) < 1e-6 && studio.selection == [new.id], "\(a.start) to \(new.start)")
        studio.undo()
        studio.selection = [a.id, b.id]; await wait(0.2)
        await drag(p, CGPoint(x: p.x, y: p.y - row()), .option)
        let copies = studio.notes.filter { n in !all.contains { $0.id == n.id } }
        check("Option-drag copies all picked notes, each in its line", copies.count == 2 && Set(copies.map(\.pitch)) == [a.pitch + 1, b.pitch + 1] && copies.filter(\.isBass).count == 1 && studio.selection == Set(copies.map(\.id)))
        studio.undo(); studio.selection = []; await wait(0.2)

        for (what, n) in [("melody", a), ("bass", b)] {
            p = place(n, 1); p.x -= 1.5
            await drag(p, CGPoint(x: p.x + tempo.beat * studio.zoom, y: p.y + 1)) { if !n.isBass { await picture("stretching") } }
            check("dragging the end stretches, \(what)", note(n.id).start == n.start && note(n.id).pitch == n.pitch && isOnGrid(note(n.id).end) && abs(note(n.id).end - n.end - tempo.beat) <= tempo.beat / 8 + 0.02, "ends at \(note(n.id).end), was \(n.end)")
            studio.undo()
            await drag(p, CGPoint(x: p.x - 500, y: p.y))
            check("shortening stops at one step, \(what)", note(n.id).start == n.start && note(n.id).duration > 0.04 && note(n.id).duration <= min(n.duration, tempo.beat * 0.375 + 0.01), "\(note(n.id).duration) s, was \(n.duration)")
            studio.undo()
            p = place(n, 0); p.x += 1.5
            await drag(p, CGPoint(x: p.x - tempo.beat * studio.zoom / 2, y: p.y))
            check("dragging the start, \(what)", note(n.id).end == n.end && isOnGrid(note(n.id).start) && abs(n.start - note(n.id).start - tempo.beat / 2) <= tempo.beat / 8 + 0.02, "starts at \(note(n.id).start), was \(n.start)")
            studio.undo()
        }
        p = place(a); await drag(p, p); p = place(b); await drag(p, p, .shift)
        check("Shift-click picks one more", studio.selection == [a.id, b.id] && studio.notes == all)
        await drag(p, p, .shift); check("and leaves it out again", studio.selection == [a.id])
        studio.selection = []; studio.seek(to: 0); await wait(0.2)

        // The mouse pointer where a drag ends: what it would do there, and the arrow again after edit mode.
        let empty = place(fake(high, spot)), other = place(fake(high, spot + 1)); var onEnd = place(b, 1); onEnd.x -= 1.5
        for (what, at, keys, wanted) in [("on a note", place(b), [], NSCursor.openHand), ("on its end", onEnd, [], .resizeLeftRight), ("Option on a note", place(b), .option, .dragCopy),
                                         ("beside the notes", other, [], .arrow), ("Command beside the notes", CGPoint(x: other.x, y: other.y - row()), .command, .crosshair)] as [(String, CGPoint, NSEvent.ModifierFlags, NSCursor)] {
            await drag(empty, at, keys); let c = NSCursor.current
            check("pointer \(what)", c == wanted, c == wanted ? "" : "\(c)")
            if studio.notes != all { studio.undo() }
            studio.selection = []; await wait(0.2)
        }
        await drag(empty, place(b)); let hand = NSCursor.current == .openHand; studio.editing = false; await wait(0.2)
        check("the pointer is an arrow after edit mode", hand && NSCursor.current == .arrow)
        studio.editing = true; await wait(0.3)

        // A frame around everything between 1 and 4 s.
        let h = view.bounds.height - 3, x1 = PianoRoll.gutter + 1 * studio.zoom, x2 = PianoRoll.gutter + 4 * studio.zoom
        await drag(CGPoint(x: x1, y: PianoRoll.ruler + 3), CGPoint(x: x2, y: h)) { await picture("frame") }
        let wanted = Set(all.filter { $0.start < 4 && $0.end - 1 / studio.zoom > 1 }.map(\.id)), got = studio.selection
        check("a frame picks what is in it", got.count > 1 && got.symmetricDifference(wanted).count <= 1, "\(got.count) of \(wanted.count)")
        if let c = free.first(where: { got.contains($0.id) }) {
            p = place(c)
            await drag(p, CGPoint(x: p.x, y: p.y - row())) { await picture("carried") }
            check("several move together", all.allSatisfy { note($0.id).pitch == $0.pitch + (got.contains($0.id) ? 1 : 0) } && studio.selection == got)
            studio.undo()
        }
        studio.delete(studio.selection)
        check("deleting several", studio.notes.count == all.count - got.count && studio.selection.isEmpty, "\(studio.notes.count) of \(all.count)")
        studio.undo(); check("one undo brings them back", studio.notes == all)

        studio.selection = [a.id]; studio.quantize()
        func off(_ n: Note) -> Double { let s = tempo.beats(at: n.start) / studio.grid; return abs(s - s.rounded()) }
        check("Quantize lines up the picked note", off(note(a.id)) < 1e-6 && all.allSatisfy { $0.id == a.id || note($0.id) == $0 }, "\(a.start) to \(note(a.id).start)")
        studio.selection = []; studio.quantize()
        let far = zip(all.map(\.id), all).compactMap { id, n in studio.notes.first { $0.id == id }.map { abs($0.start - n.start) } }.max() ?? 0
        check("Quantize All", studio.notes.allSatisfy { off($0) < 1e-6 }, "\(studio.notes.count) of \(all.count) notes, moved at most \(far) s")
        await picture("quantized")
        let mine = studio.notes
        studio.source = .bass; await finish(); check("another choice", studio.notes != mine && !studio.canUndo)
        studio.source = .both; await finish(); check("corrections are still there after looking at another choice", studio.notes == mine && studio.canUndo)
        studio.undo(); studio.undo(); check("and can be undone", studio.notes == all && !studio.canUndo)
        w.makeFirstResponder(w.firstResponder); _ = w.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil); await wait(0.2)
        say("     Command-A picked \(studio.selection.count) of \(all.count)")
        studio.editing = false
        check("done", studio.selection.isEmpty)
        studio.tidyRhythm = true; let lined = studio.shownNotes; studio.editing = true
        check("lined up notes stay where they are", studio.notes == lined && !studio.tidyRhythm)
        studio.editing = false
        w.setContentSize(NSSize(width: 940, height: 620)); studio.editing = true; await picture("edit-small")
        func lowestInView() -> (Bool, String) { let y = place(studio.shownNotes.min { $0.pitch < $1.pitch }!).y + row() / 2; return (y <= view.bounds.height, "it ends at \(y) of \(view.bounds.height)") }
        var low940 = lowestInView(); check("the lowest note is in view in the smallest window", low940.0, low940.1)
        UserDefaults.standard.set(true, forKey: "showGuitar"); await picture("edit-small-guitar")
        low940 = lowestInView(); check("and with the guitar neck", low940.0, low940.1)
        UserDefaults.standard.set(false, forKey: "showGuitar"); await wait(0.3)
        say("     keys go to \(w.firstResponder.map { "\(type(of: $0))" } ?? "nothing")")
        await key(w, "\u{1B}", 53); check("Escape leaves edit mode", !studio.editing)
        check("never took the focus", !NSApp.isActive)
    }

    /// The bar ruler, zooming and where bar 1 starts. Works while the app is hidden.
    static func bars(_ studio: Studio, _ song: URL) async {
        func check(_ what: String, _ ok: Bool, _ saw: String = "") { say("\(ok ? "ok  " : "FAIL") \(what) \(saw)") }
        await wait(1)
        guard let w = NSApp.windows.first(where: { ($0.contentView?.bounds.width ?? 0) > 500 }) else { say("FAIL no window"); return }
        func picture(_ name: String) async {
            for (n, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: a); await wait(0.4)
                guard let v = w.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: folder!.appendingPathComponent("\(name)-\(n).png"))
            }
        }
        studio.open(song)
        for _ in 0..<2400 where studio.stage == .working || studio.stage != .ready { await wait(0.025) }
        await wait(0.5)
        guard studio.stage == .ready, studio.notes.count > 6 else { say("FAIL no melody"); return }
        UserDefaults.standard.set(false, forKey: "showGuitar"); UserDefaults.standard.removeObject(forKey: "showBars")
        w.setContentSize(NSSize(width: 1180, height: 760)); await wait(0.5)
        guard let view = roll(in: w) else { say("FAIL no roll"); return }
        check("the width of the notes is known", abs(studio.rollWidth - (view.bounds.width - PianoRoll.gutter)) < 1, "\(studio.rollWidth) of \(view.bounds.width)")
        /// No label is cut at an edge or runs into the next one.
        func labels(_ what: String) {
            let l = PianoRoll.labels.sorted { $0.minX < $1.minX }
            check("labels are whole and apart: \(what)", !l.isEmpty && l.allSatisfy { $0.minX >= PianoRoll.gutter && $0.maxX <= view.bounds.width } && zip(l, l.dropFirst()).allSatisfy { $1.minX - $0.maxX >= 3 },
                  "\(l.count), closest \(zip(l, l.dropFirst()).map { $1.minX - $0.maxX }.min() ?? 0)")
        }
        await picture("bars-start")
        // Some notes from the middle, a bit into a bar so that labels meet both edges.
        let some = studio.notes[studio.notes.count / 2].start
        for z in [90.0, 25, 4, 260, 800] {
            studio.zoom(to: z); studio.scroll = z == 4 ? 0 : max(0, some - 60 / z); await wait(0.2)
            await picture("bars-\(Int(z))")
            for s in 0..<12 { studio.scroll += 5 / z; await wait(0.03); if s % 4 == 3 { labels("zoom \(Int(z)), \((s + 1) * 5) points on") } }
        }
        studio.zoom(to: 5000); check("zoom has an end", studio.zoom == Studio.zooms.upperBound)
        studio.zoom(to: 0); check("and another", studio.zoom == Studio.zooms.lowerBound)
        studio.zoom(to: 90); await wait(0.2)

        // The place under the mouse, or the playhead, stays where it is.
        let middle = studio.duration / 2
        /// Brings the middle of the song into view, a quarter from the left, with the playhead there.
        func show(_ zoom: Double) async {
            studio.zoom(to: zoom); studio.scroll = middle - studio.rollWidth / zoom / 4; studio.seek(to: middle); await wait(0.2)
        }
        await show(200)
        func at(_ t: Double) -> Double { (t - studio.scroll) * studio.zoom }
        let x = at(middle); studio.zoom(to: 400); await wait(0.2)
        check("the playhead stays in place while zooming", abs(at(middle) - x) < 1 && x > 0 && x < studio.rollWidth, "\(x) and \(at(middle))")
        let p = CGPoint(x: PianoRoll.gutter + 300, y: 200), t = studio.scroll + 300 / studio.zoom
        let mouse = view.convert(p, to: nil)
        for (what, e) in [("Option-scroll", FakeScroll(w, mouse, -60, .option)), ("pinching", FakeScroll(w, mouse, 0, pinch: 0.3))] {
            let before = studio.zoom
            NSApp.sendEvent(e); await wait(0.2)
            check("\(what) zooms around the mouse", abs(studio.zoom / before - (what == "pinching" ? 1.3 : exp(-0.4))) < 1e-6 && abs(at(t) - 300) < 0.01, "\(before) to \(studio.zoom), moved \(at(t) - 300) points")
        }
        let still = studio.zoom, edge = studio.scroll
        NSApp.sendEvent(FakeScroll(w, mouse, -60)); await wait(0.2)
        check("scrolling alone doesn't zoom", studio.zoom == still && abs(studio.scroll - edge - 60 / still) < 1e-6)

        // Each picture drawn while the slider moves must have the left edge that belongs to its zoom.
        func sliders(_ v: NSView) -> [NSSlider] { (v as? NSSlider).map { [$0] } ?? v.subviews.flatMap(sliders) }
        // The upper one: the other is the balance in the play bar.
        guard let slider = w.contentView.map(sliders)?.max(by: { $0.convert($0.bounds, to: nil).midY < $1.convert($1.bounds, to: nil).midY }) else { say("FAIL no zoom slider"); return }
        /// SwiftUI has its own numbers in the slider, so it's moved to a part of its length.
        func drag(_ v: Double) {
            let part = (v - log(Studio.zooms.lowerBound)) / log(Studio.zooms.upperBound / Studio.zooms.lowerBound)
            slider.doubleValue = slider.minValue + part * (slider.maxValue - slider.minValue); slider.sendAction(slider.action, to: slider.target)
        }
        studio.zoom(to: 90); drag(log(300)); await wait(0.1)
        guard abs(studio.zoom - 300) < 1 else { say("FAIL the slider zooms \(studio.zoom), from \(slider.minValue) to \(slider.maxValue)"); return }
        let pulse = Pulse()
        func sweep(_ what: String, _ to: [Double]) async {
            var edges: [Double: Double] = [studio.zoom: studio.scroll], from = log(studio.zoom)
            PianoRoll.drawn = []; _ = pulse.take()
            var worst = 0, place = ""
            for end in to.map({ log($0) }) {
                for i in 1...40 {
                    drag(from + (end - from) * Double(i) / 40)
                    edges[studio.zoom] = studio.scroll
                    await wait(0.016)
                    let ms = pulse.take(); if ms > worst { (worst, place) = (ms, "at zoom \(Int(studio.zoom)), step \(i)") }
                }
                from = end
            }
            let freeze = worst, drawn = PianoRoll.drawn, span = { (z: Double) in studio.rollWidth / z }
            // While playing, the page may also turn: then the playhead is near the left.
            let wrong = drawn.filter { d in !(edges[d.zoom].map { abs($0 - d.left) * d.zoom < 1 } ?? false) && !(studio.playing && abs(d.now - d.left - span(d.zoom) * 0.12) * d.zoom < 5) }
            let lost = drawn.filter { $0.now < $0.left - 1e-6 || $0.now > $0.left + span($0.zoom) }
            check("\(what): no picture jumps", drawn.count > 40 * to.count / 2 && wrong.isEmpty, "\(wrong.count) of \(drawn.count) wrong, worst by \(wrong.map { d in abs((edges[d.zoom] ?? d.left) - d.left) * d.zoom }.max() ?? 0) points")
            check("\(what): the playhead stays in view", lost.isEmpty, "\(lost.count) of \(drawn.count) without it")
            check("\(what): no long freeze", freeze < 100, "\(freeze) ms \(place)")
        }
        await show(200)
        // The Mac slows down the timers of a hidden app that makes no sound, which would count as a freeze.
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "measuring")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        await sweep("zooming", [800, 4, 200])
        await sweep("zooming again", [800, 4, 200])
        studio.togglePlay(); await wait(0.3)
        await sweep("zooming while playing", [800, 4, 200])
        // The whole song, playing.
        studio.zoom(to: 4); await wait(0.3); PianoRoll.drawn = []; _ = pulse.take(); await wait(2)
        let freeze = pulse.take(), frames = PianoRoll.drawn.count
        check("the whole song plays smoothly at the smallest zoom", studio.playing && freeze < 50 && frames > 50, "\(frames) pictures in 2 s, longest freeze \(freeze) ms, \(studio.duration) s, \(studio.notes.count) notes")
        studio.togglePlay()

        // What a right click offers. The menu itself would come in front, so only its choices are tried.
        await show(200)
        guard let choices = (view as? MouseCatcher.Catcher)?.choices else { say("FAIL no choices"); return }
        let on = CGPoint(x: PianoRoll.gutter + 250, y: 10), was = studio.tempo
        check("the ruler has a menu", choices(on)?.map(\.0) == ["Bar 1 Starts Here", "Show Time"], "\(choices(on)?.map(\.0) ?? [])")
        check("the notes and the piano have none", choices(CGPoint(x: on.x, y: PianoRoll.ruler + 1)) == nil && choices(CGPoint(x: on.x, y: 200)) == nil && choices(CGPoint(x: 20, y: 10)) == nil && choices(CGPoint(x: 20, y: 200)) == nil)
        let here = studio.scroll + 250 / studio.zoom
        choices(on)?[0].1(); await wait(0.2)
        check("bar 1 starts where the ruler was clicked", abs(studio.tempo.firstBeat - here) <= was.beat / 8 + 1e-6, "\(studio.tempo.firstBeat) for \(here)")
        studio.tempo = was
        choices(on)?[1].1(); await wait(0.2)
        check("the menu switches to the time and back", UserDefaults.standard.object(forKey: "showBars") as? Bool == false && (view as? MouseCatcher.Catcher)?.choices?(on)?.last?.0 == "Show Bars")
        UserDefaults.standard.removeObject(forKey: "showBars"); await wait(0.2)

        // Bar 1.
        studio.zoom(to: 90); studio.seek(to: 0); await wait(0.2)
        let old = studio.tempo, start = studio.notes[2].start
        studio.startBarOne(at: start); await wait(0.2)
        check("bar 1 starts there", abs(studio.tempo.firstBeat - start) <= old.beat / 8 + 1e-6 && studio.tempo.bpm == old.bpm, "\(studio.tempo.firstBeat) for \(start)")
        let s = (studio.tempo.firstBeat - old.firstBeat) / old.beat * 4
        check("the beat grid stays", abs(s - s.rounded()) < 1e-6)
        studio.startBarOne(at: -5); check("not before the start", studio.tempo.firstBeat > -old.beat); studio.tempo = old
        studio.zoom(to: 300); studio.editing = true; await wait(0.3); await picture("bars-edit"); studio.editing = false
        studio.zoom(to: 90); studio.scroll = 0; studio.loop = 2...6; await wait(0.2); await picture("bars-repeat"); studio.loop = nil
        UserDefaults.standard.set(false, forKey: "showBars"); await picture("time"); labels("time")
        UserDefaults.standard.removeObject(forKey: "showBars")
        // A row that wraps to a second line takes height from the notes.
        for editing in [false, true] {
            studio.editing = editing; studio.selected = nil
            w.setContentSize(NSSize(width: 1180, height: 620)); await wait(0.4); let wide = view.bounds.height
            w.setContentSize(NSSize(width: 940, height: 620)); await wait(0.4)
            check("nothing wraps at 940\(editing ? " while editing" : "")", abs(view.bounds.height - wide) < 1, "\(view.bounds.height) of \(wide)")
            await picture(editing ? "bars-small-edit" : "bars-small")
        }
        studio.editing = false
        check("never took the focus", !NSApp.isActive)
    }

    static func run(_ studio: Studio, _ file: URL?) async {
        studio.player.mute()
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--choices"), let file { await choices(studio, file, URL(fileURLWithPath: a[i + 1])); NSApp.terminate(nil); return }
        if let i = a.firstIndex(of: "--times") { await times(studio, a[i + 1]); NSApp.terminate(nil); return }
        if let i = a.firstIndex(of: "--fresh"), let file { await fresh(studio, file, URL(fileURLWithPath: a[i + 1])); NSApp.terminate(nil); return }
        if let i = a.firstIndex(of: "--range"), let file { await range(studio, file, a[(i + 1)...].map { URL(fileURLWithPath: $0) }); NSApp.terminate(nil); return }
        if a.contains("--editing"), let file { await editing(studio, file); NSApp.terminate(nil); return }
        if a.contains("--muting"), let file { await muting(studio, file); NSApp.terminate(nil); return }
        if a.contains("--bars"), let file { await bars(studio, file); NSApp.terminate(nil); return }
        if let i = a.firstIndex(of: "--menus"), let file { await menus(studio, file, broken: i + 1 < a.count ? a[i + 1] : nil); NSApp.terminate(nil); return }
        if CommandLine.arguments.contains("--sounds"), let file { await sounds(studio, file); NSApp.terminate(nil); return }
        await wait(1)
        if a.contains("--mixed"), let file, let w = NSApp.windows.first(where: { ($0.contentView?.bounds.width ?? 0) > 500 }) {
            await mixed(studio, file, w, file.deletingPathExtension().lastPathComponent); exit(0)
        }
        guard let w = NSApp.windows.first(where: { $0.contentView != nil && $0.isVisible }) else { say("no window"); exit(1) }
        let tag = file?.deletingPathExtension().lastPathComponent ?? "start"
        func looks(_ name: String, _ window: NSWindow) async {
            for (n, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: a)
                await shot("\(tag)-\(name)-\(n)", window)
            }
        }
        guard let file else {
            await looks("start", w)
            w.setContentSize(NSSize(width: 940, height: 620))
            await shot("start-small", w)
            exit(0)
        }
        studio.open(file)
        await wait(0.3)
        await shot("\(tag)-working", w)
        while studio.stage == .working { await wait(0.1) }
        await wait(0.5)
        say("stage \(studio.stage), \(studio.notes.count) notes, \(studio.key.name), problem \(studio.problem ?? "none")")
        studio.selectNext(1); studio.selectNext(1); studio.selectNext(1)
        UserDefaults.standard.set(false, forKey: "showGuitar")
        await looks("piano", w)
        UserDefaults.standard.set(true, forKey: "showGuitar")
        await looks("guitar", w)
        UserDefaults.standard.set(false, forKey: "showGuitar")
        w.setContentSize(NSSize(width: 940, height: 620))
        await shot("\(tag)-small", w)
        w.setContentSize(NSSize(width: 1180, height: 760))
        await wait(0.3)

        let size = w.contentView!.bounds.size
        say("content \(size), focus \(String(describing: w.firstResponder.map { type(of: $0) }))")
        await key(w, " ", 49); let p0 = studio.player.position; await wait(0.8)
        say("space: playing \(studio.playing), moved \(studio.player.position - p0)")
        await shot("\(tag)-playing", w)
        await key(w, " ", 49); say("space again: playing \(studio.playing)")
        let s0 = studio.selected
        await key(w, "\u{F703}", 124); say("right: \(String(describing: s0)) -> \(String(describing: studio.selected))")
        await key(w, "\u{F702}", 123); say("left: -> \(String(describing: studio.selected))")
        func pitch() -> Int { studio.notes.first { $0.id == studio.selected }?.pitch ?? -1 }
        let before = pitch()
        await key(w, "\u{F700}", 126); say("up: \(before) -> \(pitch())")
        await key(w, "\u{F701}", 125); say("down: -> \(pitch())")
        let n0 = studio.notes.count
        await key(w, "\u{7F}", 51); say("delete: \(n0) -> \(studio.notes.count) notes")
        // An inactive app ignores the first click and may not refresh its menus.
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        for _ in 0..<30 where !NSApp.isActive { await wait(0.1) }
        await wait(0.3)
        say("active \(NSApp.isActive), key \(w.isKeyWindow)")
        for i in NSApp.mainMenu!.items.flatMap({ $0.submenu?.items ?? [] }) where ["z", "e", "o"].contains(i.keyEquivalent.lowercased()) {
            say("  menu item \(i.title) enabled \(i.isEnabled) action \(String(describing: i.action)) mods \(i.keyEquivalentModifierMask.rawValue)")
        }
        await key(w, "z", 6, .command); say("  soon: \(studio.notes.count)"); await wait(1); say("cmd-Z: -> \(studio.notes.count) notes, can undo \(studio.canUndo)")

        let top = size.height - w.contentLayoutRect.height
        // A note in the roll: same geometry as PianoRoll.
        studio.selected = nil
        let shown = studio.shownNotes
        var lo = shown.map(\.pitch).min()! - 2, hi = shown.map(\.pitch).max()! + 2
        while hi - lo < 16 { lo -= 1; hi += 1 }
        guard let roll = roll(in: w) else { say("no roll"); exit(1) }
        let r = roll.convert(roll.bounds, to: nil), rollTop = size.height - r.maxY, rollHeight = r.height
        let n = shown[2], row = PianoRoll.rowHeight(rollHeight, hi - lo + 1), left = PianoRoll.gutter
        await mouse(w, [CGPoint(x: left + (n.start + n.end) / 2 * 90, y: rollTop + 24 + (Double(hi - n.pitch) + 0.5) * row)])
        say("click on note \(n.id): selected \(String(describing: studio.selected)), position \(studio.player.position) (starts \(n.start))")
        await mouse(w, [CGPoint(x: left + 90, y: rollTop + 12), CGPoint(x: left + 180, y: rollTop + 12), CGPoint(x: left + 270, y: rollTop + 12)])
        say("drag on ruler 1 s to 3 s: loop \(String(describing: studio.loop))")
        await shot("\(tag)-loop", w)
        for _ in 0..<3 {
            NSApp.sendEvent(FakeScroll(w, CGPoint(x: size.width / 2, y: size.height / 2), -100))
            await wait(0.1)
        }
        await shot("\(tag)-scrolled", w)
        // Sliders follow the mouse in their own loop, so these events are queued.
        let knob = CGPoint(x: 1074, y: size.height - 579)
        for (t, x) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 30), (.leftMouseDragged, 60), (.leftMouseUp, 60)] {
            NSApp.postEvent(NSEvent.mouseEvent(with: t, location: CGPoint(x: knob.x + x, y: knob.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
        }
        await shot("\(tag)-zoomed", w)
        studio.loop = nil

        // Cancelling a new file must leave the old melody alone.
        let old = studio.notes, name = studio.recording?.name
        studio.open(file); await wait(0.25); say("reopening: \(studio.stage)"); studio.cancel(); await wait(1.5)
        say("cancelled: \(studio.stage), same melody \(studio.notes == old && studio.recording?.name == name), problem \(studio.problem ?? "none")")
        // The Recognition button sits at the right end of the top bar.
        let already = Set(NSApp.windows.map(\.windowNumber))
        await mouse(w, [CGPoint(x: size.width - 70, y: top + 22)])
        await wait(0.5)
        if let pop = NSApp.windows.first(where: { $0.isVisible && !already.contains($0.windowNumber) }) {
            await looks("recognition", pop)
            pop.close()
        } else { say("popover didn't open") }
        await wait(0.5)

        try? studio.midi.write(to: folder!.appendingPathComponent(tag + ".mid"))
        for i in studio.library.picks.flatMap(\.items).prefix(8) { studio.choose(i) }
        await wait(1.5)
        say("instrument after quick changes: \(studio.instrument.name), loading \(studio.loadingInstrument)")
        exit(0)
    }
}
#endif
