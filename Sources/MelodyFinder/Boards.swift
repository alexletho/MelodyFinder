import MelodyCore
import SwiftUI

/// A guitar neck in standard tuning. Every place where the note can be played is marked, the easiest one filled.
struct Fretboard: View {
    @EnvironmentObject var studio: Studio
    private static let strings = [64, 59, 55, 50, 45, 40]       // high E at the top
    private static let frets = 15

    var body: some View {
        GeometryReader { geo in
            let label = 26.0, w = (geo.size.width - label) / Double(Self.frets + 1), h = (geo.size.height - 14) / 6
            TimelineView(.animation(paused: !studio.playing)) { _ in
                let notes = litNotes(studio), lit = (notes.filter { !$0.isBass }.map(\.pitch).max() ?? notes.map(\.pitch).max())
                Canvas { g, size in
                    func center(_ s: Int, _ f: Int) -> CGPoint { CGPoint(x: label + (Double(f) + 0.5) * w, y: (Double(s) + 0.5) * h) }
                    for f in [3, 5, 7, 9, 12, 15] {
                        g.draw(Text("\(f)").font(.system(size: 10)).foregroundStyle(.secondary), at: CGPoint(x: center(0, f).x, y: size.height - 6))
                    }
                    for f in 1...(Self.frets + 1) {
                        let x = label + Double(f) * w
                        g.stroke(Path { $0.move(to: CGPoint(x: x, y: h / 2)); $0.addLine(to: CGPoint(x: x, y: h * 5.5)) },
                                 with: .color(.primary.opacity(f == 1 ? 0.8 : 0.25)), lineWidth: f == 1 ? 4 : 1)
                    }
                    let places = Self.strings.indices.filter { s in lit.map { (0...Self.frets).contains($0 - Self.strings[s]) } ?? false }
                    let easiest = places.min { Self.strings[$1] < Self.strings[$0] }
                    for (s, open) in Self.strings.enumerated() {
                        let y = (Double(s) + 0.5) * h
                        g.stroke(Path { $0.move(to: CGPoint(x: label, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                                 with: .color(.primary.opacity(0.5)), lineWidth: 0.8 + Double(s) * 0.25)
                        g.draw(Text(noteName(open)).font(.system(size: 11)).foregroundStyle(.secondary), at: CGPoint(x: 10, y: y))
                        for f in 0...Self.frets where studio.key.contains(open + f) && studio.key.scale != .chromatic {
                            let home = studio.key.degree(of: open + f) == 1, r = home ? 4.0 : 2.5, c = center(s, f)
                            g.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(home ? .red : .gray))
                        }
                        if let lit, places.contains(s) {
                            let c = center(s, lit - open), r = CGRect(x: c.x - 14, y: c.y - h / 2 + 0.5, width: 28, height: h - 1)
                            let shape = Path(roundedRect: r, cornerRadius: 6)
                            g.fill(shape, with: .color(s == easiest ? .accentColor : Color(nsColor: .windowBackgroundColor)))
                            g.stroke(shape, with: .color(.accentColor), lineWidth: 1.5)
                            g.draw(Text(noteName(lit, flats: studio.key.usesFlats)).font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(s == easiest ? Color.white : Color.primary), at: c)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { l in
                let s = max(0, min(5, Int(l.y / h))), f = max(0, min(Self.frets, Int((l.x - label) / w)))
                studio.player.preview(Self.strings[s] + f)
            }
        }
        .accessibilityElement().accessibilityLabel("Guitar neck")
    }
}

/// The notes to show as pressed: what plays now, or the picked note.
@MainActor func litNotes(_ studio: Studio) -> [Note] {
    studio.playing ? studio.notes(at: studio.player.position) : studio.shownNotes.filter { studio.selection.contains($0.id) }
}
@MainActor func litPitches(_ studio: Studio) -> Set<Int> { Set(litNotes(studio).map(\.pitch)) }
/// The keys to show as pressed, in the color of their line.
@MainActor func litKeys(_ studio: Studio) -> [Int: Color] {
    Dictionary(litNotes(studio).map { ($0.pitch, color(ofBass: $0.isBass)) }, uniquingKeysWith: { a, _ in a })
}
