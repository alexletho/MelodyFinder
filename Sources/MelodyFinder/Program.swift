import AppKit

/// Runs a helper program and collects what it writes. Cancelling the task ends the program.
enum Program {
    /// Programs and folders of work in progress. Quitting the app skips the usual cleaning up, so it's done here.
    private final class Unfinished: @unchecked Sendable {
        private let lock = NSLock()
        private var programs: [ObjectIdentifier: Process] = [:], folders: Set<URL> = []
        init() {
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [self] _ in
                lock.lock()
                defer { lock.unlock() }
                for p in programs.values where p.isRunning { p.terminate() }
                for f in folders { try? FileManager.default.removeItem(at: f) }
            }
        }
        func add(_ p: Process) { lock.lock(); programs[ObjectIdentifier(p)] = p; lock.unlock() }
        func remove(_ p: Process) { lock.lock(); programs[ObjectIdentifier(p)] = nil; lock.unlock() }
        func add(_ f: URL) { lock.lock(); folders.insert(f); lock.unlock() }
        func remove(_ f: URL) { lock.lock(); folders.remove(f); lock.unlock() }
    }
    private static let unfinished = Unfinished()

    /// A new temporary folder, for as long as `work` takes.
    static func withFolder<T>(_ work: (URL) async throws -> T) async throws -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("melody-" + UUID().uuidString)
        unfinished.add(dir)
        defer { try? FileManager.default.removeItem(at: dir); unfinished.remove(dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try await work(dir)
    }

    struct Result { var code: Int32; var output: String; var errors: String }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var line = Data()
        func add(_ d: Data, _ onLine: ((String) -> Void)?) {
            lock.lock()
            data.append(d)
            var lines: [String] = []
            for b in d {
                if b == 10 || b == 13 { lines.append(String(decoding: line, as: UTF8.self)); line = Data() } else { line.append(b) }
            }
            lock.unlock()
            if let onLine { lines.forEach(onLine) }
        }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }

    static func run(_ program: URL, _ arguments: [String], onLine: ((String) -> Void)? = nil) async throws -> Result {
        let p = Process()
        p.executableURL = program
        p.arguments = arguments
        let out = Pipe(), err = Pipe(), o = Collector(), e = Collector()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Result, Error>) in
                let group = DispatchGroup()
                // Not `waitUntilExit`: on a background thread it sometimes never came back, though the program had ended.
                group.enter()
                p.terminationHandler = { _ in group.leave() }
                do { try p.run() } catch { p.terminationHandler = nil; group.leave(); c.resume(throwing: error); return }
                unfinished.add(p)
                if Task.isCancelled { p.terminate() }      // cancelled just before it started
                for (pipe, collector) in [(out, o), (err, e)] {
                    group.enter()
                    DispatchQueue.global().async {
                        while true {
                            let d = pipe.fileHandleForReading.availableData
                            if d.isEmpty { break }
                            collector.add(d, onLine)
                        }
                        group.leave()
                    }
                }
                group.notify(queue: .global()) {
                    unfinished.remove(p)
                    c.resume(returning: Result(code: p.terminationStatus, output: o.text, errors: e.text))
                }
            }
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
    }
}
