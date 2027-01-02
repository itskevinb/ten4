import Foundation

/// A note that is saved but not yet known to be in the vault.
struct PendingNote: Codable {
    var id = UUID()
    let text: String
    let said: Date
    /// Seconds from GMT where and when it was said, so a retry from another time zone still gets the right day.
    let offset: Int
    /// Written just before the daily note is: its path, and how many lines like this one it had.
    var attempt: Attempt?
    struct Attempt: Codable {
        let file: String
        let before: Int
    }

    var zone: TimeZone { TimeZone(secondsFromGMT: offset) ?? .gmt }
    private func date(_ format: String) -> String { (try? MomentFormat.string(format, said, zone)) ?? "" }
    var day: String { date("YYYY-MM-DD") }
    var line: String { "- \(date("HH:mm")) \(text)" }
}

/// The notes still waiting, one per line, in Ten4's private folder.
final class PendingNotes {
    private let file: URL
    private let lock = NSLock()

    init(folder: URL) { file = folder.appendingPathComponent("pending-notes.jsonl") }

    func all() throws -> [PendingNote] { try lock.withLock { try load().notes } }

    func change(_ edit: (inout [PendingNote]) -> Void) throws {
        try lock.withLock {
            var (notes, unreadable) = try load()
            edit(&notes)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let lines = try unreadable + notes.map { try encoder.encode($0) }
            let temporary = file.path + ".new"
            let fd = open(temporary, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw NoteProblem.store }
            defer { close(fd) }
            guard fchmod(fd, 0o600) == 0 else { throw NoteProblem.store }
            try Vault.write(Data(lines.flatMap { $0 + [10] }), to: fd)
            guard rename(temporary, file.path) == 0 else { throw NoteProblem.store }
        }
    }

    /// A line this version can't read may still be a note, so it stays in the file.
    private func load() throws -> (notes: [PendingNote], unreadable: [Data]) {
        let data: Data
        do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return ([], []) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var notes = [PendingNote](), unreadable = [Data]()
        for line in data.split(separator: 10) {
            if let note = try? decoder.decode(PendingNote.self, from: line) { notes.append(note) } else { unreadable.append(Data(line)) }
        }
        return (notes, unreadable)
    }
}

/// Adds spoken notes to the daily note of an Obsidian vault. Each is saved privately first and forgotten only
/// once its line has been read back from the vault.
final class VoiceNotes: @unchecked Sendable {
    /// Replaced only by tests.
    nonisolated(unsafe) static var shared = VoiceNotes(folder: Config.supportDir)

    struct Result: Equatable {
        /// false = it couldn't be saved, so nothing was added either.
        var saved = true
        /// Why this note is still waiting. nil = it's in the vault.
        var problem: NoteProblem?
        /// Notes from before: how many were added now, and how many still wait.
        var earlier = 0
        var waiting = 0
        var waitingFor: NoteProblem?
    }

    private let pending: PendingNotes
    private let queue = DispatchQueue(label: "ten4.notes", qos: .userInitiated)

    /// An open editor can save its older copy over the new line before it notices the change. Obsidian merges
    /// once it has noticed, so the line is looked for after a moment, not at once.
    var settle: () -> Void = { Thread.sleep(forTimeInterval: 1) }
    /// How long to wait for a program that is holding the daily note.
    var patience: TimeInterval = 3
    /// How long to wait for an answer. A vault that hangs then keeps the queue, but nobody waits for it.
    var limit: TimeInterval = 5
    var ready: (URL) -> Bool = { url in
        let state = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard state?.isUbiquitousItem == true, let status = state?.ubiquitousItemDownloadingStatus, status != .current else { return true }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        return false
    }

    init(folder: URL) { pending = PendingNotes(folder: folder) }

    /// One line that reads as it was spoken. Behind "- 14:05 " it can't start a heading, list or code block.
    /// %% and $$ would hide or reformat everything after them in Obsidian, so those are broken up.
    static func clean(_ text: String) -> String {
        let spaced = String(String.UnicodeScalarView(text.unicodeScalars.map {
            $0.properties.generalCategory == .control || $0.properties.isWhitespace ? " " : $0
        }))
        return spaced.split(separator: " ").joined(separator: " ")
            .replacingOccurrences(of: #"%(?=%)"#, with: #"%\\"#, options: .regularExpression)
            .replacingOccurrences(of: #"\$(?=\$)"#, with: #"\$\\"#, options: .regularExpression)
    }

    func add(_ text: String, said: Date, zone: TimeZone = .current, vault: String) async -> Result {
        let note = PendingNote(text: Self.clean(text), said: said, offset: zone.secondsFromGMT(for: said))
        do { try pending.change { $0.append(note) } } catch { return Result(saved: false) }
        let (answers, answer) = AsyncStream.makeStream(of: Result.self)
        queue.async { answer.yield(self.flush(vault, new: note.id)) }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
            // It may be in already, with only earlier days left to add.
            let added = (try? self.pending.all().contains { $0.id == note.id }) == false
            answer.yield(added ? Result() : Result(problem: .slow))
        }
        return await answers.first { _ in true } ?? Result(problem: .slow)
    }

    func retry(vault: String) async {
        await withCheckedContinuation { done in
            queue.async {
                let result = self.flush(vault, new: nil)
                if let problem = result.waitingFor { NSLog("Ten4 notes: \(result.waiting) still waiting. \(problem.rawValue)") }
                done.resume()
            }
        }
    }

    private func flush(_ vault: String, new: UUID?) -> Result {
        guard let notes = try? pending.all() else { return Result(problem: new == nil ? nil : .store, waitingFor: .store) }
        // Report a file that isn't downloaded instead of blocking until it is.
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(policy, 0)) }

        var result = Result()
        // By day, so one that can't be written doesn't hold up the others. Newest first: someone is waiting for it.
        for (_, group) in Dictionary(grouping: notes, by: \.day).sorted(by: { $0.key > $1.key }) {
            var left = group, problem: NoteProblem?
            do { try place(&left, in: vault) } catch { problem = error as? NoteProblem ?? .failed }
            let earlier = left.filter { $0.id != new }.count
            result.earlier += group.filter { $0.id != new }.count - earlier
            result.waiting += earlier
            if earlier > 0, result.waitingFor == nil { result.waitingFor = problem }
            if earlier < left.count { result.problem = problem }
        }
        return result
    }

    /// Takes each note out of `notes` once its line is in the vault.
    private func place(_ notes: inout [PendingNote], in path: String) throws {
        let vault = try Vault(path, ready: ready)
        let file = try DailyNote(vault: vault, said: notes[0].said, zone: notes[0].zone)
        for round in 0...3 {
            let there = try Set(notes.filter { try isThere($0, file, vault) }.map(\.id))
            if !there.isEmpty {
                // If this fails, the next try finds the lines again and clears them then.
                try? pending.change { $0.removeAll { there.contains($0.id) } }
                notes.removeAll { there.contains($0.id) }
            }
            if notes.isEmpty { return }
            if round == 3 { break }
            try coordinated(file.url) {
                for i in notes.indices where try !isThere(notes[i], file, vault) {
                    try file.add(notes[i].line) { before in
                        // On disk before the line is, so a note whose line did get written isn't added again.
                        notes[i].attempt = .init(file: file.url.path, before: before)
                        let note = notes[i]
                        do {
                            try pending.change { all in
                                if let at = all.firstIndex(where: { $0.id == note.id }) { all[at] = note }
                            }
                        } catch { throw NoteProblem.store }
                    }
                }
            }
            settle()
        }
        throw NoteProblem.replaced
    }

    /// Whether an earlier try got the line into the file: there is one more than before that try. Just looking
    /// for the line would take a second, identical note for the first.
    private func isThere(_ note: PendingNote, _ file: DailyNote, _ vault: Vault) throws -> Bool {
        guard let attempt = note.attempt else { return false }
        if attempt.file != file.url.path, let old = try vault.read(absolute: attempt.file) {
            return DailyNote.count(note.line, in: old) > attempt.before
        }
        return try file.count(note.line) > attempt.before
    }

    private func coordinated(_ url: URL, _ body: () throws -> Void) throws {
        let coordinator = NSFileCoordinator()
        let giveUp = DispatchWorkItem { coordinator.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: giveUp)
        defer { giveUp.cancel() }
        var failure: NSError?, result: Swift.Result<Void, Error>?
        coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &failure) { _ in
            result = Swift.Result(catching: body)
        }
        guard let result else { throw NoteProblem.busy }
        try result.get()
    }
}
