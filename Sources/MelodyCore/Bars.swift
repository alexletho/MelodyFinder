import Foundation

/// The bar ruler, with places written as in music apps: 5 is the start of bar 5, 5.2 its second beat, 5.2.3 the third sixteenth of that beat.
public enum Bars {
    public struct Mark: Equatable, Sendable {
        public var time: Double
        /// Only some marks have room for their name.
        public var name: String?
        public var kind: Kind
    }
    public enum Kind: Int, Sendable { case bar, beat, sixteenth }

    /// The name of a place, counted in sixteenths from the start of bar 1.
    public static func name(_ sixteenth: Int) -> String {
        let inBar = ((sixteenth % 16) + 16) % 16, bar = (sixteenth - inBar) / 16 + 1
        if inBar == 0 { return "\(bar)" }
        return inBar % 4 == 0 ? "\(bar).\(inBar / 4 + 1)" : "\(bar).\(inBar / 4 + 1).\(inBar % 4 + 1)"
    }

    /// The marks between two moments. The more points a second gets, the finer they are.
    public static func marks(_ tempo: Tempo, from: Double, to: Double, zoom: Double) -> [Mark] {
        let width = tempo.beat / 4 * zoom
        guard width > 0, to > from else { return [] }
        /// The finest step, in sixteenths, whose marks are far enough apart.
        func step(_ room: (Int) -> Double) -> Int {
            var s = 1
            while Double(s) * width < room(s), s < 1 << 16 { s *= 2 }
            return s
        }
        let named = step { $0 < 4 ? 48 : $0 < 16 ? 38 : 30 }, every = min(named, step { _ in 7 })
        var i = Int((tempo.beats(at: from) * 4 / Double(every)).rounded(.down)) * every
        var marks: [Mark] = []
        while true {
            let t = tempo.time(atBeat: Double(i) / 4)
            if t > to { return marks }
            marks.append(Mark(time: t, name: i % named == 0 ? name(i) : nil, kind: i % 16 == 0 ? .bar : i % 4 == 0 ? .beat : .sixteenth))
            i += every
        }
    }
}
