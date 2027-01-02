import Foundation

/// Questions about what is on the screen, such as "what's this error?". With the setting on, the Ask gesture answers them
/// with one picture of the front window.
enum ScreenQuestion {
    private static let phrases: String = {
        let noun = "(?:error|warning|alert|dialog(?:ue)?|pop ?up)(?: (?:message|box|window|code))?", what = "what(?:'?s| is)"
        let this = "this(?: (?:page|app|code|project))?"
        return #"^(?:(?:okay|ok|so|hey|claude)\.? )*(?:(?:can|could) you )?(?:please )?(?:"# + [
            "\(what) this \(noun)(?: here| mean)?", "what does this \(noun) (?:mean|say)", "explain this \(noun)(?: to me)?",
            "tell me what this \(noun) (?:is|means)", "how do i fix this \(noun)", "why am i getting this \(noun)",
            "why (?:won'?t|doesn'?t) \(this) (?:compile|build|run|load)",
            "why (?:isn'?t \(this)|is \(this) not) (?:compiling|building|running|loading)",
            "\(what) on my screen", "what am i looking at", "\(what) wrong (?:in|with) this window",
        ].joined(separator: "|") + ")(?: please)?$"
    }()

    /// The whole sentence has to be one of the phrases, so that nothing else ever takes a picture.
    static func asks(_ request: String) -> Bool {
        [request, Wake.wakeRequest(SpokenWords.withoutFillers(request))].compactMap { $0 }.contains {
            words($0).range(of: phrases, options: .regularExpression) != nil
        }
    }

    /// "What's this, uh, error?" → "What's this error?", so that the hesitation can't change what "this error" refers to.
    /// Any other request stays as it is.
    static func withoutHesitations(_ request: String) -> String { asks(request) ? Fillers.apply(request) : request }

    /// The words without hesitations. Sentences stay apart: "What's this? Error." is not "what's this error".
    private static func words(_ text: String) -> String {
        Fillers.apply(text).replacingOccurrences(of: #"(?<!\.)[.?!](?=\s+\S)"#, with: "\n", options: .regularExpression)
            .split(separator: "\n").map { SpokenWords(String($0)).words.joined(separator: " ") }.filter { !$0.isEmpty }
            .joined(separator: ". ")
    }

    /// Highlighted text that the words refer to, as in "what's this error?", is sent instead of a picture. Never both.
    static func needsPicture(_ request: String, _ highlight: Highlight) -> Bool {
        guard asks(request) else { return false }
        // "This dialogue" alone can also be a conversation in the highlighted text.
        let dialogue = words(request).range(of: "dialogue(?! (?:message|box|window|code))", options: .regularExpression) != nil
        if case .selected = highlight { return !dialogue && Selection.scope(request) == .none }
        return true
    }

    /// Why there is no answer. Never quotes macOS or Claude Code, whose own words could repeat what was sent.
    enum Problem: LocalizedError, Equatable {
        case permission, off, moved, window, blocked(String), password, field(String), secureInput
        case capture, blank, timeout
        case launch, slow(Int), answer

        var errorDescription: String? {
            let kept = "Your question is in Copy last result."
            let reason: String
            switch self {
            case .permission:
                return "Screen questions need “Screen & System Audio Recording” for Ten4 in System Settings → Privacy & Security. Nothing sent. "
                    + "Reopen Ten4 after allowing it. " + kept
            case .slow(let seconds): return "Claude took longer than \(seconds) seconds. The picture may have been sent."
            case .answer: return "Claude gave no answer. The picture may have been sent. An ordinary question shows whether Claude works."
            case .off: reason = "Screen questions were turned off."
            case .moved: reason = "The window, app or field changed."
            case .window: reason = "Ten4 can't tell which window is in front."
            case .blocked(let app): reason = "\(app) is on the list of apps Ten4 never takes a picture of."
            case .password: reason = "A password field has the cursor."
            case .field(let app): reason = "\(app) doesn't tell Ten4 which field has the cursor."
            case .secureInput: reason = "An app has secure keyboard input on, as for a password."
            case .capture: reason = "The picture could not be taken."
            case .blank: reason = "The picture was empty."
            case .timeout: reason = "Taking the picture took too long."
            case .launch: reason = "Could not start Claude Code."
            }
            return "\(reason) Nothing sent. \(kept)"
        }

        /// The picture may have reached Claude. All others come before that.
        var late: Bool {
            switch self {
            case .slow, .answer: return true
            default: return false
            }
        }
    }
}
