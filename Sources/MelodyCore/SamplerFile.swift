import Foundation

/// An .exs file: which samples an instrument needs. It's a row of blocks, each with a kind, a length and a name.
public struct SamplerFile {
    /// `name` may be cut to 31 letters, as old Macs did ("Acoustic Guitar_conso#9FC40.caf"). `file` is the whole name.
    public struct Sample: Equatable { public var name, folder, file: String }
    public private(set) var samples: [Sample] = []
    private var data: Data
    private var places: [Int] = []

    public init(_ file: Data) {
        data = Data(file)
        func text(_ from: Int, _ length: Int, before end: Int) -> String {
            guard from < end else { return "" }
            return String(decoding: data[from..<min(end, from + length)].prefix { $0 != 0 }, as: UTF8.self)
        }
        var at = 0
        while at + 84 <= data.count {
            let kind = data[at + 3]
            var size = (0..<4).reduce(0) { $0 | Int(data[at + 4 + $1]) << (8 * $1) }
            if kind & 0x80 != 0 { size &= 0x7fff }          // files from before 2014 mark the length too
            let end = at + 84 + size
            guard end <= data.count else { break }
            if kind & 0x0f == 3 {
                let name = text(at + 20, 64, before: end), file = text(at + 420, 256, before: end)
                samples.append(Sample(name: name, folder: text(at + 164, 256, before: end), file: file.isEmpty ? name : file))
                places.append(at + 20)
            }
            at = end
        }
    }

    /// Whether every sample is there. True when the file names none, as then nothing speaks against it.
    public func isComplete(exists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> Bool {
        samples.allSatisfy { exists($0.folder + "/" + $0.file) }
    }

    /// The same instrument with whole names instead of cut ones, or nil if none is cut. Apple's sampler looks only for the first name.
    public var withWholeNames: Data? {
        var new = data
        for (s, at) in zip(samples, places) where s.name != s.file && s.file.utf8.count < 64 {
            new.replaceSubrange(at..<at + 64, with: Data(s.file.utf8) + Data(count: 64 - s.file.utf8.count))
        }
        return new == data ? nil : new
    }
}
