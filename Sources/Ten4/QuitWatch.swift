import AppKit
import Darwin
import os
import Ten4Signal

/// Names whoever tells Ten4 to quit with a signal. A plain SIGTERM leaves no crash report and nothing in
/// Ten4's own log, so each one is recorded with the sender's PID and program in
/// ~/Library/Application Support/Ten4/exits.jsonl (last 200 kept) and in the system log
/// (`log show --last 1d --predicate 'process == "Ten4" AND category == "quit"'`).
///
/// The signal handler (Ten4Signal, in C) only writes the raw sender PID to a non-blocking pipe. A thread
/// blocked on that pipe looks the sender up while it is most likely still running, records it, then quits
/// the app normally.
enum QuitWatch {
    /// Changed only by the `--quit-watch-test` hook, before install().
    static var url = Config.supportDir.appendingPathComponent("exits.jsonl")
    static let keepLines = 200
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Ten4", category: "quit")

    struct Entry: Codable {
        var date = Date()
        var signal: String
        var senderPID: Int32
        var senderUID: UInt32
        /// Program path of the sender and of its parent, when they could still be looked up.
        var sender: String?
        var senderParentPID: Int32?
        var senderParent: String?
    }

    /// One handler for every signal that means "please quit". Ones already ignored (nohup) stay ignored.
    static let signals: [Int32] = [SIGTERM, SIGHUP, SIGINT]

    static func install() {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { log.error("quit watch off: pipe failed (errno \(errno))"); return }
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        // The handler must never block: a full pipe drops the extra signal instead.
        _ = fcntl(fds[1], F_SETFL, fcntl(fds[1], F_GETFL) | O_NONBLOCK)
        let reader = Thread { waitForSignal(fds[0]) }
        reader.name = "ten4.quit-watch"
        reader.start()
        _ = ten4_install_quit_handler(fds[1], signals, Int32(signals.count))
    }

    private static func waitForSignal(_ fd: Int32) {
        var msg = ten4_quit_message()
        let size = MemoryLayout<ten4_quit_message>.size
        while true {
            let n = withUnsafeMutableBytes(of: &msg) { read(fd, $0.baseAddress, size) }
            if n == size { break }
            if n < 0, errno == EINTR { continue }
            return // pipe closed or broken: nothing to wait for
        }
        let sig = msg.signal
        let name = sig == SIGTERM ? "SIGTERM" : sig == SIGHUP ? "SIGHUP" : sig == SIGINT ? "SIGINT" : "signal \(sig)"
        var entry = Entry(signal: name, senderPID: msg.pid, senderUID: msg.uid)
        if msg.pid > 0 {
            entry.sender = path(of: msg.pid)
            var info = proc_bsdinfo()
            let got = proc_pidinfo(msg.pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            if got == Int32(MemoryLayout<proc_bsdinfo>.size) {
                entry.senderParentPID = Int32(info.pbi_ppid)
                entry.senderParent = path(of: Int32(info.pbi_ppid))
            }
        }
        let parentPID = entry.senderParentPID.map(String.init) ?? "?"
        log.notice("""
            Ten4 got \(name, privacy: .public) from pid \(msg.pid, privacy: .public) \
            (\(entry.sender ?? "gone", privacy: .public)), parent pid \(parentPID, privacy: .public) \
            (\(entry.senderParent ?? "?", privacy: .public)); quitting
            """)
        append(entry)
        // Quit the usual way on the main thread (applicationWillTerminate stops any `claude` run).
        // Without an app (test hooks) just exit. If the main thread is stuck, still go within 2 s.
        DispatchQueue.main.async {
            if let app = NSApp { app.terminate(nil) } else { Claude.stopAll(); exit(0) }
        }
        Thread.sleep(forTimeInterval: 2)
        log.error("main thread didn't quit within 2 s of \(name, privacy: .public); forcing exit")
        Claude.stopAll()
        _exit(1)
    }

    private static func path(of pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    /// One O_APPEND write per line, after trimming the file to the last keepLines - 1 lines.
    private static func append(_ e: Entry) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(e) else { return }
        line.append(0x0A)
        trim()
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = line.withUnsafeBytes { buf in
            var n: Int
            repeat { n = write(fd, buf.baseAddress, buf.count) } while n < 0 && errno == EINTR
            return n
        }
    }

    private static func trim() {
        guard let data = try? Data(contentsOf: url) else { return }
        let lines = data.split(separator: 0x0A)
        guard lines.count >= keepLines else { return }
        var kept = Data()
        for l in lines.suffix(keepLines - 1) { kept.append(l); kept.append(0x0A) }
        try? kept.write(to: url, options: .atomic)
    }
}
