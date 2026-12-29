// Developer tool: finds the melody from network output that was saved as raw 32-bit floats.
// usage: melodycheck track <dir> [sensitivity]   reads times, note, onset, contour
//        melodycheck band <dir> <sound.f32>            the same for a mix; sound is 22.05 kHz stereo, interleaved
//        melodycheck resample <in.f32> <ratio> <out.f32>
import Foundation
import MelodyCore

func floats(_ path: String) -> [Float] {
    let d = try! Data(contentsOf: URL(fileURLWithPath: path))
    return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
}
let a = CommandLine.arguments
switch a.count > 1 ? a[1] : "" {
case "track", "band":
    let map = PitchMap(times: floats(a[2] + "/times").map(Double.init), note: floats(a[2] + "/note"),
                       onset: floats(a[2] + "/onset"), contour: floats(a[2] + "/contour"))
    var o = MelodyTracker.Options()
    if let s = a.last.flatMap(Double.init) { o.sensitivity = s }
    let env = ProcessInfo.processInfo.environment
    if let v = env["LOW"].flatMap(Int.init) { o.lowestPitch = v }
    if let v = env["HIGH"].flatMap(Int.init) { o.highestPitch = v }
    var notes: [Note], loop: Double?
    if a[1] == "band" {
        let x = floats(a[3])
        let l = stride(from: 0, to: x.count, by: 2).map { x[$0] }, r = stride(from: 1, to: x.count, by: 2).map { x[$0] }
        let found = Arrangement(map: map, left: l, right: r, tuning: env["TUNING"].flatMap(Double.init) ?? 0)
        loop = found.loopLength
        notes = found.heard(ProcessInfo.processInfo.environment["PART"] ?? "", o)
    } else if a.count > 3, let limit = env["SILENCE"].flatMap(Double.init) {
        let sound = floats(a[3]), m = env["LIFT"] == nil ? map : map.liftingEmptyLows(in: sound)
        notes = MelodyTracker(options: o).notes(in: m.withoutSilence(sound, limit: limit))
        if env["JOIN"] != nil { notes = notes.joiningSwells(in: Rises(sound: sound)) }
    } else { notes = MelodyTracker(options: o).notes(in: map) }
    if env["SETTLE"] != nil { notes = notes.settled() }
    for n in notes { print(n.start, n.end, n.pitch, n.confidence) }
    let key = KeyFinder.detect(notes: notes, accompaniment: map.profile)
    let tempo = Rhythm.detect(map: map, notes: notes)
    print("#", key?.name ?? "-", tempo.bpm, tempo.firstBeat, "tuning", map.tuningOffset, "voices", map.voices, "loop", loop ?? 0)
case "resample":
    let out = resample(floats(a[2]), ratio: Double(a[3])!)
    out.withUnsafeBytes { try! Data($0).write(to: URL(fileURLWithPath: a[4])) }
default:
    print("usage: melodycheck track <dir> [sensitivity] | band <dir> <sound> | resample <in> <ratio> <out>")
}

extension Arrangement {
    func heard(_ part: String, _ o: MelodyTracker.Options) -> [Note] {
        part == "all" ? everyNote(options: o) : melody(options: o)
    }
}
