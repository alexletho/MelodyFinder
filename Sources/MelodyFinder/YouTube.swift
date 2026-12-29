import CryptoKit
import Foundation
import MelodyCore

/// Gets the sound of a YouTube video with yt-dlp, which is downloaded once and kept up to date.
final class YouTube {
    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Melody Finder/Tools")
    private static var ytdlp: URL { folder.appendingPathComponent("yt-dlp") }
    private static var deno: URL { folder.appendingPathComponent("deno") }

    static var isReady: Bool {
        FileManager.default.isExecutableFile(atPath: ytdlp.path) && FileManager.default.isExecutableFile(atPath: deno.path)
    }

    static func recording(link: String, section: TimeSection? = nil, status: @escaping (Double, String) -> Void) async throws -> Recording {
        guard let id = YouTubeLink.videoID(in: link) else { throw AppError("That doesn't look like a link to a YouTube video.") }
        if !isReady { try await install(status) }
        status(0, "Getting the sound from YouTube")
        do {
            return try await fetch(id, section, status)
        } catch {
            try Task.checkCancellation()
            if let e = error as? AppError, e.isFinal { throw e }
            // YouTube changes often; a newer yt-dlp usually fixes it.
            status(0, "Updating the YouTube helper")
            guard let r = try? await Program.run(ytdlp, ["-U"]), r.output.contains("Updated yt-dlp") else { throw error }
            return try await fetch(id, section, status)
        }
    }

    private static func fetch(_ id: String, _ section: TimeSection?, _ status: @escaping (Double, String) -> Void) async throws -> Recording {
        try await Program.withFolder { try await fetch(id, section, into: $0, status) }
    }

    private static func fetch(_ id: String, _ section: TimeSection?, into dir: URL, _ status: @escaping (Double, String) -> Void) async throws -> Recording {
        let r = try await Program.run(ytdlp, [
            "--ignore-config", "--encoding", "utf-8", "--no-playlist", "--no-warnings", "--newline", "--progress",
            "--js-runtimes", "deno:" + deno.path, "--fixup", "never",
            "--match-filters", "!is_live", "-f", "ba[ext=m4a]/ba[acodec^=mp4a]/b[ext=mp4]",
            "--print", "after_move:title:%(title)s", "-o", dir.path + "/sound.%(ext)s",
            "https://www.youtube.com/watch?v=" + id,
        ]) { line in
            guard line.hasPrefix("[download]"), let p = line.split(separator: " ").first(where: { $0.hasSuffix("%") }),
                  let v = Double(p.dropLast()) else { return }
            status(v / 100, "Getting the sound from YouTube")
        }
        try Task.checkCancellation()
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        guard r.code == 0, let file = files.first(where: { $0.lastPathComponent.hasPrefix("sound.") && $0.pathExtension != "part" }) else {
            throw explain(r.errors)
        }
        let title = r.output.split(separator: "\n").last { $0.hasPrefix("title:") }.map { String($0.dropFirst(6)) }
        return try await Recording.load(file, name: title ?? "YouTube video", section: section)
    }

    private static func explain(_ errors: String) -> AppError {
        let line = errors.split(separator: "\n").last { $0.contains("ERROR") }.map(String.init) ?? ""
        if line.contains("Private video") || line.contains("unavailable") { return AppError("YouTube says this video isn't available. Check the link.", isFinal: true) }
        if line.contains("Sign in") { return AppError("YouTube wants a sign-in for this video, so I can't get its sound.") }
        if line.contains("resolve") || line.contains("Unable to download") { return AppError("I couldn't reach YouTube. Check the internet connection.") }
        return line.isEmpty ? AppError("YouTube gave no sound for this video. Live streams don't work.", isFinal: true)
            : AppError("YouTube: " + line.replacingOccurrences(of: "ERROR: ", with: ""))
    }

    // MARK: helper programs

    private static func install(_ status: @escaping (Double, String) -> Void) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = "Setting up YouTube (only this once, about 80 MB)"
        status(0, text)
        let y = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/"
        let program = try await download(y + "yt-dlp_macos", sums: y + "SHA2-256SUMS", name: "yt-dlp_macos")
        try place(program, at: ytdlp)
        status(0.5, text)
        #if arch(arm64)
        let zipName = "deno-aarch64-apple-darwin.zip"
        #else
        let zipName = "deno-x86_64-apple-darwin.zip"
        #endif
        let d = "https://github.com/denoland/deno/releases/latest/download/" + zipName
        let zip = try await download(d, sums: d + ".sha256sum", name: zipName)
        defer { try? FileManager.default.removeItem(at: zip) }
        let r = try await Program.run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-oq", zip.path, "deno", "-d", folder.path])
        guard r.code == 0 else { throw AppError("Setting up YouTube didn't work: " + r.errors) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deno.path)
        status(1, text)
    }

    private static func place(_ file: URL, at target: URL) throws {
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: file, to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
    }

    /// Downloads a file and checks it against the checksum its makers publish.
    private static func download(_ link: String, sums: String, name: String) async throws -> URL {
        func ok(_ r: URLResponse) throws {
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw AppError("I couldn't download the YouTube helper. Try again later.") }
        }
        let (list, r1) = try await URLSession.shared.data(from: URL(string: sums)!)
        try ok(r1)
        let (temp, r2) = try await URLSession.shared.download(from: URL(string: link)!)
        try ok(r2)
        let hash = SHA256.hash(data: try Data(contentsOf: temp, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        let expected = String(decoding: list, as: UTF8.self).split(separator: "\n").first {
            $0.split(separator: " ").last.map { $0.trimmingCharacters(in: ["*", "\r"]) } == name
        }?.split(separator: " ").first.map(String.init)
        guard expected == hash else {
            try? FileManager.default.removeItem(at: temp)
            throw AppError("The YouTube helper arrived damaged, so I didn't use it. Try again.")
        }
        let kept = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: temp, to: kept)
        return kept
    }
}
