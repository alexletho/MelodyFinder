import Foundation

public enum YouTubeLink {
    /// The 11-character video id of the first YouTube link in the text, or nil when there is none.
    public static func videoID(in text: String) -> String? {
        for word in text.split(whereSeparator: \.isWhitespace) {
            if let id = id(ofLink: String(word)) { return id }
        }
        return nil
    }

    /// The part of the video that the text asks for: "link 1:20-2:05", "link from 1:20 to 2:05", "link until 2:05",
    /// or the start time inside the link itself. Times beside the link win.
    public static func section(in text: String) -> TimeSection? {
        var inLink: (start: Double?, end: Double?) = (nil, nil)
        var times: [Double] = []
        var endOnly = false
        for word in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            if id(ofLink: word) != nil {
                inLink = linkTimes(word)
                continue
            }
            var spaced = word.lowercased()
            for dash in ["-", "–", "—", "−"] { spaced = spaced.replacingOccurrences(of: dash, with: " - ") }
            for part in spaced.split(separator: " ") {
                let p = part.trimmingCharacters(in: CharacterSet(charactersIn: "()[],;."))
                if ["-", "to", "until", "till"].contains(p) {
                    if times.isEmpty { endOnly = true }
                } else if Double(p) == nil, let t = seconds(p) {      // a bare number could be anything
                    times.append(t)
                }
            }
        }
        var start = inLink.start ?? 0, end = inLink.end
        if let first = times.first {
            if endOnly { end = first } else { start = first; end = times.count > 1 ? times[1] : nil }
        }
        return start == 0 && end == nil ? nil : TimeSection(start: start, end: end)
    }

    /// Reads "1:20", "1:02:03", "80", "80s" or "1m20s".
    public static func seconds(_ text: String) -> Double? {
        let s = text.trimmingCharacters(in: .whitespaces).lowercased()
        func number(_ x: Substring) -> Int? {
            !x.isEmpty && x.count <= 6 && x.allSatisfy { $0.isASCII && $0.isNumber } ? Int(x) : nil
        }
        if s.contains(":") {
            let parts = s.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 || parts.count == 3 else { return nil }
            var total = 0
            for (i, p) in parts.enumerated() {
                guard let n = number(p), i == 0 || (n < 60 && p.count == 2) else { return nil }
                total = total * 60 + n
            }
            return Double(total)
        }
        if let n = number(s[...]) { return Double(n) }
        var rest = s[...], total = 0
        for (unit, size) in [("h", 3600), ("m", 60), ("s", 1)] {
            guard let i = rest.firstIndex(of: Character(unit)) else { continue }
            guard let n = number(rest[..<i]) else { return nil }
            total += n * size
            rest = rest[rest.index(after: i)...]
        }
        return rest.isEmpty && !s.isEmpty ? Double(total) : nil
    }

    private static func linkTimes(_ link: String) -> (start: Double?, end: Double?) {
        guard var c = URLComponents(string: link) else { return (nil, nil) }
        var items = c.queryItems ?? []
        if let f = c.fragment { c.query = f; items += c.queryItems ?? [] }
        func time(_ names: [String]) -> Double? { items.first { names.contains($0.name) }?.value.flatMap(seconds) }
        return (time(["t", "start"]), time(["end"]))
    }

    private static func id(ofLink link: String) -> String? {
        var s = link
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") { s = "https://" + s }
        guard let c = URLComponents(string: s), var host = c.host?.lowercased() else { return nil }
        for p in ["www.", "m.", "music."] where host.hasPrefix(p) { host.removeFirst(p.count) }
        let parts = c.path.split(separator: "/").map(String.init)
        var id: String?
        if host == "youtu.be" {
            id = parts.first
        } else if host == "youtube.com" || host == "youtube-nocookie.com" {
            if parts.first == "watch" {
                id = c.queryItems?.first { $0.name == "v" }?.value
            } else if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]) {
                id = parts[1]
            }
        }
        guard let id, id.count == 11, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return id
    }
}

/// A part of a recording, in seconds. Without an end it runs to the end.
public struct TimeSection: Equatable, Sendable {
    public var start: Double
    public var end: Double?
    public init(start: Double, end: Double? = nil) { self.start = start; self.end = end }
}

/// "1:20", or "1:02:03" from an hour on.
public func clock(_ s: Double) -> String {
    let n = max(0, Int(s + 0.01))       // a sound that ends a few samples early still ends at 0:55
    let tail = String(format: "%02d", n % 60)
    return n < 3600 ? "\(n / 60):" + tail : "\(n / 3600):" + String(format: "%02d", n / 60 % 60) + ":" + tail
}
