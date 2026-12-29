import XCTest
@testable import MelodyCore

final class CoreTests: XCTestCase {
    func line(_ pitches: [Int], length: Double = 0.5, confidence: Double = 0.8) -> [Note] {
        pitches.enumerated().map { Note(id: $0, pitch: $1, start: Double($0) * length, end: Double($0 + 1) * length, confidence: confidence) }
    }

    // MARK: names, keys, scales

    func testNames() {
        XCTAssertEqual(fullNoteName(60), "C4")
        XCTAssertEqual(fullNoteName(69), "A4")
        XCTAssertEqual(fullNoteName(21), "A0")
        XCTAssertEqual(noteName(61), "C♯")
        XCTAssertEqual(noteName(61, flats: true), "D♭")
    }

    func testFlatSpelling() {
        XCTAssertTrue(Key(tonic: 5, scale: .major).usesFlats)
        XCTAssertTrue(Key(tonic: 2, scale: .minor).usesFlats)       // D minor = F major
        XCTAssertTrue(Key(tonic: 7, scale: .dorian).usesFlats)      // G dorian = F major
        XCTAssertTrue(Key(tonic: 0, scale: .mixolydian).usesFlats)  // C mixolydian = F major
        XCTAssertFalse(Key(tonic: 7, scale: .major).usesFlats)
        XCTAssertFalse(Key(tonic: 4, scale: .minor).usesFlats)
    }

    func testDetectsKeys() {
        XCTAssertEqual(KeyFinder.detect(notes: line([60, 62, 64, 65, 67, 67, 69, 71, 72, 67, 64, 60])), Key(tonic: 0, scale: .major))
        XCTAssertEqual(KeyFinder.detect(notes: line([57, 60, 64, 62, 60, 59, 57, 64, 65, 64, 60, 57])), Key(tonic: 9, scale: .minor))
        XCTAssertNil(KeyFinder.detect(notes: []))
    }

    func testStrictFitMovesOnlyOutsideNotes() {
        let c = Key(tonic: 0, scale: .major)
        let fitted = c.fit(line([60, 61, 64, 66]), mode: .strict)
        XCTAssertEqual(fitted[0].pitch, 60)
        XCTAssertEqual(fitted[2].pitch, 64)
        XCTAssertTrue(fitted.allSatisfy { c.contains($0.pitch) })
        XCTAssertEqual(fitted[1].heardPitch, 61)
        XCTAssertEqual(c.fit(fitted, mode: .off).map(\.pitch), [60, 61, 64, 66])
    }

    func testGentleFitKeepsClearNotes() {
        let c = Key(tonic: 0, scale: .major)
        XCTAssertEqual(c.fit(line([60, 61], confidence: 0.9), mode: .gentle).map(\.pitch), [60, 61])
        XCTAssertNotEqual(c.fit(line([60, 61], confidence: 0.3), mode: .gentle)[1].pitch, 61)
    }

    // MARK: signal

    func testFFTRoundTripAndPeak() {
        let f = FFT(size: 256)
        var re = (0..<256).map { (i: Int) -> Float in Float(cos(Double.pi * 20 * Double(i) / 256)) }, im = [Float](repeating: 0, count: 256)
        let original = re
        f.transform(&re, &im)
        XCTAssertEqual(re[10], 128, accuracy: 0.01)
        XCTAssertEqual(re[11], 0, accuracy: 0.01)
        f.transform(&re, &im, inverse: true)
        for i in 0..<256 { XCTAssertEqual(re[i], original[i], accuracy: 1e-4) }
    }

    func testResampleKeepsPitchAndRemovesTooHighTones() {
        func tone(_ f: Double, _ rate: Double, _ n: Int) -> [Float] {
            let w: Double = 2 * Double.pi * f / rate
            return (0..<n).map { (i: Int) -> Float in Float(sin(w * Double(i))) }
        }
        let y = resample(tone(440, 44100, 44100), ratio: 0.5), want = tone(440, 22050, 22050)
        XCTAssertEqual(y.count, 22050)
        for i in 100..<21900 { XCTAssertEqual(y[i], want[i], accuracy: 0.01) }
        let alias = resample(tone(15000, 44100, 44100), ratio: 0.5)
        XCTAssertLessThan(alias[200..<21000].map(abs).max()!, 0.01)
    }

    func testSeparatorKeepsVoiceAndInstruments() throws {
        // A made-up network that calls everything one source: 3 is the voice, 2 the other instruments.
        // Half of the sound comes back as spectrum and half as wave, so both ways are checked.
        func all(as s: Int) -> SourceSeparator.Network {
            { spectrum, audio in
                var a = [Float](repeating: 0, count: 4 * spectrum.count), b = [Float](repeating: 0, count: 4 * audio.count)
                for i in spectrum.indices { a[s * spectrum.count + i] = spectrum[i] * 0.5 }
                for i in audio.indices { b[s * audio.count + i] = audio[i] * 0.5 }
                return (a, b)
            }
        }
        let n = 500_000
        let l = (0..<n).map { (i: Int) -> Float in Float(sin(Double(i) * 0.05) * 0.5) }
        let r = (0..<n).map { (i: Int) -> Float in Float(sin(Double(i) * 0.03) * 0.3) }
        let sung = try SourceSeparator(network: all(as: 3)).separate(left: l, right: r)
        XCTAssertEqual(sung.voiceShare, 1, accuracy: 0.001)
        let played = try SourceSeparator(network: all(as: 2)).separate(left: l, right: r)
        XCTAssertEqual(played.voiceShare, 0, accuracy: 0.001)
        // The first and last 35 ms fade, as in Demucs itself.
        for i in stride(from: 1600, to: n - 1600, by: 97) {
            XCTAssertEqual(sung.voice[i], 0.5 * (l[i] + r[i]), accuracy: 0.002)
            XCTAssertEqual(played.voice[i], 0, accuracy: 0.002)
            XCTAssertEqual(played.left[i], l[i], accuracy: 0.002)
            XCTAssertEqual(played.right[i], r[i], accuracy: 0.002)
        }
        let drums = try SourceSeparator(network: all(as: 0)).separate(left: l, right: r)
        XCTAssertLessThan(drums.left.map(abs).max()!, 0.001)
    }

    func testLivePitch() {
        let cases: [(Double, Double)] = [(110, 45), (440, 69), (880, 81), (261.63, 60)]
        for (f, want) in cases {
            let x = (0..<4096).map { i -> Float in
                let p: Double = 2 * Double.pi * f * Double(i) / 44100
                let a: Double = 0.3 * sin(p), b: Double = 0.2 * sin(2 * p), c: Double = 0.1 * sin(3 * p)
                return Float(a + b + c)
            }
            XCTAssertEqual(LivePitch(sampleRate: 44100).pitch(of: x[...]) ?? 0, want, accuracy: 0.1)
        }
        XCTAssertNil(LivePitch(sampleRate: 44100).pitch(of: [Float](repeating: 0, count: 4096)[...]))
    }

    // MARK: melody

    /// A made-up pitch map with the given (key, from row, to row) notes.
    func map(rows: Int, _ notes: [(Int, Int, Int)], strength: Float = 0.8) -> PitchMap {
        var note = [Float](repeating: 0, count: rows * 88), onset = note
        var contour = [Float](repeating: 0, count: rows * 264)
        for (p, a, b) in notes {
            for r in a..<b { note[r * 88 + p - 21] = strength; contour[r * 264 + (p - 21) * 3 + 1] = strength }
            onset[a * 88 + p - 21] = 0.9
        }
        return PitchMap(times: (0..<rows).map { Double($0) * 256 / 22050 }, note: note, onset: onset, contour: contour)
    }

    func testFollowsMelodyAndSplitsRepeatedNotes() {
        let m = map(rows: 200, [(60, 10, 40), (60, 40, 70), (64, 75, 100), (67, 110, 190)])
        let n = MelodyTracker().notes(in: m)
        XCTAssertEqual(n.map(\.pitch), [60, 60, 64, 67])
        XCTAssertEqual(n[0].start, 10 * 256 / 22050, accuracy: 0.02)
        XCTAssertEqual(n[3].end, 190 * 256 / 22050, accuracy: 0.03)
    }

    func testPicksMelodyOverChords() {
        // Chords to one side, a brighter and louder melody in the middle.
        let chords = [(48, 10, 100), (52, 10, 100), (55, 10, 100), (47, 100, 190), (55, 100, 190), (62, 100, 190)]
        let tune = [(72, 10, 55), (74, 55, 100), (71, 100, 145), (67, 145, 190)]
        let m = map(rows: 200, chords + tune)
        var l = [Float](repeating: 0, count: 200 * 256), r = l
        func play(_ n: (Int, Int, Int), _ harmonics: [Double], _ left: Double, _ right: Double) {
            for (h, a) in harmonics.enumerated() {
                let w = 2 * Double.pi * frequency(ofPitch: Double(n.0)) * Double(h + 1) / 22050
                for i in (n.1 * 256)..<(n.2 * 256) {
                    let v = a * sin(w * Double(i))
                    l[i] += Float(v * left); r[i] += Float(v * right)
                }
            }
        }
        for n in chords { play(n, [0.05, 0.01], 1, 0.3) }
        for n in tune { play(n, [0.1, 0.06, 0.04], 1, 1) }
        XCTAssertEqual(Arrangement(map: m, left: l, right: r).melody().map(\.pitch), tune.map(\.0))
        XCTAssertGreaterThan(m.voices, 2)
        // A range singles out another line.
        var low = MelodyTracker.Options()
        low.highestPitch = 53
        XCTAssertEqual(Arrangement(map: m, left: l, right: r).melody(options: low).map(\.pitch).last, 47)
        var high = MelodyTracker.Options()
        high.lowestPitch = 72
        XCTAssertEqual(Arrangement(map: m, left: l, right: r).melody(options: high).map(\.pitch), [72, 74])
        XCTAssertEqual(Arrangement(map: m, left: l, right: r).everyNote().map(\.pitch).sorted(), (chords + tune).map(\.0).sorted())
    }

    /// Hears the strongest key by counting how often the wave crosses zero.
    private func simpleNetwork(_ w: [Float]) -> (contour: [Float], note: [Float], onset: [Float]) {
        var c = [Float](repeating: 0, count: 172 * 264), n = [Float](repeating: 0, count: 172 * 88)
        for r in 8..<164 {
            let part = w[((r - 8) * 256)..<((r + 7) * 256)]
            guard part.allSatisfy({ $0 != 0 }) || part.contains(where: { abs($0) > 0.1 }) else { continue }
            let crossings = zip(part, part.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
            let k = Int(pitch(ofFrequency: Double(crossings) / 2 / (Double(part.count) / 22050)).rounded()) - 21
            guard (0..<88).contains(k) else { continue }
            n[r * 88 + k] = 1; c[(r * 88 + k) * 3 + 1] = 1
        }
        return (c, n, n)
    }

    func testMovedListeningWritesTheRightNotes() throws {
        func sine(_ p: Double) -> [Float] {
            let w = 2 * Double.pi * frequency(ofPitch: p) / 22050
            return (0..<66150).map { Float(0.5 * sin(w * Double($0) + 0.1)) }
        }
        let a = PitchAnalyzer(network: simpleNetwork)
        for (p, map) in [(76, try a.analyzeCarefully(sine(76)).map), (52, try a.analyzeBass(sine(52), others: sine(76)).map)] {
            let r = map.rows / 2, row = map.note[(r * 88)..<((r + 1) * 88)]
            XCTAssertEqual(row.firstIndex(of: row.max()!)! - r * 88 + 21, p)
            XCTAssertGreaterThan(row.max()!, 0.6)
            XCTAssertEqual(map.times.last!, 3, accuracy: 0.05)
        }
    }

    func testJoinsRepeats() {
        let n = [(60, 0.0, 0.4), (60, 0.44, 0.8), (62, 0.8, 1.0), (62, 1.5, 1.8)].enumerated()
            .map { Note(id: $0, pitch: $1.0, start: $1.1, end: $1.2) }
        let j = n.joiningRepeats()
        XCTAssertEqual(j.map(\.pitch), [60, 62, 62])
        XCTAssertEqual(j[0].end, 0.8)
        XCTAssertEqual(j.map(\.id), [0, 1, 2])
    }

    /// A pattern of eight notes, 20 rows each. In every repeat the network misses `missed` of them.
    func repeated(_ pattern: [Int], times: Int, missed: Int, changing: Bool = false) -> Arrangement {
        let rows = (pattern.count * times + 1) * 20
        var l = [Float](repeating: 0, count: rows * 256), notes: [(Int, Int, Int)] = []
        for i in 0..<(pattern.count * times) {
            let turn = i / pattern.count, at = i % pattern.count, row = i * 20 + 2
            let p = pattern[at] + (changing ? (turn * 5 + i * i) % 11 : 0)
            for k in 0..<(18 * 256) { l[row * 256 + k] += Float(0.2 * exp(-Double(k) / 3000) * sin(2 * Double.pi * frequency(ofPitch: Double(p)) * Double(k) / 22050)) }
            if (at + turn) % pattern.count >= missed { notes.append((p, row, row + 16)) }
        }
        return Arrangement(map: map(rows: rows, notes), left: l, right: l)
    }

    func testListensToAllRepeatsTogether() {
        let tune = [74, 70, 65, 69, 74, 70, 65, 62]
        let a = repeated(tune, times: 8, missed: 1)
        XCTAssertEqual(a.loopLength ?? 0, Double(tune.count * 20 * 256) / 22050, accuracy: 0.02)
        XCTAssertEqual(a.melody().map(\.pitch), (0..<8).flatMap { _ in tune })
        let notes = a.melody()
        for (n, m) in zip(notes, notes.dropFirst()) { XCTAssertLessThanOrEqual(n.end, m.start) }
        XCTAssertGreaterThan(notes.map(\.duration).min() ?? 0, 0.079)
        var low = MelodyTracker.Options()
        low.highestPitch = 69
        XCTAssertTrue(a.melody(options: low).allSatisfy { $0.pitch <= 69 })
        XCTAssertNil(repeated(tune, times: 8, missed: 0, changing: true).loopLength, "nothing repeats here")
        XCTAssertNil(repeated(tune, times: 1, missed: 0).loopLength, "too short to repeat")
    }

    func testHeldNotesDontStartAgain() {
        func line(_ starts: [Double], _ pitch: (Int) -> Int) -> [Note] {
            starts.enumerated().map { i, t in Note(id: i, pitch: pitch(i), start: t, end: i + 1 < starts.count ? starts[i + 1] : t + 0.3, confidence: 0.4) }
        }
        // Swells at uneven moments: two held notes, the first one partly heard an octave too high and with a blip in it.
        let uneven = (0..<120).map { (i: Int) -> Double in 0.31 * Double(i) + 0.13 * sin(1.7 * Double(i * i)) }
        let lengths: [Double] = zip(uneven, uneven.dropFirst()).map { $1 - $0 }
        let blip = (2..<18).first { lengths[$0] < 0.3 }!
        func pitch(_ i: Int) -> Int {
            if i == blip { return 50 }
            if i >= 60 { return 45 }
            return i % 5 == 4 ? 54 : 42
        }
        let held: [Note] = line(uneven, pitch).settled()
        XCTAssertEqual(held.map(\.pitch), [42, 45])
        XCTAssertEqual(held.map(\.id), [0, 1])
        XCTAssertEqual(held[0].start, uneven[0], accuracy: 1e-9)
        XCTAssertEqual(held[0].end, uneven[60], accuracy: 1e-9)
        // With only a few repeats it isn't clear.
        let few = Array(line(uneven, pitch).prefix(15))
        XCTAssertEqual(few.settled(), few)
        // The same in time with a beat is played that way.
        let played = line((0..<120).map { Double($0) * 0.25 }) { $0 >= 60 ? 45 : 42 }
        XCTAssertEqual(played.settled(), played)
        XCTAssertEqual([Note]().settled(), [])
    }

    func testDroneLeavesTheTuneToTheBass() {
        let bass = (0..<12).map { Note(id: $0, pitch: [42, 45, 47][$0 % 3], start: Double($0) * 4, end: Double($0) * 4 + 3.8, confidence: 0.5) }
        let drone = [Note(id: 0, pitch: 62, start: 0, end: 30, confidence: 0.6), Note(id: 1, pitch: 74, start: 30, end: 47, confidence: 0.6)]
        XCTAssertTrue(bassLeads(over: drone, bass: bass))
        XCTAssertFalse(bassLeads(over: bass, bass: drone))
        let tune = (0..<24).map { Note(id: $0, pitch: [62, 65, 69][$0 % 3], start: Double($0) * 2, end: Double($0) * 2 + 1.8, confidence: 0.6) }
        XCTAssertFalse(bassLeads(over: tune, bass: bass))
    }

    func testDeepKeyWithoutSoundCountsAsItsOctave() {
        let sound = (0..<44100).map { Float(0.3 * sin(2 * Double.pi * 110 * Double($0) / 22050)) }
        let m = map(rows: 100, [(33, 10, 90), (57, 10, 90)]).liftingEmptyLows(in: sound)
        XCTAssertEqual(MelodyTracker().notes(in: m).first?.pitch, 45, "110 Hz is A2, not A1")
        let deep = (0..<44100).map { Float(0.3 * sin(2 * Double.pi * 55 * Double($0) / 22050)) }
        let same = map(rows: 100, [(33, 10, 90)])
        XCTAssertEqual(same.liftingEmptyLows(in: deep).note, same.note)
    }

    func testBassWeakerThanTheOthers() {
        let low = (0..<120_000).map { Float(0.2 * sin(2 * Double.pi * 90 * Double($0) / 22050)) }
        let bass = low.enumerated().map { $0 < 60_000 ? $1 * 0.1 : $1 * 3 }
        let q = PitchAnalyzer.quiet(bass, limit: 60, weakerThan: low, below: 165)
        XCTAssertEqual(q[20_000], 1)
        XCTAssertEqual(q[100_000], 0)
    }

    func testSilenceGivesNothing() {
        XCTAssertTrue(MelodyTracker().notes(in: map(rows: 200, [])).isEmpty)
        XCTAssertTrue(MelodyTracker().notes(in: PitchMap()).isEmpty)
        let quiet = [Float](repeating: 0, count: 200 * 256)
        XCTAssertTrue(Arrangement(map: map(rows: 200, []), left: quiet, right: quiet).melody().isEmpty)
    }

    func testIgnoresNotesInSilence() {
        let m = map(rows: 200, [(60, 10, 90), (64, 110, 190)])
        let sound = (0..<(200 * 256)).map { (i: Int) -> Float in
            let loud: Double = i < 100 * 256 ? 0.2 : 0.0005
            return Float(loud * sin(Double(i) * 0.07))
        }
        XCTAssertEqual(MelodyTracker().notes(in: m).map(\.pitch), [60, 64])
        XCTAssertEqual(MelodyTracker().notes(in: m.withoutSilence(sound, limit: 35)).map(\.pitch), [60])
        XCTAssertEqual(MelodyTracker().notes(in: m.withoutSilence(sound, limit: 60)).map(\.pitch), [60, 64])
    }

    func testBassContinuesInTheOtherParts() throws {
        func sine(_ p: Double, _ on: Range<Int>, _ loud: Double) -> [Float] {
            let w = 2 * Double.pi * frequency(ofPitch: p) / 22050
            return (0..<132300).map { on.contains($0) ? Float(loud * sin(w * Double($0) + 0.1)) : 0 }
        }
        let bass = sine(45, 0..<66150, 0.5), others = zip(sine(46, 66150..<132300, 0.05), sine(76, 0..<132300, 0.1)).map(+)
        let map = try PitchAnalyzer(network: simpleNetwork).analyzeBass(bass, others: others).map
        for (time, p) in [(1.5, 45), (4.5, 46)] {
            let r = map.times.firstIndex { $0 > time }!, row = map.note[(r * 88)..<((r + 1) * 88)]
            XCTAssertEqual(row.firstIndex(of: row.max()!)! - r * 88 + 21, p)
        }
    }

    func testLowPass() {
        func tone(_ f: Double) -> [Float] { (0..<40000).map { Float(sin(2 * Double.pi * f * Double($0) / 22050)) } }
        let low = tone(110), high = tone(185)
        let out = lowPass(zip(low, high).map(+), below: 160, rate: 22050)
        for i in stride(from: 5000, to: 35000, by: 777) { XCTAssertEqual(out[i], low[i], accuracy: 0.02) }
    }

    func testFindsTheQuietParts() {
        let x = (0..<60000).map { i -> Float in (20000..<40000).contains(i) ? 0.0001 : (i % 2 == 0 ? 0.3 : -0.3) }
        let q = PitchAnalyzer.quiet(x, limit: 35)
        XCTAssertEqual(q.count, x.count)
        XCTAssertEqual(q[30000], 1)
        XCTAssertEqual(q[5000], 0)
        XCTAssertEqual(q[55000], 0)
        XCTAssertTrue(PitchAnalyzer.quiet([Float](repeating: 0.1, count: 60000), limit: 35).allSatisfy { $0 == 0 })
    }

    func testDeepNotesOnlyWhenAsked() {
        // E flat 1 with a weaker overtone, G3, as in the bass of a slow piano tune.
        let m = map(rows: 100, [(27, 10, 90), (55, 95, 98)])
        XCTAssertEqual(MelodyTracker(options: MelodyTracker.Options().deep).notes(in: m).first?.pitch, 27)
        XCTAssertFalse(MelodyTracker().notes(in: m).contains { $0.pitch < 33 })
    }

    func testBassLeadsWhenNothingElsePlays() {
        let bass = (0..<20).map { Note(id: $0, pitch: 40, start: Double($0), end: Double($0) + 0.5, confidence: 0.5) }
        XCTAssertTrue(bassLeads(over: [], bass: bass))
        XCTAssertFalse(bassLeads(over: bass, bass: bass))
        XCTAssertFalse(bassLeads(over: [], bass: []))
    }

    func testVoiceLeadsOnlyWithEnoughNotes() {
        XCTAssertTrue(voiceLeads(share: 0.4, notes: 90, seconds: 60))
        XCTAssertFalse(voiceLeads(share: 0.4, notes: 20, seconds: 60), "a few calls")
        XCTAssertFalse(voiceLeads(share: 0.05, notes: 90, seconds: 60), "only leftovers of other sounds")
    }

    func testTuningOffset() {
        XCTAssertEqual(map(rows: 50, [(60, 0, 50)]).tuningOffset, 0, accuracy: 0.02)
        var sharp = map(rows: 50, [])
        for r in 0..<50 { sharp.contour[r * 264 + 39 * 3 + 2] = 0.9 }
        XCTAssertEqual(sharp.tuningOffset, 1.0 / 3, accuracy: 0.02)
    }

    func testAnalyzerTimesAreEvenAndCoverTheRecording() throws {
        let seconds = 7.3
        let m = try PitchAnalyzer { _ in
            ([Float](repeating: 0, count: 172 * 264), [Float](repeating: 0, count: 172 * 88), [Float](repeating: 0, count: 172 * 88))
        }.analyze([Float](repeating: 0, count: Int(seconds * 22050)))
        XCTAssertEqual(m.times.first!, 0, accuracy: 0.001)
        XCTAssertEqual(m.times.last!, seconds, accuracy: 0.02)
        for i in 1..<m.rows { XCTAssertTrue((0.005...0.02).contains(m.times[i] - m.times[i - 1])) }
        XCTAssertEqual(m.note.count, m.rows * 88)
        XCTAssertEqual(m.contour.count, m.rows * 264)
    }

    // MARK: rhythm and MIDI

    func testTidyRhythm() {
        let t = Tempo(bpm: 120, firstBeat: 0)
        let n = Rhythm.tidy([Note(id: 0, pitch: 60, start: 0.02, end: 0.46), Note(id: 1, pitch: 62, start: 0.53, end: 0.98)], tempo: t)
        XCTAssertEqual(n[0].start, 0, accuracy: 1e-9); XCTAssertEqual(n[0].end, 0.5, accuracy: 1e-9)
        XCTAssertEqual(n[1].start, 0.5, accuracy: 1e-9); XCTAssertEqual(n[1].end, 1, accuracy: 1e-9)
        XCTAssertEqual(Rhythm.lengthName(beats: 1.05), "quarter")
        XCTAssertEqual(Rhythm.lengthName(beats: 0.5), "eighth")
        XCTAssertEqual(Rhythm.lengthName(beats: 8), "8 beats")
    }

    func testFindsTempo() {
        let step = Int((0.5 * 22050 / 256).rounded())   // about 120 bpm
        let m = map(rows: 1800, (0..<40).map { (60 + $0 % 5, 20 + $0 * step, 20 + $0 * step + 30) })
        let t = Rhythm.detect(map: m, notes: MelodyTracker().notes(in: m))
        XCTAssertEqual(t.bpm, 120.2, accuracy: 1.5)
    }

    func testMIDIFile() {
        let d = [UInt8](MIDIFile.data(notes: [Note(id: 0, pitch: 60, start: 0, end: 0.5), Note(id: 1, pitch: 62, start: 0.5, end: 1)],
                                      tempo: Tempo(bpm: 120), key: Key(tonic: 9, scale: .minor), name: "Test"))
        XCTAssertEqual(String(bytes: d[0..<4], encoding: .ascii), "MThd")
        let length = d[18..<22].reduce(0) { $0 << 8 | Int($1) }
        XCTAssertEqual(d.count, 22 + length)
        XCTAssertEqual(Array(d.suffix(4)), [0, 0xFF, 0x2F, 0])
        XCTAssertEqual(MIDIFile.variable(480), [0x83, 0x60])
        XCTAssertEqual(MIDIFile.signature(of: Key(tonic: 5, scale: .major))?.sharps, -1)
        XCTAssertEqual(MIDIFile.signature(of: Key(tonic: 4, scale: .minor))?.sharps, 1)
    }

    func testMIDILongTitleStaysReadable() {
        let d = [UInt8](MIDIFile.data(notes: [], tempo: Tempo(bpm: 120), key: nil, name: "x" + String(repeating: "é", count: 100)))
        let n = Int(d[25])
        XCTAssertEqual(Array(d[22..<25]), [0, 0xFF, 0x03])
        XCTAssertLessThanOrEqual(n, 120)
        XCTAssertEqual(String(validatingUTF8: d[26..<(26 + n)].map { CChar(bitPattern: $0) } + [0]), "x" + String(repeating: "é", count: 59))
    }

    func testMIDIPickupBeforeFirstBeat() {
        // A note before the first beat must not be squashed onto tick zero.
        let d = MIDIFile.data(notes: [Note(id: 0, pitch: 60, start: 0.1, end: 0.3)], tempo: Tempo(bpm: 60, firstBeat: 0.5), key: nil, name: "x")
        XCTAssertNotNil([UInt8](d).firstIndex(of: 0x90))
    }

    func testMIDIBarsAreThoseOfTheRuler() {
        func firstTick(_ start: Double, _ t: Tempo) -> Int {
            let d = [UInt8](MIDIFile.data(notes: [Note(id: 0, pitch: 60, start: start, end: start + 0.3)], tempo: t, key: nil, name: "x"))
            // The time before the instrument is 0, so the bytes before the note are all of its time.
            var i = d.firstIndex(of: 0x90)! - 1, bytes = [d[i]]
            while d[i - 1] & 128 != 0 { i -= 1; bytes.insert(d[i] & 127, at: 0) }
            return bytes.reduce(0) { $0 << 7 | Int($1) }
        }
        XCTAssertEqual(firstTick(2.5, Tempo(bpm: 60, firstBeat: 0.5)), 2 * 480)
        XCTAssertEqual(firstTick(12.5, Tempo(bpm: 60, firstBeat: 10.5)), 2 * 480)
        XCTAssertEqual(firstTick(9.5, Tempo(bpm: 60, firstBeat: 10.5)), 3 * 480)       // on the last beat of the bar before
        XCTAssertEqual(firstTick(10.45, Tempo(bpm: 60, firstBeat: 10.5)), 0)           // just early isn't another bar
    }

    // MARK: bar ruler

    func testBarNames() {
        XCTAssertEqual([0, 4, 8, 6, 16, 23, -16, -4, -1].map(Bars.name), ["1", "1.2", "1.3", "1.2.3", "2", "2.2.4", "0", "0.4", "0.4.4"])
    }

    func testRulerShowsMoreWhenZoomedIn() {
        let t = Tempo(bpm: 120, firstBeat: 0.25)
        func names(_ zoom: Double, _ to: Double = 8) -> [String] { Bars.marks(t, from: 0, to: to, zoom: zoom).compactMap(\.name) }
        XCTAssertEqual(Array(names(600).prefix(5)), ["0.4.3", "0.4.4", "1", "1.1.2", "1.1.3"])
        XCTAssertEqual(Array(names(90).prefix(5)), ["1", "1.2", "1.3", "1.4", "2"])
        XCTAssertEqual(names(40), ["1", "1.3", "2", "2.3", "3", "3.3", "4", "4.3"])
        XCTAssertEqual(names(20), ["1", "2", "3", "4"])
        XCTAssertEqual(names(4, 40), ["1", "5", "9", "13", "17"])
        for zoom in [4.0, 17, 60, 90, 233, 800] {
            let marks = Bars.marks(t, from: 3, to: 60, zoom: zoom), named = marks.filter { $0.name != nil }
            XCTAssertFalse(named.isEmpty)
            XCTAssertTrue(zip(marks, marks.dropFirst()).allSatisfy { ($1.time - $0.time) * zoom >= 6.99 })
            XCTAssertTrue(zip(named, named.dropFirst()).allSatisfy { ($1.time - $0.time) * zoom >= 29.9 })
        }
    }

    func testBarOneCanStartAnywhere() {
        var t = Tempo(bpm: 60, firstBeat: 0.1)
        t.startBarOne(at: 7.2)
        XCTAssertEqual(t.firstBeat, 7.1, accuracy: 1e-9)
        XCTAssertEqual(Bars.marks(t, from: 7, to: 7.2, zoom: 40).filter { $0.time >= 7 }.map(\.name), ["1"])
        t.startBarOne(at: 3.36)
        XCTAssertEqual(t.firstBeat, 3.35, accuracy: 1e-9)
    }

    // MARK: links

    func testYouTubeLinks() {
        for s in ["https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=10s", "youtu.be/dQw4w9WgXcQ?si=abc", "https://music.youtube.com/watch?list=x&v=dQw4w9WgXcQ",
                  "https://m.youtube.com/shorts/dQw4w9WgXcQ", " https://youtube.com/live/dQw4w9WgXcQ "] {
            XCTAssertEqual(YouTubeLink.videoID(in: s), "dQw4w9WgXcQ", s)
        }
        for s in ["", "hello", "https://example.com/watch?v=dQw4w9WgXcQ", "https://youtube.com/watch?v=--exec", "https://evil-youtube.com/watch?v=dQw4w9WgXcQ"] {
            XCTAssertNil(YouTubeLink.videoID(in: s), s)
        }
        XCTAssertEqual(YouTubeLink.videoID(in: "https://youtu.be/dQw4w9WgXcQ 1:20-2:05"), "dQw4w9WgXcQ")
    }

    func testClock() {
        XCTAssertEqual(clock(54.9996), "0:55")      // sound at 48 kHz comes out a few samples short
        XCTAssertEqual(clock(54.9), "0:54")
    }

    func testYouTubeTimes() {
        let link = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        let cases: [(String, Double, Double?)] = [
            (link + " 1:20-2:05", 80, 125), (link + " 1:20 – 2:05", 80, 125), (link + " from 1:20 to 2:05", 80, 125),
            ("1:20 2:05 " + link, 80, 125), (link + " (1:20)", 80, nil), (link + " until 2:05", 0, 125), (link + " -2:05", 0, 125),
            (link + " 1:02:03-1:03:00", 3723, 3780), (link + " 80s-1m30s", 80, 90),
            (link + "&t=80s", 80, nil), (link + "&t=80", 80, nil), ("youtu.be/dQw4w9WgXcQ?si=1:30&t=1m20s", 80, nil), (link + "#t=80", 80, nil),
            ("https://www.youtube.com/embed/dQw4w9WgXcQ?start=80&end=125", 80, 125),
            (link + "&t=80 0:10-0:20", 10, 20), (link + "&t=80 to 2:05", 80, 125),
        ]
        for (text, start, end) in cases {
            XCTAssertEqual(YouTubeLink.section(in: text), TimeSection(start: start, end: end), text)
        }
        for text in ["", link, link + "&t=0", link + " part 2", "https://www.youtube.com/watch?v=1m20s-1m30s"] {
            XCTAssertNil(YouTubeLink.section(in: text), text)
        }
        for bad in ["", "x", "1:2", "1:75", ":20", "1:20:", "-5", "1.20", "m", "1x"] { XCTAssertNil(YouTubeLink.seconds(bad), bad) }
        XCTAssertEqual(YouTubeLink.seconds("90"), 90)
        XCTAssertEqual(clock(80), "1:20")
        XCTAssertEqual(clock(3723), "1:02:03")
    }

    /// Lined up with the beat, a chord stays whole, and one key is never pressed again while it's still down.
    func testTidyChords() {
        let n = [Note(id: 0, pitch: 60, start: 0, end: 0.95), Note(id: 1, pitch: 64, start: 0.02, end: 1.4), Note(id: 2, pitch: 60, start: 0.84, end: 1.5),
                 Note(id: 3, pitch: 67, start: 2.0, end: 2.1), Note(id: 4, pitch: 67, start: 2.11, end: 2.9)]
        let t = Rhythm.tidy(n, tempo: Tempo(bpm: 60), chords: true)
        XCTAssertEqual(t.map(\.id), [0, 1, 2, 4])
        XCTAssertEqual(t[0].start, t[1].start)
        XCTAssertEqual(t[0].end, t[2].start)
        XCTAssertEqual(t[1].end, 1.5)
    }

    // MARK: melody and bass together

    /// A melody note is lined up with the scale by the melody notes around it, not by the bass.
    func testEachLineFitsByItself() {
        var n = line([72, 73, 74], confidence: 0.3)
        let alone = Key(tonic: 0, scale: .major).fit(n, mode: .strict).map(\.pitch)
        n = n.with(bass: [Note(id: 0, pitch: 40, start: 0.4, end: 1), Note(id: 1, pitch: 42, start: 0.9, end: 1.4)])
        XCTAssertEqual(n.map(\.id), Array(0..<5))
        XCTAssertEqual(Key(tonic: 0, scale: .major).fit(n, mode: .strict).filter { !$0.isBass }.map(\.pitch), alone)
    }

    func testAddingTheBass() {
        let n = [Note(id: 0, pitch: 45, start: 0, end: 1), Note(id: 1, pitch: 60, start: 0, end: 1), Note(id: 2, pitch: 45, start: 3, end: 4)]
            .with(bass: [Note(id: 0, pitch: 45, start: 0.1, end: 2)])
        XCTAssertEqual(n.map(\.pitch), [60, 45, 45])       // the same key at the same time is there once
        XCTAssertEqual(n.map(\.isBass), [false, true, false])
        XCTAssertEqual(n.map(\.id), [0, 1, 2])
    }

    /// A deep note that is played once but heard as two is one note. Played again it stays two.
    func testJoinsSwells() {
        let rate = 22050.0
        func sound(_ again: Bool) -> [Float] {
            (0..<Int(3 * rate)).map { i in
                let t = Double(i) / rate, since = again && t > 1.5 ? t - 1.5 : t - 0.5
                guard t > 0.5 else { return 0 }
                return Float(0.3 * min(1, since / 0.01) * exp(-since * (again ? 3 : 0.3)) * sin(2 * Double.pi * frequency(ofPitch: 34) * t))
            }
        }
        let n = [Note(id: 0, pitch: 34, start: 0.5, end: 1.48), Note(id: 1, pitch: 34, start: 1.5, end: 2.9)]
        let joined = n.joiningSwells(in: Rises(sound: sound(false)))
        XCTAssertEqual(joined.count, 1)
        XCTAssertEqual(joined[0].end, 2.9)
        XCTAssertEqual(n.joiningSwells(in: Rises(sound: sound(true))).count, 2)
    }

    func testTidyKeepsTheLinesApart() {
        let melody = [Note(id: 0, pitch: 72, start: 0.02, end: 1.98), Note(id: 1, pitch: 74, start: 2.01, end: 3)]
        let t = Rhythm.tidy(melody.with(bass: [Note(id: 0, pitch: 40, start: 0.98, end: 1.5)]), tempo: Tempo(bpm: 60))
        XCTAssertEqual(t.map(\.pitch), [72, 40, 74])
        XCTAssertEqual(t[0].end, 2, accuracy: 1e-9)       // the bass note doesn't end it
    }

    func testMIDIGivesTheBassItsOwnTrack() {
        let n = line([72, 74]).with(bass: line([40, 43]))
        let d = [UInt8](MIDIFile.data(notes: n, tempo: Tempo(bpm: 120), key: nil, name: "x", program: 4, bassProgram: 38))
        XCTAssertEqual(Array(d[8..<12]), [0, 1, 0, 2])
        var at = 14, tracks: [[UInt8]] = []
        while at < d.count {
            XCTAssertEqual(String(bytes: d[at..<(at + 4)], encoding: .ascii), "MTrk")
            let length = d[(at + 4)..<(at + 8)].reduce(0) { $0 << 8 | Int($1) }
            tracks.append(Array(d[(at + 8)..<(at + 8 + length)]))
            at += 8 + length
        }
        XCTAssertEqual(at, d.count)
        XCTAssertEqual(tracks.count, 2)
        XCTAssertNotNil(zip(tracks[0], tracks[0].dropFirst()).first { $0 == (0xC0, 4) })
        XCTAssertNotNil(zip(tracks[1], tracks[1].dropFirst()).first { $0 == (0xC1, 38) })
        XCTAssertNotNil(zip(tracks[1], tracks[1].dropFirst()).first { $0 == (0x91, 40) })
    }

    // MARK: editing

    func testStretchesNotes() {
        let n = [Note(id: 0, pitch: 60, start: 1, end: 2), Note(id: 1, pitch: 62, start: 1.5, end: 1.7), Note(id: 2, pitch: 64, start: 3, end: 4)]
        XCTAssertEqual(n.stretching([0, 2], end: 0.5, duration: 4.2).map(\.end), [2.5, 1.7, 4.2])      // not past the recording
        XCTAssertEqual(n.stretching([0, 1], end: -0.5, duration: 5).map(\.end), [1.5, 1.55, 4])        // never to nothing
        let s = n.stretching([0, 2], start: 0.7, duration: 5)
        XCTAssertEqual(s.map(\.id), [1, 0, 2])                                                         // in the order they start
        XCTAssertEqual(s.map(\.end), [1.7, 2, 4])
        XCTAssertEqual(n.stretching([0], start: -3, duration: 5)[0].start, 0)
    }

    func testSnapsToTheGrid() {
        let t = Tempo(bpm: 60, firstBeat: 0.1)
        XCTAssertEqual(t.snapped(0.56, grid: 0.25), 0.6, accuracy: 1e-9)
        XCTAssertEqual(t.snapped(0.59, grid: 0.25, .down), 0.35, accuracy: 1e-9)
        XCTAssertEqual(t.snapped(t.time(atBeat: 0.75), grid: 0.25, .down), 0.85, accuracy: 1e-9)
        XCTAssertEqual(t.snapped(0.56, grid: 0), 0.56)
    }

    func testKeysAreReleasedBeforeTheyArePressedAgain() {
        var n = [Note(id: 0, pitch: 60, start: 0, end: 2), Note(id: 1, pitch: 60, start: 0.01, end: 2.5), Note(id: 2, pitch: 64, start: 0.5, end: 2),
                 Note(id: 3, pitch: 60, start: 1, end: 3), Note(id: 4, pitch: 60, start: 1.5, end: 4)]
        n[4].isBass = true
        let r = n.releasingKeys()
        XCTAssertEqual(r.map(\.id), [0, 2, 3, 4])
        XCTAssertEqual(r.map(\.end), [1, 2, 3, 4])
    }

    func testQuantizesOnlyThePickedNotes() {
        let t = Tempo(bpm: 60, firstBeat: 0.1)
        let n = [Note(id: 0, pitch: 60, start: 0.17, end: 0.53), Note(id: 1, pitch: 62, start: 0.67, end: 1.0), Note(id: 2, pitch: 64, start: 1.18, end: 1.2)]
        let q = Rhythm.quantize(n, only: [0, 2], tempo: t, grid: 0.25)
        XCTAssertEqual(q.map(\.id), [0, 1, 2])
        XCTAssertEqual(q[0].start, 0.1, accuracy: 1e-9); XCTAssertEqual(q[0].end, 0.6, accuracy: 1e-9)
        XCTAssertEqual(q[1], n[1])
        XCTAssertEqual(q[2].start, 1.1, accuracy: 1e-9); XCTAssertEqual(q[2].end, 1.35, accuracy: 1e-9)      // never shorter than one step
        // Again changes nothing, and nothing ends up before the recording.
        XCTAssertEqual(Rhythm.quantize(q, only: [0, 2], tempo: t, grid: 0.25), q)
        XCTAssertGreaterThanOrEqual(Rhythm.quantize([Note(id: 0, pitch: 60, start: 0.01, end: 0.4)], only: [0], tempo: Tempo(bpm: 60, firstBeat: 0.9), grid: 1)[0].start, 0)
    }

    func testQuantizeLeavesOneOfTwoEqualNotes() {
        let n = [Note(id: 0, pitch: 60, start: 0.0, end: 0.1), Note(id: 1, pitch: 60, start: 0.12, end: 0.9), Note(id: 2, pitch: 64, start: 0.05, end: 0.9)]
        XCTAssertEqual(Rhythm.quantize(n, only: [0, 1, 2], tempo: Tempo(bpm: 60), grid: 1).map(\.id), [1, 2])
    }

    /// 0.3 BPM off is a whole beat after a few minutes. The notes of the whole recording tell exactly.
    func testRefinesTheTempo() {
        let real = Tempo(bpm: 111.19, firstBeat: 0.31)
        let n = (0..<400).map { i in Note(id: i, pitch: 60 + i % 5, start: real.time(atBeat: Double(i) / 2) + 0.008 * sin(Double(i)), end: real.time(atBeat: Double(i) / 2 + 0.4)) }
        let t = Rhythm.refine(Tempo(bpm: 111.5, firstBeat: 0.33), notes: n)
        XCTAssertEqual(t.bpm, 111.19, accuracy: 0.03)
        for m in [n[0], n[399]] { let b = t.beats(at: m.start) * 4; XCTAssertEqual(b, b.rounded(), accuracy: 0.2) }
        // Free playing stays as it was.
        let free = (0..<60).map { i in Note(id: i, pitch: 60, start: Double(i) * 0.5 + 0.23 * sin(Double(i * i)), end: Double(i) * 0.5 + 0.4) }
        XCTAssertEqual(Rhythm.refine(Tempo(bpm: 111.5, firstBeat: 0.33), notes: free), Tempo(bpm: 111.5, firstBeat: 0.33))
    }

    /// Blocks of an .exs file: kind, then length, then a name at 20, folder at 164 and whole file name at 420.
    private func block(_ kind: UInt8, _ size: Int, old: Bool = false, _ texts: [Int: String] = [:]) -> Data {
        var d = Data(count: 84 + size)
        d.replaceSubrange(0..<8, with: [1, 1, 0, kind | (old ? 0x80 : 0x40), UInt8(size & 255), UInt8(size >> 8) | (old ? 0x80 : 0), 0, 0])
        for (at, t) in texts { d.replaceSubrange(at..<at + t.utf8.count, with: Data(t.utf8)) }
        return d
    }

    func testFindsTheSamplesOfAnInstrument() {
        for old in [false, true] {
            let f = SamplerFile(block(0, 80, old: old) + block(1, 136, old: old) + block(3, 592, old: old, [20: "Guitar_conso#9FC40.caf", 164: "/a", 420: "Guitar_consolidated.caf"])
                                + block(3, 336, old: old, [20: "C3.wav", 164: "/b"]))
            XCTAssertEqual(f.samples, [.init(name: "Guitar_conso#9FC40.caf", folder: "/a", file: "Guitar_consolidated.caf"), .init(name: "C3.wav", folder: "/b", file: "C3.wav")])
            XCTAssertTrue(f.isComplete { ["/a/Guitar_consolidated.caf", "/b/C3.wav"].contains($0) })
            XCTAssertFalse(f.isComplete { $0 == "/b/C3.wav" })
            let new = SamplerFile(f.withWholeNames!)
            XCTAssertEqual(new.samples.map(\.name), ["Guitar_consolidated.caf", "C3.wav"])
            XCTAssertNil(new.withWholeNames)
        }
    }

    func testDamagedInstrumentFiles() {
        let whole = block(0, 80) + block(3, 592, [20: "C3.wav", 164: "/b", 420: "C3.wav"])
        for n in [0, 3, 84, 170, 300, whole.count - 1] { XCTAssertEqual(SamplerFile(whole.prefix(n)).samples, []) }
        XCTAssertTrue(SamplerFile(Data()).isComplete { _ in false })
        XCTAssertEqual(SamplerFile(whole.dropFirst(0)).samples.count, 1)
    }
}
