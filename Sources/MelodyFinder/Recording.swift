import AVFoundation
import MelodyCore

/// A piece of audio in memory: stereo, 44.1 kHz.
struct Recording {
    static let sampleRate = 44100.0
    static let longest = 12 * 60.0
    var name: String
    var left: [Float]
    var right: [Float]
    var wasShortened = false
    /// Where this part begins in the whole file or video, so that the shown times match it.
    var offset = 0.0

    var duration: Double { Double(left.count) / Self.sampleRate }
    var mono: [Float] { zip(left, right).map { ($0 + $1) * 0.5 } }

    static var format: AVAudioFormat { AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)! }

    var buffer: AVAudioPCMBuffer? {
        guard !left.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(left.count)) else { return nil }
        b.frameLength = AVAudioFrameCount(left.count)
        left.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: left.count) }
        right.withUnsafeBufferPointer { b.floatChannelData![1].update(from: $0.baseAddress!, count: right.count) }
        return b
    }

    /// Reads the sound of an audio or video file, or only a part of it.
    static func load(_ url: URL, name: String? = nil, section: TimeSection? = nil) async throws -> Recording {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else {
            throw AppError("There is no sound I can read in “\(url.lastPathComponent)”.")
        }
        // Only a rough guide: the files from YouTube claim to be twice as long as they are.
        let claimed = (try? await asset.load(.duration).seconds) ?? 0
        let start = section?.start ?? 0
        func startsTooLate() -> AppError {
            let length = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? claimed
            let only = length < start + 0.5 ? "This is only \(clock(length)) long" : "This ends sooner"
            return AppError("\(only), so it can't start at \(clock(start)).", isFinal: true)
        }
        if start > 0, claimed > 0, start > claimed - 0.5 { throw startsTooLate() }
        let wanted = (section?.end ?? .infinity) - start
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: min(longest + 2, wanted), preferredTimescale: 600))
        guard reader.startReading() else { throw reader.error ?? AppError("I couldn't read “\(url.lastPathComponent)”.") }
        var r = Recording(name: name ?? url.deletingPathExtension().lastPathComponent, left: [], right: [])
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: bytes / 4)
            chunk.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
            for i in stride(from: 0, to: chunk.count - 1, by: 2) { r.left.append(chunk[i]); r.right.append(chunk[i + 1]) }
        }
        if reader.status == .failed { throw reader.error ?? AppError("I couldn't read “\(url.lastPathComponent)” to the end.") }
        if r.duration <= 0.5, start > 0 { throw startsTooLate() }
        guard r.duration > 0.5 else { throw AppError("That recording is too short.", isFinal: true) }
        // Up to 2 s more were read, to know whether the music goes on.
        r.wasShortened = r.duration > longest + 1
        let extra = r.left.count - Int(longest * sampleRate)
        if extra > 0 { r.left.removeLast(extra); r.right.removeLast(extra) }
        r.offset = start
        if section != nil { r.name += " (\(clock(start))–\(clock(start + r.duration)))" }
        return r
    }
}
