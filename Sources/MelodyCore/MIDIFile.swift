import Foundation

public enum MIDIFile {
    static let ticks = 480

    /// A standard MIDI file, ready for GarageBand and other music apps. A bass line gets a track of its own.
    public static func data(notes: [Note], tempo: Tempo, key: Key?, name: String, program: UInt8 = 0, bassProgram: UInt8 = 33) -> Data {
        let bass = notes.filter(\.isBass), melody = notes.filter { !$0.isBass }
        var tracks: [[UInt8]] = []
        // The file starts at bar 1, or whole bars earlier when there are notes before it (more than a tenth of a beat). So its bars are those of the bar ruler.
        let first = notes.map(\.start).min() ?? tempo.firstBeat
        let origin = tempo.time(atBeat: min(0, 4 * floor(tempo.beats(at: first) / 4 + 0.025)))
        func tick(_ t: Double) -> Int { max(0, Int(((t - origin) / tempo.beat * Double(ticks)).rounded())) }

        func add(_ notes: [Note], _ name: String, _ program: UInt8, channel: UInt8) {
            var events: [(tick: Int, order: Int, bytes: [UInt8])] = []
            var name = name
            while name.utf8.count > 120 { name.removeLast() }       // never cut a letter in half
            let title = Array(name.utf8)
            events.append((0, 0, [0xFF, 0x03, UInt8(title.count)] + title))
            if tracks.isEmpty {
                let us = Int((60_000_000 / tempo.bpm).rounded())
                events.append((0, 0, [0xFF, 0x51, 3, UInt8(us >> 16 & 255), UInt8(us >> 8 & 255), UInt8(us & 255)]))
                events.append((0, 0, [0xFF, 0x58, 4, 4, 2, 24, 8]))
                if let key, let signature = signature(of: key) {
                    events.append((0, 0, [0xFF, 0x59, 2, UInt8(bitPattern: Int8(signature.sharps)), signature.minor ? 1 : 0]))
                }
            }
            events.append((0, 0, [0xC0 | channel, program & 127]))
            for n in notes where (0...127).contains(n.pitch) {
                let on = tick(n.start), off = max(on + 1, tick(n.end))
                let velocity = UInt8(max(1, min(127, Int(n.level * 110))))
                events.append((on, 2, [0x90 | channel, UInt8(n.pitch), velocity]))
                events.append((off, 1, [0x80 | channel, UInt8(n.pitch), 0]))
            }
            events.sort { ($0.tick, $0.order) < ($1.tick, $1.order) }
            var track: [UInt8] = []
            var now = 0
            for e in events {
                track += variable(e.tick - now) + e.bytes
                now = e.tick
            }
            tracks.append(track + [0, 0xFF, 0x2F, 0])
        }
        add(melody, name, program, channel: 0)
        if !bass.isEmpty { add(bass, "Bass", bassProgram, channel: 1) }

        var d = Data("MThd".utf8)
        // Kind 0 has one track, kind 1 several that play together.
        d.append(contentsOf: [0, 0, 0, 6, 0, tracks.count > 1 ? 1 : 0, 0, UInt8(tracks.count), UInt8(ticks >> 8), UInt8(ticks & 255)])
        for track in tracks {
            d.append(contentsOf: Array("MTrk".utf8))
            let n = track.count
            d.append(contentsOf: [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)])
            d.append(contentsOf: track)
        }
        return d
    }

    static func variable(_ v: Int) -> [UInt8] {
        var bytes = [UInt8(v & 127)], v = v >> 7
        while v > 0 { bytes.insert(UInt8(v & 127) | 128, at: 0); v >>= 7 }
        return bytes
    }

    static func signature(of key: Key) -> (sharps: Int, minor: Bool)? {
        let minor: Bool
        switch key.scale {
        case .major, .majorPentatonic: minor = false
        case .minor, .harmonicMinor, .minorPentatonic, .blues: minor = true
        default: return nil
        }
        let relativeMajor = (key.tonic + (minor ? 3 : 0)) % 12
        var fifths = (relativeMajor * 7) % 12
        if fifths > 6 { fifths -= 12 }
        return (fifths, minor)
    }
}
