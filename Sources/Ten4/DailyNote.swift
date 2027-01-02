import Foundation

/// Why a note is still waiting. Shown on screen and kept in history, so never any note text, file or folder name.
enum NoteProblem: String, Error {
    case vaultPath = "notesVault in config.json has to be a full path, like ~/Documents/Notes."
    case noVault = "The notes folder isn't there."
    case notVault = "The notes folder has no .obsidian folder, so it doesn't look like an Obsidian vault."
    case off = "Daily notes is turned off in Obsidian's core plugins."
    case settings = "Ten4 can't read Obsidian's daily note settings."
    case folder = "Obsidian's daily notes folder is missing or outside the vault."
    case format = "Ten4 doesn't support Obsidian's daily note date format."
    case noTemplate = "The daily note template is missing."
    case template = "The daily note template has fields Ten4 can't fill in. Open that day's note in Obsidian first."
    case link = "Something in the vault is a link, and Ten4 doesn't follow those."
    case notFile = "Something else has the daily note's name."
    case notText = "The daily note or its template isn't plain UTF-8 text."
    case notDownloaded = "A file it needs isn't downloaded from iCloud yet."
    case noAccess = "Ten4 isn't allowed to use the notes folder."
    case slow = "The notes folder is slow to answer."
    case busy = "Another program is holding the daily note."
    case replaced = "Something else keeps changing the daily note."
    case failed = "The daily note couldn't be read or written."
    case store = "Ten4 couldn't update its own list of waiting notes."

    init(errno code: Int32) {
        switch code {
        case ELOOP: self = .link
        case EDEADLK: self = .notDownloaded // what macOS answers when a file would have to be downloaded first
        case EACCES, EPERM, EROFS: self = .noAccess
        case EISDIR: self = .notFile
        default: self = .failed
        }
    }
}

/// The daily note for one day, found the way Obsidian finds it. Existing text is never rewritten: a line is
/// added at the end, or a missing note is created complete in one step.
struct DailyNote {
    let path: String
    private let vault: Vault
    private let folder: String
    /// Folders that come from a date format such as YYYY/MM/YYYY-MM-DD. Obsidian creates those too.
    private let dated: [String]
    private let title: String
    private let template: String?
    private let said: Date
    private let zone: TimeZone

    private struct Settings: Decodable { var folder, format, template: String? }
    private struct AppSettings: Decodable { var newFileLocation, newFileFolderPath: String? }

    init(vault: Vault, said: Date, zone: TimeZone) throws {
        func settings<T: Decodable>(_ name: String, _ type: T.Type) throws -> T? {
            guard let data = try vault.read(".obsidian/" + name) else { return nil }
            do { return try JSONDecoder().decode(type, from: data) } catch { throw NoteProblem.settings }
        }
        // {"daily-notes": false}, or in older versions a list of what is on. Anything else counts as on.
        if let data = try vault.read(".obsidian/core-plugins.json"), let plugins = try? JSONSerialization.jsonObject(with: data),
           (plugins as? [String: Any])?["daily-notes"] as? Bool == false || (plugins as? [String])?.contains("daily-notes") == false {
            throw NoteProblem.off
        }
        let daily = try settings("daily-notes.json", Settings.self)
        var folder = daily?.folder ?? ""
        if folder.isEmpty, let app = try settings("app.json", AppSettings.self), app.newFileLocation == "folder" {
            folder = app.newFileFolderPath ?? ""
        }
        guard let folders = Vault.parts(folder) else { throw NoteProblem.folder }
        self.folder = folders.joined(separator: "/")
        if !folders.isEmpty {
            guard let fd = try vault.open(self.folder, O_RDONLY | O_DIRECTORY) else { throw NoteProblem.folder }
            close(fd)
        }

        let format = daily?.format.flatMap { $0.isEmpty ? nil : $0 } ?? "YYYY-MM-DD"
        guard let title = try? MomentFormat.string(format, said, zone, time: false).trimmingCharacters(in: .whitespaces),
              let names = Vault.parts(title), !names.isEmpty else { throw NoteProblem.format }
        self.title = title
        dated = names.dropLast()
        path = (folders + names).joined(separator: "/") + ".md"
        template = daily?.template.flatMap { $0.isEmpty ? nil : $0 }
        self.vault = vault
        self.said = said
        self.zone = zone
    }

    var url: URL { URL(fileURLWithPath: vault.root + "/" + path) }

    /// How many lines hold this note. It counts line endings, so a line that landed behind another program's
    /// unfinished text still counts.
    static func count(_ line: String, in data: Data) -> Int {
        let wanted = Array(line.utf8)
        return data.split(separator: 10).reduce(0) { $0 + (($1.last == 13 ? $1.dropLast() : $1).suffix(wanted.count).elementsEqual(wanted) ? 1 : 0) }
    }

    func count(_ line: String) throws -> Int { Self.count(line, in: try vault.read(path) ?? Data()) }

    /// Puts the line at the end. `willAdd` gets the number of such lines so far, just before the file changes.
    func add(_ line: String, willAdd: (Int) throws -> Void) throws {
        for _ in 0..<2 {
            if let fd = try vault.open(path, O_RDWR | O_APPEND) {
                defer { close(fd) }
                let text = try Vault.text(Vault.contents(fd))
                try willAdd(Self.count(line, in: text))
                try Vault.write(Self.ending(text, with: line), to: fd)
                return
            }
            let text = try filledTemplate()
            try willAdd(Self.count(line, in: text))
            if try create(text + Self.ending(text, with: line)) { return }
            // It appeared in the meantime, so add to that one.
        }
        throw NoteProblem.replaced
    }

    /// What to add after `text`: its own kind of line break, and one first if the last line isn't finished.
    private static func ending(_ text: Data, with line: String) -> Data {
        let last = text.lastIndex(of: 10)
        let newline = last.map { $0 > text.startIndex && text[$0 - 1] == 13 } == true ? "\r\n" : "\n"
        return Data(((text.isEmpty || text.last == 10 ? "" : newline) + line + newline).utf8)
    }

    private func filledTemplate() throws -> Data {
        guard let template else { return Data() }
        guard let parts = Vault.parts(template), !parts.isEmpty else { throw NoteProblem.noTemplate }
        let name = parts.joined(separator: "/")
        guard let data = try vault.read(name, directoryIsMissing: true) ?? vault.read(name + ".md") else { throw NoteProblem.noTemplate }
        let text = String(decoding: try Vault.text(data), as: UTF8.self), source = text as NSString
        guard !text.contains("<%") else { throw NoteProblem.template }
        var filled = "", end = 0
        for field in Self.fields.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            filled += source.substring(with: NSRange(location: end, length: field.range.location - end))
            end = field.range.location + field.range.length
            let inner = source.substring(with: field.range(at: 1))
            let name = inner.prefix { $0 != ":" }.lowercased(), format = String(inner.dropFirst(name.count + 1))
            switch name {
            case _ where inner.contains(where: \.isNewline): throw NoteProblem.template
            case "title" where inner.count == name.count: filled += title
            case "date", "time":
                let standard = name == "date" ? "YYYY-MM-DD" : "HH:mm"
                guard let value = try? MomentFormat.string(format.isEmpty ? standard : format, said, zone) else { throw NoteProblem.template }
                filled += value
            default: throw NoteProblem.template
            }
        }
        return Data((filled + source.substring(from: end)).utf8)
    }
    private static let fields = try! NSRegularExpression(pattern: #"\{\{(.*?)\}\}"#, options: .dotMatchesLineSeparators)

    /// Writes the whole note elsewhere, then moves it into place. false = there is one already, left alone.
    private func create(_ text: Data) throws -> Bool {
        var parent = folder
        for name in dated {
            guard let fd = try vault.open(parent, O_RDONLY | O_DIRECTORY) else { throw NoteProblem.folder }
            defer { close(fd) }
            guard mkdirat(fd, name, 0o755) == 0 || errno == EEXIST else { throw NoteProblem(errno: errno) }
            parent += (parent.isEmpty ? "" : "/") + name
        }
        guard let made = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                      appropriateFor: URL(fileURLWithPath: vault.root), create: true)
        else { throw NoteProblem.failed }
        defer { try? FileManager.default.removeItem(at: made) }
        guard let temporary = Vault.realPath(made.path).map({ $0 + "/note.md" }) else { throw NoteProblem.failed }
        let fd = Darwin.open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw NoteProblem(errno: errno) }
        defer { close(fd) }
        try Vault.write(text, to: fd)
        if renamex_np(temporary, vault.root + "/" + path, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 { return true }
        guard errno == EEXIST else { throw NoteProblem(errno: errno) }
        return false
    }
}

/// An Obsidian vault folder. Every path is opened without following links, so nothing outside it is touched.
struct Vault {
    let root: String
    /// Whether the newest version of a file is on this Mac. Asks for it if not.
    let ready: (URL) -> Bool

    init(_ path: String, ready: @escaping (URL) -> Bool) throws {
        let full = (path as NSString).expandingTildeInPath
        guard full.hasPrefix("/") else { throw NoteProblem.vaultPath }
        guard let root = Self.realPath(full) else { throw errno == ENOENT || errno == ENOTDIR ? NoteProblem.noVault : NoteProblem(errno: errno) }
        self.root = root
        self.ready = ready
        guard let fd = try open(".obsidian", O_RDONLY | O_DIRECTORY) else { throw NoteProblem.notVault }
        close(fd)
    }

    static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// The names in a path inside the vault. nil if it leads out of it, is hidden, or isn't a name Obsidian accepts.
    static func parts(_ path: String) -> [String]? {
        let names = path.split(separator: "/").map(String.init)
        let refused = CharacterSet(charactersIn: "\\:").union(.controlCharacters).union(.newlines)
        return names.contains { $0.hasPrefix(".") || $0.rangeOfCharacter(from: refused) != nil } ? nil : names
    }

    /// nil = there is no such file.
    func open(_ relative: String, _ flags: Int32) throws -> Int32? {
        try open(absolute: root + "/" + relative, flags)
    }

    private func open(absolute path: String, _ flags: Int32) throws -> Int32? {
        let directory = flags & O_DIRECTORY != 0
        let url = URL(fileURLWithPath: path, isDirectory: directory)
        // Older iCloud versions leave ".name.icloud" in place of a file that isn't on this Mac.
        let standIn = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        guard directory || ready(url) else { throw NoteProblem.notDownloaded }
        let fd = Darwin.open(path, flags | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            guard code == ENOENT || code == EDEADLK else { throw NoteProblem(errno: code) }
            var info = stat()
            if code == ENOENT, lstat(standIn.path, &info) != 0 { return nil }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw NoteProblem.notDownloaded
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else {
            close(fd)
            throw NoteProblem.notFile
        }
        return fd
    }

    func read(_ relative: String, directoryIsMissing: Bool = false) throws -> Data? {
        do { return try read(absolute: root + "/" + relative) } catch NoteProblem.notFile where directoryIsMissing { return nil }
    }

    func read(absolute path: String) throws -> Data? {
        guard let fd = try open(absolute: path, O_RDONLY) else { return nil }
        defer { close(fd) }
        return try Self.contents(fd)
    }

    static func contents(_ fd: Int32) throws -> Data {
        var data = Data(), chunk = [UInt8](repeating: 0, count: 1 << 16), offset: off_t = 0
        while true {
            let count = pread(fd, &chunk, chunk.count, offset)
            if count < 0 { if errno == EINTR { continue }; throw NoteProblem(errno: errno) }
            if count == 0 { return data }
            data.append(contentsOf: chunk[..<count])
            offset += off_t(count)
        }
    }

    /// Adding UTF-8 to a file in another encoding would damage it.
    static func text(_ data: Data) throws -> Data {
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil else { throw NoteProblem.notText }
        return data
    }

    static func write(_ data: Data, to fd: Int32) throws {
        var rest = data[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if count < 0 { if errno == EINTR { continue }; throw NoteProblem(errno: errno) }
            rest = rest.dropFirst(count)
        }
        guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else { throw NoteProblem(errno: errno) }
    }
}
