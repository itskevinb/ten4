import AppKit
import Darwin
import os

/// Names whoever tells Ten4 to quit with a signal. A plain SIGTERM leaves no crash report and nothing in
/// Ten4's own log, so each one is recorded with the sender's PID and program in
/// ~/Library/Application Support/Ten4/exits.jsonl and in the system log
/// (`log show --last 1d --predicate 'process == "Ten4" AND category == "quit"'`).
///
/// The signal handler only writes the raw sender PID to a pipe (async-signal-safe). A thread blocked on that
/// pipe looks the sender up while it is most likely still running, records it, then quits the app normally.
enum QuitWatch {
    static let url = Config.supportDir.appendingPathComponent("exits.jsonl")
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

    /// One handler for every signal that means "please quit".
    static let signals: [Int32] = [SIGTERM, SIGHUP, SIGINT]

    static func install() {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { log.error("quit watch off: pipe failed (errno \(errno))"); return }
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        quitPipeWrite = fds[1]
        let reader = Thread { waitForSignal(fds[0]) }
        reader.name = "ten4.quit-watch"
        reader.start()

        var action = sigaction()
        action.__sigaction_u.__sa_sigaction = onQuitSignal
        action.sa_flags = SA_SIGINFO
        sigemptyset(&action.sa_mask)
        for sig in signals { sigaction(sig, &action, nil) }
    }

    private static func waitForSignal(_ fd: Int32) {
        var msg = SignalMessage()
        let size = MemoryLayout<SignalMessage>.size
        while true {
            let n = withUnsafeMutableBytes(of: &msg) { read(fd, $0.baseAddress, size) }
            if n == size { break }
            if n < 0, errno == EINTR { continue }
            return // pipe closed or broken: nothing to wait for
        }
        let name = msg.signal == SIGTERM ? "SIGTERM" : msg.signal == SIGHUP ? "SIGHUP" : msg.signal == SIGINT ? "SIGINT" : "signal \(msg.signal)"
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
        // Quit the usual way on the main thread; if that is stuck, still go within 2 s, as the signal asked.
        DispatchQueue.main.async { NSApp.terminate(nil) }
        Thread.sleep(forTimeInterval: 2)
        _exit(0)
    }

    private static func path(of pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    private static func append(_ e: Entry) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(e) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: url)
        }
    }
}

/// What the handler hands the reader thread. Fixed size and well under PIPE_BUF, so one write is atomic.
private struct SignalMessage {
    var signal: Int32 = 0
    var pid: Int32 = 0
    var uid: UInt32 = 0
}

/// Set once by QuitWatch.install() before any handler is installed; only read afterwards.
private var quitPipeWrite: Int32 = -1

/// Runs in signal context: only write(2), which is async-signal-safe. errno is saved and restored.
private let onQuitSignal: @convention(c) (Int32, UnsafeMutablePointer<__siginfo>?, UnsafeMutableRawPointer?) -> Void = { sig, info, _ in
    let saved = errno
    var msg = SignalMessage(signal: sig, pid: info?.pointee.si_pid ?? 0, uid: info?.pointee.si_uid ?? 0)
    _ = withUnsafeBytes(of: &msg) { write(quitPipeWrite, $0.baseAddress, $0.count) }
    errno = saved
}
