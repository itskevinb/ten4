import Foundation

/// One line per utterance in ~/Library/Application Support/Ten4/log.jsonl.
/// The comparison report is built from this file.
struct Record: Codable {
    var date = Date()
    var mode: Mode
    var outputMode: String
    var app: String?
    var mic: String
    var audioSeconds: Double
    /// Release of the key → Parakeet text ready.
    var sttMs: Int
    var localText: String
    var claudeText: String?
    /// Time `claude -p` took (polish or agent).
    var claudeMs: Int?
    var claudeError: String?
    /// Agent requests: "quick" or "deep" (quick tier handed off), and how long the quick try took.
    var agentTier: String?
    var quickMs: Int?
    /// Agent requests: length of the highlighted text sent along, if any.
    var selectionChars: Int?
    /// Release of the key → text pasted (dictation only).
    var releaseToPasteMs: Int?
    var pasted: String?
    /// Which on-device speech model produced localText (SpeechModel raw value). Older lines have none.
    var speechModel: String?
    /// A dictation that produced nothing: "too short", "empty transcript", "only filler words", or the transcriber's error.
    var sttError: String?
    /// Dictation only: localText before filler words were taken out, when that changed it.
    var beforeFillers: String?
}

enum Log {
    static let url = Config.supportDir.appendingPathComponent("log.jsonl")
    private static let queue = DispatchQueue(label: "ten4.log")
    static func append(_ r: Record) {
        queue.async {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            guard var line = try? enc.encode(r) else { return }
            line.append(0x0A)
            do {
                let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? handle.close() }
                guard fchmod(fd, 0o600) == 0 else { throw CocoaError(.fileWriteNoPermission) }
                try handle.write(contentsOf: line)
            } catch { failed?() }
        }
    }

    static var failed: (() -> Void)?
    static func maintain(days: Int, delete: Bool = false) {
        queue.async {
            do { try maintain(in: Config.supportDir, days: days, delete: delete) }
            catch { failed?() }
        }
    }

    static func maintain(in dir: URL, days: Int, delete: Bool) throws {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        for name in ["log.jsonl", "report.html", "last-failed.wav"] {
            let file = dir.appendingPathComponent(name)
            guard fm.fileExists(atPath: file.path) else { continue }
            if delete { try fm.removeItem(at: file); continue }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            guard days > 0 else { continue }
            if name == "report.html" {
                // May include old entries even if just generated. Rebuild on demand.
                try fm.removeItem(at: file)
            } else if name == "last-failed.wav" {
                if let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   date < cutoff { try fm.removeItem(at: file) }
            } else {
                let bytes = try Data(contentsOf: file)
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                struct Timestamp: Decodable { let date: Date }
                var kept = Data()
                for line in bytes.split(separator: 10) {
                    if let date = try? decoder.decode(Timestamp.self, from: line).date, date < cutoff { continue }
                    kept.append(line)
                    kept.append(10)
                }
                if kept != bytes {
                    try kept.write(to: file, options: .atomic)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                }
            }
        }
    }

    struct Page: Encodable {
        var rows: [Record] = []
        var before: UInt64 = 0
        var size: UInt64 = 0
        var fileID = ""
    }

    /// Scan a bounded tail backwards. The cursor is the byte offset of the oldest returned row.
    static func page(_ file: URL, before: UInt64?, limit: Int, since: UInt64? = nil, fileID: String? = nil) throws -> Page {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let end = min(before ?? size, size)
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        let identity = String(info.st_ino)
        let floor = fileID == identity && (since ?? 0) <= size ? (since ?? 0) : 0
        let start = max(floor, end - min(end, 2 << 20))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var result = Page(size: size, fileID: identity)
        var offset = end
        var remainder = Data()
        while offset > start {
            let count = min(65536, offset - start)
            offset -= count
            try handle.seek(toOffset: offset)
            var bytes = try handle.read(upToCount: Int(count)) ?? Data()
            bytes.append(remainder)
            var stop = bytes.count
            for i in bytes.indices.reversed() where bytes[i] == 10 {
                if i + 1 < stop, let row = try? decoder.decode(Record.self, from: bytes[(i+1)..<stop]) {
                    result.rows.append(row)
                    if result.rows.count == limit {
                        result.before = offset + UInt64(i + 1)
                        return result
                    }
                }
                stop = i
            }
            remainder = bytes.prefix(stop)
        }
        if start == floor, let first = try? decoder.decode(Record.self, from: remainder) {
            result.rows.append(first)
        }
        result.before = start + UInt64(remainder.count)
        if start == floor || result.before >= end { result.before = start }
        return result
    }

    static func readAll() -> [Record] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { try? dec.decode(Record.self, from: Data($0.utf8)) }
    }
}
