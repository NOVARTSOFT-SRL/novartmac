import Foundation

/// Runs a command line tool and waits for it. Never call it on the main thread.
enum Tool {
    struct Result: Sendable { let ok: Bool; let data: Data; let error: String; var text: String { String(decoding: data, as: UTF8.self) } }

    /// Apps get a very short PATH; these tools look for their own helpers.
    static var environment: [String: String] {
        var env = Paths.env
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:\(Paths.home)/.docker/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        return env
    }

    static func run(_ path: String, _ arguments: [String], timeout: Double) -> Result {
        // Output goes to files, not pipes: `docker desktop start` can leave a helper running that would keep a pipe open forever.
        let files = FileManager.default, base = NSTemporaryDirectory() + "novartmac-" + UUID().uuidString, paths = [base + ".out", base + ".err"]
        defer { paths.forEach { try? files.removeItem(atPath: $0) } }
        paths.forEach { _ = files.createFile(atPath: $0, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let out = FileHandle(forWritingAtPath: paths[0]), let err = FileHandle(forWritingAtPath: paths[1]) else {
            return Result(ok: false, data: Data(), error: "Temporary files can’t be written")
        }
        let p = Process(), ended = DispatchSemaphore(value: 0)
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.environment = environment
        // Compose looks for a project file in the current folder; there is none here.
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        p.terminationHandler = { _ in ended.signal() }
        do { try p.run() } catch { return Result(ok: false, data: Data(), error: error.localizedDescription) }
        if ended.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            if ended.wait(timeout: .now() + 5) == .timedOut { kill(p.processIdentifier, SIGKILL) }
            return Result(ok: false, data: Data(), error: "It took too long and was stopped")
        }
        let message = String(decoding: files.contents(atPath: paths[1]) ?? Data(), as: UTF8.self)
        return Result(ok: p.terminationStatus == 0, data: files.contents(atPath: paths[0]) ?? Data(), error: message.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// A command that keeps running and reports line by line, such as `docker events`.
@MainActor
final class LineStream {
    private let process = Process(), input = Pipe(), output = Pipe()

    /// `end` is called when the tool stops by itself, not after `stop()`.
    init?(_ path: String, _ arguments: [String], line: @escaping @MainActor (String) -> Void, end: @escaping @MainActor () -> Void) {
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The shell waits until its input closes, which happens however this app ends, and then stops the tool. So nothing is ever left running.
        process.arguments = ["-c", "\"$0\" \"$@\" & p=$!; exec >&-; read -r _; kill $p 2>/dev/null", path] + arguments
        process.environment = Tool.environment
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let buffer = LineBuffer()
        output.fileHandleForReading.readabilityHandler = { [weak self] file in
            let data = file.availableData
            guard !data.isEmpty else {
                file.readabilityHandler = nil
                DispatchQueue.main.async { MainActor.assumeIsolated { if let self { self.stop(); end() } } }
                return
            }
            let lines = buffer.add(data)
            if !lines.isEmpty { DispatchQueue.main.async { MainActor.assumeIsolated { if self != nil { lines.forEach(line) } } } }
        }
        do { try process.run() } catch { return nil }
    }

    func stop() {
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
    }

    /// Used only by the one queue that reads the output.
    private final class LineBuffer: @unchecked Sendable {
        private var rest = Data()
        func add(_ data: Data) -> [String] {
            rest += data
            var parts = rest.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            rest = Data(parts.removeLast())
            return parts.map { String(decoding: $0, as: UTF8.self) }.filter { !$0.isEmpty }
        }
    }
}
