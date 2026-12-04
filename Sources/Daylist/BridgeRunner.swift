import AppKit
import Foundation

enum DaylistError: LocalizedError {
    case message(String)
    case temporary(String)
    case codexMissing
    case signInRequired
    var errorDescription: String? {
        switch self {
        case .message(let value), .temporary(let value): return value
        case .codexMissing: return "Install ChatGPT for Mac or Codex CLI, then check Daylist’s connections again."
        case .signInRequired: return "Sign in with ChatGPT in Connections to resume checking your sources."
        }
    }
}

enum CodexExecutable {
    static func resolve(_ configured: String, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        desktop: URL?) -> URL? {
        let requested = NSString(string: configured.trimmingCharacters(in: .whitespacesAndNewlines)).expandingTildeInPath
        if requested.hasPrefix("/"), isExecutable(at: requested) {
            return URL(fileURLWithPath: requested)
        }
        var candidates = [
            home.appendingPathComponent(".local/bin/codex").path,
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex"
        ]
        if let desktop {
            candidates.append(desktop.appendingPathComponent("Contents/Resources/codex-cli/bin/codex").path)
        }
        return candidates.first(where: isExecutable(at:)).map { URL(fileURLWithPath: $0) }
    }

    static func isExecutable(at path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }
}

final class BridgeRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var didCancel: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let child = process
        lock.unlock()
        if let child, child.isRunning { child.terminate() }
    }

    func run(command: String, request: Data, codex: String,
             batch: (@MainActor @Sendable (Data) async throws -> Void)? = nil,
             progress: @escaping @MainActor @Sendable (String) -> Void) async throws -> Data {
        try await withTaskCancellationHandler {
            do { return try await execute(command: command, request: request, codex: codex, batch: batch, progress: progress) }
            catch { try Task.checkCancellation(); throw error }
        } onCancel: { self.cancel() }
    }

    private func performIO<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    private func execute(command: String, request: Data, codex: String,
                         batch: (@MainActor @Sendable (Data) async throws -> Void)?,
                         progress: @escaping @MainActor @Sendable (String) -> Void) async throws -> Data {
        var codexArguments: [String] = []
        if command != "provider-models", command != "provider-test" {
            let desktop = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
            guard let codexExecutable = CodexExecutable.resolve(codex, desktop: desktop) else { throw DaylistError.codexMissing }
            codexArguments = ["--codex", codexExecutable.path]
        }
        guard let script = Bundle.main.url(forResource: "daylist_bridge", withExtension: "py")
                ?? Bundle.module.url(forResource: "daylist_bridge", withExtension: "py") else {
            throw DaylistError.message("The Daylist helper is missing. Rebuild the app.")
        }
        let python: URL
        if Bundle.main.bundleURL.pathExtension == "app" {
            #if arch(arm64)
            let architecture = "arm64"
            #else
            let architecture = "x86_64"
            #endif
            guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("Python/\(architecture)/bin/python3"),
                  CodexExecutable.isExecutable(at: bundled.path) else {
                throw DaylistError.message("Daylist’s bundled runtime is missing. Reinstall Daylist and try again.")
            }
            python = bundled
        } else {
            python = URL(fileURLWithPath: "/usr/bin/python3")
        }
        let child = Process()
        child.executableURL = python
        child.arguments = ["-E", "-s", "-B", "-u", script.path, command] + codexArguments
        let input = Pipe(), output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        child.environment = environment
        defer {
            if child.isRunning { child.terminate() }
            lock.withLock { process = nil }
            try? output.fileHandleForReading.close()
        }
        try await performIO { [self] in
            try lock.withLock {
                if cancelled { throw CancellationError() }
                try child.run()
                process = child
            }
            try input.fileHandleForWriting.write(contentsOf: request)
            try input.fileHandleForWriting.close()
        }
        var buffer = Data(), result: Data?, failure: DaylistError?
        var lastProgress: ContinuousClock.Instant?
        func consume(_ line: Data) async throws {
            try Task.checkCancellation()
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let type = event["type"] as? String else { return }
            if type == "progress", let message = event["message"] as? String {
                let now = ContinuousClock.now
                if command != "scan" || lastProgress.map({ $0.duration(to: now) >= .milliseconds(160) }) != false {
                    lastProgress = now
                    await progress(message)
                }
            }
            if type == "authorization", command == "sign-in" {
                guard let value = event["url"] as? String, let url = URL(string: value),
                      url.scheme == "https", let host = url.host, ["auth.openai.com", "chatgpt.com"].contains(host),
                      url.user == nil, url.password == nil, url.port == nil else {
                    throw DaylistError.message("Codex returned an unexpected sign-in link. Update Codex and try again.")
                }
                let opened = await MainActor.run { !didCancel && NSWorkspace.shared.open(url) }
                if !opened && !didCancel { throw DaylistError.message("Couldn’t open the browser for sign-in.") }
            }
            if type == "error", let message = event["message"] as? String {
                if event["code"] as? String == "sign_in_required" {
                    failure = .signInRequired
                } else {
                    failure = event["retryable"] as? Bool == true ? .temporary(message) : .message(message)
                }
            }
            if type == "batch", let batch {
                guard let value = event["result"] else { throw DaylistError.message("The scan returned an invalid checkpoint.") }
                let data = try JSONSerialization.data(withJSONObject: value)
                try await batch(data)
            }
            if type == "result", let value = event["result"] {
                result = try? JSONSerialization.data(withJSONObject: value)
            }
        }
        while true {
            let data = try await performIO { output.fileHandleForReading.availableData }
            if data.isEmpty { break }
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 10) {
                try await consume(Data(buffer[..<newline]))
                buffer.removeSubrange(...newline)
            }
            if buffer.count > 64 * 1024 * 1024 { child.terminate(); throw DaylistError.message("The scan response was too large.") }
        }
        if !buffer.isEmpty { try await consume(buffer) }
        try await performIO { child.waitUntilExit() }
        if didCancel { throw CancellationError() }
        if let failure { throw failure }
        guard child.terminationStatus == 0, let result else {
            throw DaylistError.temporary("The scan helper stopped before it finished.")
        }
        return result
    }
}
