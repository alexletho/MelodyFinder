import MelodyCore
import SwiftUI

/// The bass has its own color. A bit darker than the system's green, for the white names on it.
let bassColor = Color(red: 0.13, green: 0.58, blue: 0.36)
func color(ofBass isBass: Bool) -> Color { isBass ? bassColor : .accentColor }

/// The melody over time: higher notes are higher, longer notes are longer. A piano on the left shows which keys to press.
struct PianoRoll: View {
    @EnvironmentObject var studio: Studio
    /// What is in view. A new zoom and a new left edge are drawn together.
    @ObservedObject var part: Studio.Part
    private var zoom: Double { part.zoom }
    private var scroll: Double { get { part.scroll } nonmutating set { studio.scroll = newValue } }
    @State private var dragStart: Double?
    @State private var follow = true
    /// While dragging over notes with the right button: whether they are being muted or brought back.
    @State private var muting: Bool?
    /// In edit mode: what is being dragged.
    @State private var held: Held?
    @State private var heldFrom = CGPoint.zero
    @Environment(\.colorScheme) private var scheme
    /// The ruler counts in bars and beats, not in minutes and seconds.
    @AppStorage("showBars") private var bars = true

    /// Width of the piano and of its black keys, and height of the time ruler.
    static let gutter = 76.0, blackWidth = 46.0, ruler = 24.0
    /// Notes on their way to another place. They really move when the mouse is let go.
    private struct Carried { var note: Note, ids: Set<Int>, isCopy: Bool, semitones = 0, seconds = 0.0 }
    /// Notes whose ends or starts are being moved.
    private struct Stretched { var note: Note, atEnd: Bool, ids: Set<Int>, seconds = 0.0 }
    /// The frame that picks all notes in it.
    private struct Band { var from: CGPoint, to: CGPoint, before: Set<Int>
        var rect: CGRect { CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y)) }
    }

    private enum Held { case carried(Carried), stretched(Stretched), drawn(Note), band(Band) }

    /// All rows fit, also those of a melody and a bass in a small window. Only an extreme range goes on below the edge.
    static func rowHeight(_ height: Double, _ rows: Int) -> Double { max(3, (height - ruler) / Double(rows)) }

    private var gutter: Double { Self.gutter }
    private var ruler: Double { Self.ruler }
    private static func isBlack(_ p: Int) -> Bool { [1, 3, 6, 8, 10].contains(p % 12) }

    var body: some View {
        GeometryReader { geo in
            let notes = studio.shownNotes
            let range = pitches(notes)
            let row = Self.rowHeight(geo.size.height, range.count)
            TimelineView(.animation(paused: !studio.playing)) { _ in
                let now = studio.player.position
                let left = leftEdge(now, width: geo.size.width)
                Canvas { g, size in draw(g, size, notes, range, row, now, left) }
                    .onChange(of: left) { _, v in if studio.playing { scroll = v } }
            }
            .contentShape(Rectangle())
            .gesture(drag(range, row, geo.size))
            .onContinuousHover { if case .active(let p) = $0 { showCursor(at: p, range, row) } else if studio.editing { NSCursor.arrow.set() } }
            .background(MouseCatcher(onScroll: { dx in
                follow = false
                scroll = clamp(scroll - dx / zoom, geo.size.width)
            }, onRightButton: { point, isFirst in
                if isFirst { muting = nil }
                guard point.x > gutter, point.y > ruler, let n = note(at: point, range, row) else { return }
                if let muting { studio.setMuted(muting, n.id, first: false) } else if isFirst {
                    muting = !studio.muted.contains(n.id)
                    studio.toggleMute(n)
                }
            }, onKeys: { showCursor(at: $0, range, row) }, onZoom: { factor, point in
                studio.zoom(to: zoom * factor, around: point.x > gutter ? time(at: point) : nil)
            }, menu: { point in
                guard point.x > gutter, point.y <= ruler else { return nil }
                let t = time(at: point)
                return [("Bar 1 Starts Here", { studio.startBarOne(at: t); bars = true }), (bars ? "Show Time" : "Show Bars", { bars.toggle() })]
            }))
            .onChange(of: geo.size.width, initial: true) { _, w in studio.rollWidth = max(1, w - gutter) }
            .onChange(of: studio.editing) { _, on in if !on { NSCursor.arrow.set() } }
            .onDisappear { if studio.editing { NSCursor.arrow.set() } }
            .onChange(of: studio.playing) { _, on in if on { follow = true } }
            .onChange(of: studio.selected) { _, id in reveal(id, geo.size.width) }
            .onChange(of: studio.recording?.name) { scroll = 0 }
        }
        .accessibilityElement()
        .accessibilityLabel("Melody")
        .accessibilityValue(studio.shownNotes.prefix(200).map { fullNoteName($0.pitch, flats: studio.key.usesFlats) }.joined(separator: ", "))
    }

    private func pitches(_ notes: [Note]) -> ClosedRange<Int> {
        guard let lo = notes.map(\.pitch).min(), let hi = notes.map(\.pitch).max() else { return 55...79 }
        var a = lo - 2, b = hi + 2
        while b - a < 16 { a -= 1; b += 1 }
        return a...b
    }

    private func clamp(_ t: Double, _ width: Double) -> Double {
        max(0, min(t, max(0, studio.duration - (width - gutter) / zoom + 1)))
    }

    private func leftEdge(_ now: Double, width: Double) -> Double {
        guard studio.playing, follow else { return scroll }
        let span = (width - gutter) / zoom
        // Turn the page when the playhead nears the right side.
        if now < scroll || now > scroll + span * 0.85 { return clamp(now - span * 0.12, width) }
        return scroll
    }

    private func reveal(_ id: Int?, _ width: Double) {
        guard let n = studio.shownNotes.first(where: { $0.id == id }) else { return }
        let span = (width - gutter) / zoom
        if n.start < scroll || n.end > scroll + span { scroll = clamp(n.start - span * 0.3, width) }
    }

    private func drag(_ range: ClosedRange<Int>, _ row: Double, _ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard v.startLocation.x > gutter else { return }
                if v.startLocation.y >= ruler { if studio.editing { edit(v, range, row) }; return }
                let a = scroll + (v.startLocation.x - gutter) / zoom, b = scroll + (v.location.x - gutter) / zoom
                if abs(b - a) * zoom > 8 { studio.loop = max(0, min(a, b))...min(studio.duration, max(a, b, 0.1)) }
            }
            .onEnded { v in
                if letGo() {
                    if CGRect(origin: .zero, size: size).contains(v.location) { showCursor(at: v.location, range, row) } else { NSCursor.arrow.set() }
                    return
                }
                guard hypot(v.translation.width, v.translation.height) < 4 else {
                    if let l = studio.loop, v.startLocation.y < ruler {
                        if l.upperBound - l.lowerBound < 0.3 { studio.loop = nil } else { studio.seek(to: l.lowerBound) }
                    }
                    return
                }
                let t = scroll + (v.location.x - gutter) / zoom
                let p = range.upperBound - Int((v.location.y - ruler) / row)
                if v.location.x < gutter { studio.player.preview(p); return }
                if v.location.y > ruler, let n = note(at: v.location, range, row) {
                    if studio.editing, Self.keys.contains(.shift) { studio.selection.formSymmetricDifference([n.id]) } else { studio.select(n) }
                } else if studio.editing, Self.keys.contains(.shift), v.location.y > ruler {
                    return
                } else {
                    studio.selected = nil
                    studio.seek(to: max(0, t))
                }
            }
    }

    #if TOUR
    /// The keys held down can't be faked, so the Tour says here which ones are.
    static var keys: NSEvent.ModifierFlags = []
    /// Every picture that was drawn: how far zoomed in, the left edge and the playhead.
    static var drawn: [(zoom: Double, left: Double, now: Double)] = []
    /// The labels on the ruler in the last of them.
    static var labels: [CGRect] = []
    #else
    private static var keys: NSEvent.ModifierFlags { NSEvent.modifierFlags }
    #endif

    /// In edit mode. Dragging a note moves it, with all others that are picked, and with Option a copy of them. Dragging the end
    /// or the start of a note stretches it. Dragging from an empty place picks what is in the frame, and with Command it adds a note.
    private func edit(_ v: DragGesture.Value, _ range: ClosedRange<Int>, _ row: Double) {
        let dx = v.translation.width, dy = v.translation.height, tempo = studio.tempo, grid = studio.grid
        // The end of the last drag was never told, for example because another window came in front.
        if held != nil, heldFrom != v.startLocation { held = nil }
        if held == nil {
            let hit = note(at: v.startLocation, range, row), wantsCopy = Self.keys.contains(.option)
            if Self.keys.contains(.command), hit == nil {
                // At once, so that a click is enough.
                guard let n = studio.newNote(pitch(at: v.startLocation, range, row), at: time(at: v.startLocation)) else { return }
                held = .drawn(n)
                if !studio.playing { studio.player.preview(n.pitch, bass: n.isBass) }
            } else {
                guard hypot(dx, dy) >= 4 else { return }
                func pick(_ n: Note) -> Set<Int> {
                    if !studio.selection.contains(n.id) { studio.selection = Self.keys.contains(.shift) ? studio.selection.union([n.id]) : [n.id] }
                    return studio.selection
                }
                if !wantsCopy, let e = edge(at: v.startLocation, range, row) {
                    held = .stretched(Stretched(note: e.note, atEnd: e.atEnd, ids: pick(e.note)))
                } else if let hit {
                    held = .carried(Carried(note: hit, ids: pick(hit), isCopy: wantsCopy))
                } else {
                    held = .band(Band(from: v.startLocation, to: v.location, before: Self.keys.contains(.shift) ? studio.selection : []))
                }
            }
            heldFrom = v.startLocation
            follow = false      // the page must not turn while something is held
        }
        switch held {
        case .band(var b)?:
            b.to = CGPoint(x: max(gutter, v.location.x), y: max(ruler, v.location.y))
            held = .band(b)
            let inside = studio.shownNotes.filter { n in
                b.rect.intersects(CGRect(x: x(n.start), y: ruler + Double(range.upperBound - n.pitch) * row + 1, width: max(3, n.duration * zoom - 1), height: max(2, row - 2)))
            }
            let new = b.before.union(inside.map(\.id))
            if new != studio.selection { studio.selection = new }
        case .carried(var c)?:
            let some = studio.notes.filter { c.ids.contains($0.id) }
            guard let lo = some.map(\.pitch).min(), let hi = some.map(\.pitch).max(),
                  let first = some.map(\.start).min(), let last = some.map(\.end).max() else { return }
            let steps = max(max(21, range.lowerBound) - lo, min(min(108, range.upperBound) - hi, -Int((dy / row).rounded())))
            var seconds = 0.0
            // Up or down only, unless it's clearly dragged sideways too.
            if abs(dx) >= 6 {
                seconds = tempo.snapped(c.note.start + dx / zoom, grid: grid) - c.note.start
                seconds = max(-first, min(max(0, studio.duration - last), seconds))
            }
            if steps != c.semitones, !studio.playing { studio.player.preview(c.note.pitch + steps, bass: c.note.isBass) }
            (c.semitones, c.seconds) = (steps, seconds)
            held = .carried(c)
        case .stretched(var s)?:
            let n = s.note, least = grid > 0 ? grid * tempo.beat : 0.05
            if s.atEnd {
                var end = tempo.snapped(n.end + dx / zoom, grid: grid)
                if end < n.start + least / 2 { end = min(n.end, tempo.snapped(n.start + least, grid: grid)) }
                s.seconds = end - n.end
            } else {
                var start = tempo.snapped(n.start + dx / zoom, grid: grid)
                if start > n.end - least / 2 { start = max(n.start, tempo.snapped(n.end - least, grid: grid)) }
                s.seconds = start - n.start
            }
            held = .stretched(s)
        case .drawn(var n)?:
            guard dx >= 4 else { return }
            n.end = min(studio.duration, max(n.start + (grid > 0 ? grid * tempo.beat : 0.05), tempo.snapped(time(at: v.location), grid: grid)))
            held = .drawn(n)
        case nil: break
        }
    }

    /// The mouse was let go. Now the notes really change. False when nothing was held.
    private func letGo() -> Bool {
        defer { held = nil }
        switch held {
        case .carried(let c)?:
            if c.isCopy { studio.copy(c.ids, by: c.semitones, seconds: c.seconds) } else { studio.move(c.ids, by: c.semitones, seconds: c.seconds) }
        case .stretched(let s)?: studio.stretch(s.ids, start: s.atEnd ? 0 : s.seconds, end: s.atEnd ? s.seconds : 0)
        case .drawn(let n)?: studio.add(n)
        case .band?: break
        case nil: return false
        }
        return true
    }

    /// The notes as they look while some of them are held.
    private func whileHeld(_ notes: [Note]) -> [Note] {
        switch held {
        case .carried(let c)?:
            let moved = notes.filter { c.ids.contains($0.id) }.map { n in
                var n = n
                n.pitch += c.semitones
                n.start += c.seconds
                n.end += c.seconds
                return n
            }
            return (c.isCopy ? notes : notes.filter { !c.ids.contains($0.id) }) + moved
        case .stretched(let s)?: return notes.stretching(s.ids, start: s.atEnd ? 0 : s.seconds, end: s.atEnd ? s.seconds : 0, duration: studio.duration)
        case .drawn(let n)?: return notes + [n]
        case .band?, nil: return notes
        }
    }

    private func x(_ t: Double) -> Double { gutter + (t - scroll) * zoom }
    private func time(at point: CGPoint) -> Double { scroll + (point.x - gutter) / zoom }
    private func pitch(at point: CGPoint, _ range: ClosedRange<Int>, _ row: Double) -> Int { range.upperBound - Int((point.y - ruler) / row) }

    /// The start or the end of a note under the mouse. It reaches a bit outside the note, so that short ones can still be moved.
    private func edge(at point: CGPoint, _ range: ClosedRange<Int>, _ row: Double) -> (note: Note, atEnd: Bool)? {
        let p = pitch(at: point, range, row), notes = studio.shownNotes.filter { $0.pitch == p }
        if let n = notes.last(where: { x($0.start) <= point.x && point.x <= x($0.end) }) {
            let reach = min(6, n.duration * zoom / 4)
            return point.x >= x(n.end) - reach ? (n, true) : point.x <= x(n.start) + reach ? (n, false) : nil
        }
        let ends = notes.flatMap { [(note: $0, atEnd: true, away: abs(x($0.end) - point.x)), (note: $0, atEnd: false, away: abs(x($0.start) - point.x))] }
        return ends.filter { $0.away <= 5 }.min { $0.away < $1.away }.map { ($0.note, $0.atEnd) }
    }

    /// Shows what the mouse would do here.
    private func showCursor(at p: CGPoint, _ range: ClosedRange<Int>, _ row: Double) {
        guard studio.editing, held == nil else { return }
        let hit = p.x > gutter && p.y > ruler ? note(at: p, range, row) : nil
        if p.x <= gutter || p.y <= ruler { NSCursor.arrow.set() }
        else if Self.keys.contains(.command), hit == nil { NSCursor.crosshair.set() }
        else if Self.keys.contains(.option), hit != nil { NSCursor.dragCopy.set() }
        else if !Self.keys.contains(.option), edge(at: p, range, row) != nil { NSCursor.resizeLeftRight.set() }
        else { (hit == nil ? NSCursor.arrow : .openHand).set() }
    }

    private func note(at point: CGPoint, _ range: ClosedRange<Int>, _ row: Double) -> Note? {
        let t = scroll + (point.x - gutter) / zoom, p = range.upperBound - Int((point.y - ruler) / row)
        return studio.shownNotes.last { $0.pitch == p && $0.start - 0.03 <= t && t <= $0.end + 0.03 }
    }

    private func draw(_ g: GraphicsContext, _ size: CGSize, _ notes: [Note], _ range: ClosedRange<Int>, _ row: Double, _ now: Double, _ left: Double) {
        #if TOUR
        Self.drawn.append((zoom, left, now))
        Self.labels = []
        #endif
        let key = studio.key, flats = key.usesFlats
        func x(_ t: Double) -> Double { gutter + (t - left) * zoom }
        func y(_ p: Int) -> Double { ruler + Double(range.upperBound - p) * row }

        // Each lane is light or dark like its key.
        let light = scheme == .dark ? Color.white.opacity(0.09) : .white, dark = scheme == .dark ? Color.black.opacity(0.22) : .black.opacity(0.10)
        for p in range {
            let r = CGRect(x: gutter, y: y(p), width: size.width - gutter, height: row)
            g.fill(Path(r), with: .color(Self.isBlack(p) ? dark : light))
            g.stroke(Path { $0.move(to: CGPoint(x: gutter, y: r.minY)); $0.addLine(to: CGPoint(x: size.width, y: r.minY)) },
                     with: .color(.primary.opacity(0.08)))
        }

        var body = g
        body.clip(to: Path(CGRect(x: gutter, y: 0, width: size.width - gutter, height: size.height)))

        // Beats and bars.
        let tempo = studio.tempo
        let end = left + (size.width - gutter) / zoom
        // Zoomed out only bars, then every fourth bar.
        let every = tempo.beat * zoom >= 14 ? 1 : tempo.beat * zoom >= 3 ? 4 : 16
        var b = Int(tempo.beats(at: left).rounded(.down))
        while tempo.time(atBeat: Double(b)) <= end {
            let bar = b % 4 == 0
            if b % every == 0 {
                let px = x(tempo.time(atBeat: Double(b)))
                body.stroke(Path { $0.move(to: CGPoint(x: px, y: ruler)); $0.addLine(to: CGPoint(x: px, y: size.height)) },
                            with: .color(.primary.opacity(bar ? 0.16 : 0.06)))
            }
            b += 1
        }
        // Between the beats: the grid while editing, otherwise sixteenths when there is room.
        let grid = studio.editing ? studio.grid : bars ? 0.25 : 0
        if grid > 0, grid < 1, tempo.beat * grid * zoom >= (studio.editing ? 7 : 18) {
            var s = Int((tempo.beats(at: left) / grid).rounded(.up))
            let whole = Int((1 / grid).rounded())
            while tempo.time(atBeat: Double(s) * grid) <= end {
                if s % whole != 0 {
                    let px = x(tempo.time(atBeat: Double(s) * grid))
                    body.stroke(Path { $0.move(to: CGPoint(x: px, y: ruler)); $0.addLine(to: CGPoint(x: px, y: size.height)) }, with: .color(.primary.opacity(0.05)))
                }
                s += 1
            }
        }

        if let l = studio.loop {
            body.fill(Path(CGRect(x: x(l.lowerBound), y: 0, width: (l.upperBound - l.lowerBound) * zoom, height: size.height)), with: .color(.accentColor.opacity(0.09)))
            body.fill(Path(roundedRect: CGRect(x: x(l.lowerBound), y: 3, width: (l.upperBound - l.lowerBound) * zoom, height: ruler - 6), cornerRadius: 4), with: .color(.accentColor.opacity(0.45)))
        }

        /// Only whole labels: half of "39" would be another number.
        func label(_ text: Text, _ px: Double, _ y: Double) {
            let text = body.resolve(text), r = CGRect(origin: CGPoint(x: px + 3, y: 0), size: text.measure(in: size))
            guard r.minX >= gutter, r.maxX <= size.width else { return }
            #if TOUR
            Self.labels.append(r)
            #endif
            body.draw(text, at: CGPoint(x: r.minX, y: y), anchor: .leading)
        }
        if bars {
            for m in Bars.marks(tempo, from: left - 3 / zoom, to: end, zoom: zoom) {
                let px = x(m.time), top = m.name != nil && m.kind == .bar ? 3 : m.kind == .sixteenth ? ruler - 4 : ruler - 7
                body.stroke(Path { $0.move(to: CGPoint(x: px, y: top)); $0.addLine(to: CGPoint(x: px, y: ruler)) }, with: .color(.primary.opacity(m.kind == .bar ? 0.4 : 0.25)))
                guard let name = m.name else { continue }
                label(Text(name).font(.system(size: 10, weight: m.kind == .bar ? .semibold : .regular)).monospacedDigit().foregroundStyle(m.kind == .bar ? .primary : .secondary), px, ruler / 2 - 2)
            }
        } else {
            // Seconds.
            let step = [1.0, 2, 5, 10, 30, 60].first { $0 * zoom > 55 } ?? 60
            var t = (left / step).rounded(.down) * step
            while t <= end {
                label(Text(clock(studio.offset + t)).font(.system(size: 10)).foregroundStyle(.secondary), x(t), ruler / 2)
                t += step
            }
        }

        for n in whileHeld(notes) where n.end > left && n.start < end {
            let r = CGRect(x: x(n.start), y: y(n.pitch) + 1, width: max(3, n.duration * zoom - 1), height: max(2, row - 2))
            let shape = Path(roundedRect: r, cornerRadius: min(5, row / 3))
            let isMuted = studio.muted.contains(n.id), isNow = studio.playing && !isMuted && n.start <= now && now < n.end
            let color: Color = key.contains(n.pitch) ? color(ofBass: n.isBass) : .orange
            if isMuted {
                body.fill(shape, with: .color(.secondary.opacity(0.12)))
                body.stroke(shape, with: .color(.secondary.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            } else {
                body.fill(shape, with: .color(color.opacity(isNow ? 1 : 0.45 + 0.4 * n.confidence)))
            }
            if isNow || studio.selection.contains(n.id) { body.stroke(shape, with: .color(.primary), style: StrokeStyle(lineWidth: 2, dash: isMuted ? [3, 2] : [])) }
            let name = noteName(n.pitch, flats: flats)
            if r.width > (name.count > 1 ? 27 : 19) && row >= 12 {
                body.draw(Text(name).font(.system(size: min(13, row - 3), weight: .semibold)).foregroundStyle(isMuted ? Color.secondary : .white),
                          at: CGPoint(x: r.minX + 5, y: r.midY), anchor: .leading)
            }
        }

        if case .band(let band)? = held {
            body.fill(Path(band.rect), with: .color(.accentColor.opacity(0.12)))
            body.stroke(Path(band.rect), with: .color(.accentColor), lineWidth: 1)
        }

        let px = x(now)
        body.stroke(Path { $0.move(to: CGPoint(x: px, y: 0)); $0.addLine(to: CGPoint(x: px, y: size.height)) }, with: .color(.red), lineWidth: 1.5)

        piano(g, range, row, y)
    }

    /// The keys, in line with the lanes. The notes that sound light up, and dots mark the scale (red: its home note).
    private func piano(_ g: GraphicsContext, _ range: ClosedRange<Int>, _ row: Double, _ y: (Int) -> Double) {
        let key = studio.key, lit = litKeys(studio), black = Self.blackWidth
        let top = y(range.upperBound), bottom = y(range.lowerBound) + row
        var keys = g
        keys.clip(to: Path(CGRect(x: 0, y: top, width: gutter, height: bottom - top)))
        keys.fill(Path(CGRect(x: 0, y: top, width: gutter, height: bottom - top)), with: .color(.white))
        for p in range where !Self.isBlack(p) {
            // A white key also reaches half behind the black keys beside it.
            let up = Self.isBlack(p + 1) ? row / 2 : 0, down = Self.isBlack(p - 1) ? row / 2 : 0
            if let c = lit[p] {
                keys.fill(Path(CGRect(x: 0, y: y(p) - up, width: gutter, height: row + up + down)), with: .color(c))
            }
            let edge = y(p) + row + down
            keys.stroke(Path { $0.move(to: CGPoint(x: 0, y: edge)); $0.addLine(to: CGPoint(x: gutter, y: edge)) }, with: .color(.black.opacity(0.35)), lineWidth: 0.7)
        }
        for p in range where Self.isBlack(p) {
            keys.fill(Path(roundedRect: CGRect(x: -3, y: y(p) + 0.5, width: black + 3, height: row - 1), cornerRadius: 2),
                      with: .color(lit[p] ?? Color(white: 0.12)))
        }
        for p in range {
            let isBlack = Self.isBlack(p), middle = y(p) + row / 2
            if key.scale != .chromatic, key.contains(p) {
                let home = key.degree(of: p) == 1, s = home ? 6.0 : 4.0
                keys.fill(Path(ellipseIn: CGRect(x: 7 - s / 2, y: middle - s / 2, width: s, height: s)), with: .color(home ? .red : .gray))
            }
            guard row >= 11 || p % 12 == 0 else { continue }
            keys.draw(Text(fullNoteName(p, flats: key.usesFlats)).font(.system(size: min(11, max(8, row - 2)), weight: key.degree(of: p) == 1 ? .bold : .regular))
                .foregroundStyle(isBlack || lit[p] != nil ? Color.white : .black.opacity(0.75)),
                at: CGPoint(x: isBlack ? black - 5 : gutter - 5, y: middle), anchor: .trailing)
        }
        g.stroke(Path { $0.move(to: CGPoint(x: gutter, y: top)); $0.addLine(to: CGPoint(x: gutter, y: bottom)) }, with: .color(.black.opacity(0.5)), lineWidth: 1)
    }
}

/// Two-finger scrolling and the right mouse button for the piano roll. Control-click counts as the right button, as everywhere on a Mac.
struct MouseCatcher: NSViewRepresentable {
    var onScroll: (Double) -> Void
    /// The place, from the top left, and whether the button was just pressed (otherwise it is being dragged).
    var onRightButton: (CGPoint, Bool) -> Void
    /// A key such as Command or Option went down or up while the mouse is here.
    var onKeys: (CGPoint) -> Void
    /// Pinching, or scrolling with Option: how many times larger, and where the mouse is.
    var onZoom: (Double, CGPoint) -> Void
    /// What a right click offers here, if it opens a menu.
    var menu: (CGPoint) -> [(String, () -> Void)]?

    final class Choice: NSMenuItem {
        private let run: () -> Void
        init(_ title: String, _ run: @escaping () -> Void) { self.run = run; super.init(title: title, action: #selector(chosen), keyEquivalent: ""); target = self }
        required init(coder: NSCoder) { fatalError("not used") }
        @objc private func chosen() { run() }
    }

    final class Catcher: NSView {
        var onScroll: ((Double) -> Void)?
        var onRightButton: ((CGPoint, Bool) -> Void)?
        var onKeys: ((CGPoint) -> Void)?
        var onZoom: ((Double, CGPoint) -> Void)?
        var choices: ((CGPoint) -> [(String, () -> Void)]?)?
        private var monitor: Any?
        private var dragging = false
        override var isFlipped: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            let all: NSEvent.EventTypeMask = [.scrollWheel, .rightMouseDown, .rightMouseDragged, .rightMouseUp, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged, .magnify]
            monitor = NSEvent.addLocalMonitorForEvents(matching: all) { [weak self] e in self?.handle(e) == true ? nil : e }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        /// True when the event was for the roll and nothing else should get it.
        private func handle(_ e: NSEvent) -> Bool {
            guard e.window === window, window?.attachedSheet == nil else { return false }
            if e.type == .flagsChanged {
                if let at = window?.mouseLocationOutsideOfEventStream, bounds.contains(convert(at, from: nil)) { onKeys?(convert(at, from: nil)) }
                return false
            }
            let p = convert(e.locationInWindow, from: nil), inside = bounds.contains(p)
            switch e.type {
            case .scrollWheel:
                guard inside else { return false }
                let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
                let points = Double(d) * (e.hasPreciseScrollingDeltas ? 1 : 12)
                if e.modifierFlags.contains(.option) { onZoom?(exp(points / 150), p) } else { onScroll?(points) }
                return true
            case .magnify:
                guard inside else { return false }
                onZoom?(max(0.2, 1 + Double(e.magnification)), p)
                return true
            case .rightMouseDown, .leftMouseDown:
                guard inside, e.type == .rightMouseDown || e.modifierFlags.contains(.control) else { return false }
                if let items = choices?(p) {
                    let menu = NSMenu()
                    for (title, run) in items { menu.addItem(Choice(title, run)) }
                    menu.popUp(positioning: nil, at: p, in: self)
                    return true
                }
                dragging = true
                onRightButton?(p, true)
                return true
            case .rightMouseDragged, .leftMouseDragged:
                guard dragging else { return false }
                if inside { onRightButton?(p, false) }
                return true
            default:
                defer { dragging = false }
                return dragging
            }
        }
    }

    func makeNSView(context: Context) -> Catcher { let v = Catcher(); updateNSView(v, context: context); return v }
    func updateNSView(_ v: Catcher, context: Context) { (v.onScroll, v.onRightButton, v.onKeys, v.onZoom, v.choices) = (onScroll, onRightButton, onKeys, onZoom, menu) }
}
