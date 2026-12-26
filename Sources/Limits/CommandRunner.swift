import Foundation
import LimitsCore

/// Runs a service's own program and returns what it printed.
enum CommandRunner {
    /// An app that starts from Finder does not get the shell's PATH, so the usual places are listed here.
    private static var folders: [String] {
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin", "\(home)/.grok/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.bun/bin",
                "\(home)/.volta/bin", "\(home)/.npm-global/bin", "\(home)/bin", "/usr/bin", "/bin"]
            + nodeVersions(home)
    }

    /// nvm keeps programs in a folder per Node version. The newest one goes first.
    private static func nodeVersions(_ home: String) -> [String] {
        let root = "\(home)/.nvm/versions/node"
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        return versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(root)/\($0)/bin" }
    }

    static func locate(_ tool: String) -> URL? {
        folders.map { URL(fileURLWithPath: $0).appendingPathComponent(tool) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// A program that is signed out may open its sign-in page in the browser, and here that would
    /// happen at every refresh. It finds this `open`, which does nothing, before the real one.
    private static func makeSilentOpen() throws -> URL {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("quiet", isDirectory: true)
        let open = folder.appendingPathComponent("open")
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try "#!/bin/sh\nexit 0\n".write(to: open, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: open.path)
        return open
    }

    static func output(of command: Command) async throws -> String {
        guard let program = locate(command.tool) else {
            throw FetchError.forbidden("Не нашёл \(command.name) на этом Mac")
        }
        if let check = command.check {
            let answer = try await run(program, check.arguments, command.environment, [], timeout: 10)
            guard check.passes(answer) else { throw FetchError.forbidden("Обновите \(command.name): эта версия не умеет показывать лимиты") }
        }
        let output = try await run(program, command.arguments, command.environment, command.conversation, timeout: 40)
        // These programs print nothing, or only an error, when nobody is signed in.
        if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw FetchError.notSignedIn }
        return output
    }

    private static func run(_ program: URL, _ arguments: [String], _ environment: [String: String],
                            _ conversation: [Command.Step], timeout: Double) async throws -> String {
        let silentOpen = try makeSilentOpen()
        defer { try? FileManager.default.removeItem(at: silentOpen.deletingLastPathComponent().deletingLastPathComponent()) }
        let path = ([silentOpen.deletingLastPathComponent().path] + folders).joined(separator: ":")
        let session = Session(program: program, arguments: arguments, environment: environment, path: path, silentOpen: silentOpen.path)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let answer = FirstAnswer(continuation)
                DispatchQueue.global(qos: .utility).async {
                    answer.give(Result { try session.run(conversation) })
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                    session.stop()
                    // A helper of the program can keep its output open. The app must not wait for that.
                    answer.give(.failure(FetchError.forbidden("Программа сервиса не ответила вовремя")))
                }
            }
        } onCancel: {
            session.stop()
        }
    }

    /// The answer or the timeout, whichever comes first.
    private final class FirstAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String, any Error>?

        init(_ continuation: CheckedContinuation<String, any Error>) { self.continuation = continuation }

        func give(_ result: Result<String, any Error>) {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(with: result)
        }
    }

    /// What the program has printed so far. The end of the program ends it as well: a helper
    /// that the program leaves behind can keep the output open for hours.
    private final class Printed: @unchecked Sendable {
        private let condition = NSCondition()
        private var data = Data()
        private var hasEnded = false
        private static let maxBytes = 1 << 20

        func add(_ chunk: Data) {
            condition.withLock {
                guard !hasEnded else { return }
                if chunk.count > Self.maxBytes - data.count {
                    data.removeAll()
                    hasEnded = true
                } else {
                    data.append(chunk)
                    if chunk.isEmpty { hasEnded = true }
                }
                condition.broadcast()
            }
        }

        func end() { add(Data()) }

        var count: Int { condition.withLock { data.count } }
        var text: String { condition.withLock { String(decoding: data, as: UTF8.self) } }

        /// Waits for the end, or for a whole line of JSON with this text after the given place.
        func wait(for answer: String? = nil, after start: Int = 0) {
            condition.withLock {
                while !hasEnded {
                    let fresh = String(decoding: data.dropFirst(start), as: UTF8.self)
                    if let answer, fresh.split(whereSeparator: \.isNewline).contains(where: { line in
                        if answer.hasPrefix("\"id\":"), let id = Int(answer.dropFirst(5)) {
                            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return false }
                            return object["id"] as? Int == id
                        }
                        return line.contains(answer) && line.hasSuffix("}")
                    }) { break }
                    condition.wait()
                }
            }
        }
    }

    /// One run of the program. Only `stop` is called from another thread, and it is
    /// safe there: it does nothing but send signals.
    private final class Session: @unchecked Sendable {
        private let process = Process()
        private let input = Pipe()
        private let output = Pipe()
        private let printed = Printed()

        init(program: URL, arguments: [String], environment: [String: String], path: String, silentOpen: String) {
            process.executableURL = program
            process.arguments = arguments
            // The programs get no API keys from the app's own surroundings: a key would
            // replace the subscription that the person signed in with.
            var variables = ["HOME": NSHomeDirectory(), "PATH": path, "LANG": "en_US.UTF-8", "TMPDIR": NSTemporaryDirectory(),
                             "USER": NSUserName(), "LOGNAME": NSUserName(), "TERM": "dumb", "BROWSER": silentOpen]
            variables.merge(environment) { $1 }
            process.environment = variables
            process.currentDirectoryURL = FileManager.default.temporaryDirectory
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            input.reportsBrokenPipe()
        }

        func stop() {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { [self] in
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }

        func run(_ conversation: [Command.Step]) throws -> String {
            process.standardInput = conversation.isEmpty ? FileHandle.nullDevice : input
            let printed = printed, reader = output.fileHandleForReading
            reader.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil }
                printed.add(chunk)
            }
            process.terminationHandler = { _ in
                // The last lines may still be on their way.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { printed.end() }
            }
            defer {
                reader.readabilityHandler = nil
                try? reader.close()
            }
            do { try process.run() } catch { throw FetchError.forbidden("Не получилось запустить программу сервиса") }
            for step in conversation {
                let start = printed.count
                guard (try? input.fileHandleForWriting.write(contentsOf: Data((step.send + "\n").utf8))) != nil else { break }
                if let answer = step.answer { printed.wait(for: answer, after: start) }
            }
            if conversation.isEmpty { printed.wait() } else { try? input.fileHandleForWriting.close() }
            stop()
            process.waitUntilExit()
            return printed.text
        }
    }
}

extension Pipe {
    /// Without this, writing to a program that has already ended would end the app as well.
    func reportsBrokenPipe() { _ = fcntl(fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) }
}
