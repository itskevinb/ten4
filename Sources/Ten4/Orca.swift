import Foundation

/// Runs the Orca command line once to hand a message to a bot.
enum Orca {
    enum Answer: Equatable {
        case exited(Int32, Data)
        /// The program never ran, so nothing was sent.
        case notStarted
        /// No answer in time. The message may have arrived.
        case unanswered
    }

    enum Outcome { case sent, unsure, noSuchBot, paused, botsOff, notRunning, unreachable, notStarted }

    /// Replaced in tests.
    nonisolated(unsafe) static var launch: (String, [String], String) async -> Answer = { await run($0, $1, $2) }

    /// A menu-bar app has almost no PATH, so only full paths count. A configured path is the only one tried.
    static func find(_ configured: String, runnable: (String) -> Bool = isProgram) -> String? {
        let places = configured.isEmpty ? ["~/.local/bin/orca", "/Applications/Orca.app/Contents/Resources/bin/orca"] : [configured]
        return places.map { ($0 as NSString).expandingTildeInPath }.first { $0.hasPrefix("/") && runnable($0) }
    }

    private static func isProgram(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && !folder.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }

    /// The message itself goes through standard input: as an argument it breaks when it starts with dashes.
    static func arguments(bot: String, subject: String) -> [String] {
        ["orchestration", "send", "--from", "ten4-app", "--to", "bot:" + bot, "--type", "handoff",
         "--subject", subject, "--body-file", "-", "--json"]
    }

    /// Only Orca's error code is used. Its message can list every bot, so it is never kept or shown.
    static func outcome(_ answer: Answer) -> Outcome {
        struct Reply: Decodable {
            struct Receipt: Decodable { let messageId: String? }
            struct Detail: Decodable { let requestSent: Bool? }
            struct Failure: Decodable { let code: String, data: Detail? }
            let ok: Bool, result: Receipt?, error: Failure?
        }
        guard case .exited(let status, let output) = answer else { return answer == .notStarted ? .notStarted : .unsure }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: output) else { return .unsure }
        let receipt = reply.result?.messageId?.contains { !$0.isWhitespace } == true
        if status == 0 || receipt { return status == 0 && reply.ok && receipt ? .sent : .unsure }
        switch reply.error?.code {
        case "bot_not_found": return .noSuchBot
        case "bot_paused": return .paused
        case "bots_disabled": return .botsOff
        // Orca says so when the request never left. Any other failure may have come after the message arrived.
        case let code? where reply.error?.data?.requestSent == false: return code == "runtime_unavailable" ? .notRunning : .unreachable
        default: return .unsure
        }
    }

    static func run(_ path: String, _ arguments: [String], _ input: String, timeout: TimeInterval = 15) async -> Answer {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: wait(path, arguments, input, timeout)) }
        }
    }

    /// Blocks its own background thread, never the app.
    private static func wait(_ path: String, _ arguments: [String], _ input: String, _ timeout: TimeInterval) -> Answer {
        let deadline = DispatchTime.now() + timeout
        let stdin = Pipe(), stdout = Pipe()
        // The whole message is in the pipe before the program starts, so it can't get half of one.
        guard fill(stdin.fileHandleForWriting, with: Data(input.utf8)) else { return .notStarted }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = Claude.childEnvironment() // without ORCA_, which would make this some other Orca session
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        let run = Run()
        process.terminationHandler = { _ in run.finish(.exited) }
        // Starting a program can hang too, and has to count against the same deadline.
        DispatchQueue.global().async {
            guard run.start() else { return }
            do { try process.run() } catch { run.finish(.notStarted); return }
            run.started()
            if run.abandoned { stop(process) }
        }
        _ = run.done.wait(timeout: deadline)
        switch run.close() {
        case .exited: return .exited(process.terminationStatus, drain(stdout.fileHandleForReading.fileDescriptor))
        case .notStarted: return .notStarted
        case .running:
            stop(process)
            return .unanswered
        case .starting: return .unanswered // stopped as soon as it has started
        }
    }

    /// Where one run stands, shared by the waiting thread and the launch.
    private final class Run: @unchecked Sendable {
        enum State { case notStarted, starting, running, exited }
        let done = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var state = State.notStarted, closed = false

        var abandoned: Bool { lock.withLock { closed && state != .exited } }
        /// False when time ran out first.
        func start() -> Bool { lock.withLock { if !closed { state = .starting }; return !closed } }
        func started() { lock.withLock { if state == .starting { state = .running } } }
        func finish(_ end: State) {
            lock.withLock { state = end }
            done.signal()
        }
        func close() -> State { lock.withLock { closed = true; return state } }
    }

    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// False if it doesn't fit at once, which only a message far longer than a recording could cause.
    private static func fill(_ handle: FileHandle, with data: Data) -> Bool {
        defer { try? handle.close() }
        let fd = handle.fileDescriptor
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == data.count
    }

    /// What the program printed, without waiting for anything it left behind.
    private static func drain(_ fd: Int32) -> Data {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var out = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { return out }
            out.append(buffer, count: count)
        }
    }
}
