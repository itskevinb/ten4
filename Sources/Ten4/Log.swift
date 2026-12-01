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
    /// Stamped on every record that doesn't name its model. Only touched on `queue`.
    private static var speechModel: String?

    static func setSpeechModel(_ m: SpeechModel) { queue.async { speechModel = m.rawValue } }

    static func append(_ r: Record) {
        queue.async {
            var r = r
            if r.speechModel == nil { r.speechModel = speechModel }
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            guard var line = try? enc.encode(r) else { return }
            line.append(0x0A)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(line); try? h.close()
            } else {
                try? line.write(to: url)
            }
        }
    }

    static func readAll() -> [Record] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { try? dec.decode(Record.self, from: Data($0.utf8)) }
    }
}
