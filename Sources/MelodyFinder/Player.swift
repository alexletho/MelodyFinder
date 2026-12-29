import AVFoundation
import MelodyCore
import os

/// Plays the original recording and the found notes together, in time, at any speed.
final class Player: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let original = AVAudioPlayerNode()
    private var stretch = AVAudioUnitTimePitch()
    private let originalMixer = AVAudioMixerNode()
    private let melody = Voice(), bass = Voice()

    /// One of the two lines, with its own sound.
    private final class Voice {
        let sampler = AVAudioUnitSampler(), mixer = AVAudioMixerNode()
        var leveling = Leveling(gain: 1, transpose: 0)
        var instrument: Instrument?         // what the sampler has loaded
        var sounding: [(key: UInt8, end: Double)] = []

        func start(_ pitch: Int, level: Double, end: Double) {
            guard instrument != nil else { return }
            let k = UInt8(max(0, min(127, pitch + leveling.transpose)))
            stop { $0.key == k }
            sampler.startNote(k, withVelocity: UInt8(max(30, min(110, level * 100))), onChannel: 0)
            sounding.append((k, end))
        }
        func stop(_ which: ((key: UInt8, end: Double)) -> Bool = { _ in true }) {
            sounding.removeAll { n in
                guard which(n) else { return false }
                sampler.stopNote(n.key, onChannel: 0)
                return true
            }
        }
    }
    private func voice(_ isBass: Bool) -> Voice { isBass ? bass : melody }

    /// Everything below is touched only on this queue.
    private let queue = DispatchQueue(label: "player", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var buffer: AVAudioPCMBuffer?
    private var notes: [Note] = []
    private var length = 0.0
    private var from = 0.0                  // position where playing started
    private var startHost: UInt64 = 0       // moment when it became audible
    private var rate = 1.0
    private var playing = false
    private var loop: ClosedRange<Double>?
    private var nextNote = 0
    private var balance: Float = 0.5
    private var previewToken = 0
    private var idleToken = 0
    private var prepared = false            // the engine has started since it was made or the device changed

    /// The latest choice of a sound for each line. Has its own lock, so that asking never waits for a sound that's loading.
    private let choice = OSAllocatedUnfairLock(initialState: [false: 0, true: 0])

    init() {
        for n in [original, originalMixer, melody.sampler, melody.mixer, bass.sampler, bass.mixer] as [AVAudioNode] { engine.attach(n) }
        attachStretch()
        engine.connect(originalMixer, to: engine.mainMixerNode, format: Recording.format)
        for v in [melody, bass] {
            engine.connect(v.sampler, to: v.mixer, format: Recording.format)
            engine.connect(v.mixer, to: engine.mainMixerNode, format: Recording.format)
        }
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            // Headphones plugged in or out: the engine stops itself, so pick up where we were.
            guard let self else { return }
            self.queue.async {
                let p = self.now, was = self.playing
                self.halt()
                self.from = p
                // The samplers forgot their instruments and would play a faint plain tone.
                self.prepared = false
                for v in [self.melody, self.bass] { if let i = v.instrument { try? v.sampler.load(i) } }
                if was { try? self.begin(at: p) }
            }
        }
    }

    // MARK: control, from the main thread

    func set(recording: Recording?, notes: [Note]) {
        let b = recording?.buffer
        queue.sync {
            halt()
            buffer = b
            length = max(recording?.duration ?? 0, notes.map(\.end).max() ?? 0)
            self.notes = notes
            loop = nil
            from = 0
        }
    }

    func set(notes: [Note]) {
        queue.async {
            self.notes = notes
            self.silence()
            let p = self.now
            self.nextNote = notes.firstIndex { $0.start >= p } ?? notes.count
        }
    }

    func play() throws {
        try queue.sync {
            guard !playing else { return }
            var p = from
            if p >= length - 0.05 { p = 0 }
            if let loop, !loop.contains(p) { p = loop.lowerBound }
            try begin(at: p)
        }
    }

    func pause() { queue.sync { let p = now; halt(); from = p } }

    func seek(to t: Double) {
        queue.async {
            let t = max(0, min(self.length, t)), was = self.playing
            self.halt()
            self.from = t
            if was { try? self.begin(at: t) }
        }
    }

    var speed: Double {
        get { queue.sync { rate } }
        set {
            queue.async {
                let p = self.now, was = self.playing
                self.halt()
                self.rate = newValue
                self.from = p
                if was { try? self.begin(at: p) }
            }
        }
    }

    func set(loop: ClosedRange<Double>?) { queue.async { self.loop = loop } }

    /// 0 is only the original, 1 only the melody.
    func set(balance: Double) {
        queue.async { self.balance = Float(balance); self.applyVolumes() }
    }

    var position: Double { queue.sync { min(length, now) } }
    var isPlaying: Bool { queue.sync { playing } }

    /// Call this at the moment of choosing a sound, and pass the number to `load`. Earlier choices no longer count.
    func newChoice(bass: Bool = false) -> Int { choice.withLock { $0[bass]! += 1; return $0[bass]! } }

    /// Slow (large samples), so call it off the main thread. Returns false when another sound was chosen meanwhile.
    @discardableResult
    func load(_ instrument: Instrument, for number: Int, bass: Bool = false) throws -> Bool {
        func outdated() -> Bool { choice.withLock { $0[bass] != number } }
        // Quick changes queue up here; only the last one is worth the work.
        guard let l = try Samplers.alone({ outdated() ? nil : try Leveling.measure(instrument) }) else { return false }
        return try queue.sync {
            guard !outdated() else { return false }
            let v = voice(bass)
            v.stop()
            try v.sampler.load(instrument)
            v.instrument = instrument
            v.leveling = l
            applyVolumes()
            return true
        }
    }

    func load(_ instrument: Instrument, bass: Bool = false) throws { try load(instrument, for: newChoice(bass: bass), bass: bass) }

    /// Lets one note ring briefly, for clicks on notes and keys.
    func preview(_ pitch: Int, bass: Bool = false) {
        queue.async {
            guard !self.playing, (try? self.startEngine()) != nil else { return }
            self.silence()
            let v = self.voice(bass)
            v.mixer.outputVolume = v.leveling.gain
            v.start(pitch, level: 0.8, end: .infinity)
            self.previewToken += 1
            let token = self.previewToken
            self.queue.asyncAfter(deadline: .now() + 0.7) {
                guard token == self.previewToken, !self.playing else { return }
                self.silence()
                self.applyVolumes()
                self.restSoon()
            }
        }
    }

    // MARK: on the queue

    private var now: Double {
        playing ? max(from, clock) : from
    }

    /// Like `now`, but counts up to `from` during the moment before the original is heard.
    private var clock: Double {
        let t = mach_absolute_time()
        return from + rate * (t > startHost ? AVAudioTime.seconds(forHostTime: t - startHost) : -AVAudioTime.seconds(forHostTime: startHost - t))
    }

    /// How much sooner to start notes, in song time. Measured with `--check --playback`: a note is heard
    /// 39 ms after it's asked for, and recognized notes begin 10 ms before their loudest rise.
    private var ahead: Double { 0.039 * rate - 0.010 }

    private func applyVolumes() {
        // Both are at full volume in the middle.
        originalMixer.outputVolume = min(1, 2 * (1 - balance))
        for v in [melody, bass] { v.mixer.outputVolume = min(1, 2 * balance) * v.leveling.gain }
    }

    /// A running engine keeps the Mac awake, so stop it a little after the last sound.
    private func restSoon() {
        idleToken += 1
        let token = idleToken
        queue.asyncAfter(deadline: .now() + 3) {
            if token == self.idleToken, !self.playing, self.melody.sounding.isEmpty, self.bass.sounding.isEmpty { self.engine.pause() }
        }
    }

    private func startEngine() throws {
        guard !engine.isRunning else { return }
        // Only the first start prepares the sampler. Later ones needn't wait for a sound that's being measured.
        if prepared { try engine.start() } else { try Samplers.alone { try engine.start() } }
        prepared = true
    }

    private func attachStretch() {
        engine.attach(stretch)
        engine.connect(original, to: stretch, format: Recording.format)
        engine.connect(stretch, to: originalMixer, format: Recording.format)
    }

    /// `stretch` keeps its own clock, which stands still while the engine rests and drifts when the speed changes.
    /// With an old one the original comes later by all the rests so far, so it's often not heard at all.
    /// Resetting it isn't enough after a change of speed, and stopping the engine would lose the sampler's sound.
    private func startWithFreshClock() throws {
        let old = original.lastRenderTime?.hostTime, start = mach_absolute_time()
        engine.detach(stretch)
        stretch = AVAudioUnitTimePitch()
        stretch.rate = Float(rate)
        attachStretch()
        try startEngine()
        // The new clock exists once sound has gone through, usually after 10 to 40 ms.
        for _ in 0..<200 {
            if let t = original.lastRenderTime, t.isHostTimeValid, t.hostTime != old, t.hostTime > start { return }
            usleep(1000)
        }
    }

    private func begin(at p: Double) throws {
        previewToken += 1
        silence()
        applyVolumes()
        try startWithFreshClock()
        let lead = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.06)
        if let buffer {
            let first = AVAudioFramePosition(p * Recording.sampleRate)
            if first < AVAudioFramePosition(buffer.frameLength), let part = slice(buffer, from: Int(first)) {
                original.scheduleBuffer(part, at: nil)
                original.play(at: AVAudioTime(hostTime: lead))
            }
        }
        from = p
        // Slowing down takes the original a moment longer to come out. The 20 ms were measured with `--check --playback`.
        startHost = lead + AVAudioTime.hostTime(forSeconds: stretch.latency + 0.020 * (1 / rate - 1))
        playing = true
        nextNote = notes.firstIndex { $0.end > p + 0.05 } ?? notes.count
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    private func slice(_ b: AVAudioPCMBuffer, from first: Int) -> AVAudioPCMBuffer? {
        if first <= 0 { return b }
        let n = Int(b.frameLength) - first
        guard n > 0 else { return nil }
        // Points into the same memory: copying a long song would stall the window at every jump.
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        for c in 0..<2 {
            list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: UnsafeMutableRawPointer(b.floatChannelData![c] + first))
        }
        let out = AVAudioPCMBuffer(pcmFormat: b.format, bufferListNoCopy: list.unsafePointer) { _ in withExtendedLifetime(b) {} }
        out?.frameLength = AVAudioFrameCount(n)
        return out
    }

    private func halt() {
        timer?.cancel()
        timer = nil
        original.stop()
        silence()
        playing = false
        restSoon()
    }

    private func tick() {
        guard playing else { return }
        let p = now
        if let loop, p >= loop.upperBound {
            halt()
            try? begin(at: loop.lowerBound)
            return
        }
        if p >= length + 0.2 { halt(); from = 0; return }
        let q = clock + ahead
        for v in [melody, bass] { v.stop { $0.end <= q } }
        while nextNote < notes.count, max(from, notes[nextNote].start) <= q {
            let n = notes[nextNote]
            nextNote += 1
            if n.end > q + 0.03 { voice(n.isBass).start(n.pitch, level: n.level, end: n.end) }
        }
    }

    private func silence() { for v in [melody, bass] { v.stop() } }
}

/// For the developer check: plays without being heard and listens to both parts.
extension Player {
    final class Tape: @unchecked Sendable {
        private let lock = NSLock()
        private var parts: [(at: Int, x: [Float])] = []
        func add(_ b: AVAudioPCMBuffer, _ t: AVAudioTime) {
            let n = Int(b.frameLength), p = b.floatChannelData!
            let x = (0..<n).map { 0.5 * (p[0][$0] + p[1][$0]) }
            lock.lock(); parts.append((Int(t.sampleTime), x)); lock.unlock()
        }
        /// Sound between two moments of the engine's sample clock.
        func sound(_ from: Int, _ count: Int) -> [Float] {
            lock.lock(); defer { lock.unlock() }
            var out = [Float](repeating: 0, count: count)
            for (at, x) in parts { for i in max(0, from - at)..<max(max(0, from - at), min(x.count, from + count - at)) { out[at + i - from] = x[i] } }
            return out
        }
        var start: Int { lock.lock(); defer { lock.unlock() }; return parts.first?.at ?? 0 }
        var end: Int { lock.lock(); defer { lock.unlock() }; return parts.last.map { $0.at + $0.x.count } ?? 0 }
    }

    /// What the engine does by itself when headphones are plugged in or out.
    func stopLikeADeviceChange() {
        queue.sync { Samplers.alone { engine.stop() } }
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
    }

    func mute() { queue.sync { engine.mainMixerNode.outputVolume = 0 } }

    func tape() -> (original: Tape, melody: Tape, bass: Tape) {
        let a = Tape(), b = Tape(), c = Tape()
        for (n, t) in [(originalMixer, a), (melody.mixer, b), (bass.mixer, c)] {
            n.removeTap(onBus: 0)
            n.installTap(onBus: 0, bufferSize: 1024, format: nil) { t.add($0, $1) }
        }
        return (a, b, c)
    }

    var details: String { queue.sync { String(format: "stretch latency %.1f ms, output latency %.1f ms, rate %.2f", stretch.latency * 1000, engine.outputNode.presentationLatency * 1000, rate) } }
}
