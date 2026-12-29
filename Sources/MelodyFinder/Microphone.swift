import AVFoundation
import MelodyCore

/// Records from the microphone and says which note it hears at the moment.
final class Microphone {
    private var engine: AVAudioEngine?
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate = 44100.0
    private(set) var isRecording = false

    /// Called on the main thread with (pitch or nil, loudness 0...1, seconds so far).
    var onChange: ((Double?, Double, Double) -> Void)?

    static func allowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AppError("I can't find a microphone.") }
        rate = format.sampleRate
        samples = []
        let live = LivePitch(sampleRate: rate)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self, let data = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength)
            self.lock.lock()
            self.samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: n))
            let recent = Array(self.samples.suffix(live.windowLength))
            let seconds = Double(self.samples.count) / self.rate
            self.lock.unlock()
            let loud = (recent.reduce(0) { $0 + $1 * $1 } / Float(max(1, recent.count))).squareRoot()
            let pitch = live.pitch(of: recent[...])
            DispatchQueue.main.async { self.onChange?(pitch, min(1, Double(loud) * 6), seconds) }
        }
        try engine.start()
        self.engine = engine
        isRecording = true
    }

    func stop() -> Recording {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRecording = false
        lock.lock()
        defer { lock.unlock() }
        var x = resample(samples, ratio: Recording.sampleRate / rate)
        samples = []
        // Laptop microphones are quiet.
        let peak = x.map(abs).max() ?? 0
        if peak > 0.001 { let g = min(20, 0.7 / peak); x = x.map { $0 * g } }
        let f = DateFormatter()
        f.dateFormat = "d MMM HH.mm"
        return Recording(name: "Recording \(f.string(from: Date()))", left: x, right: x)
    }
}
