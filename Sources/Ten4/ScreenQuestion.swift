import Foundation

/// Questions about what is on the screen, such as "what's this error?". With the setting on, the Ask gesture answers them
/// with one picture of the front window.
enum ScreenQuestion {
    private static let phrases: String = {
        let noun = "(?:error|warning|alert|dialog|pop ?up)", what = "what(?:'s| is)"
        return "^(?:" + [
            "\(what) this \(noun)", "what does this \(noun) mean", "explain this \(noun)", "how do i fix this \(noun)",
            "why won't this compile", "why isn't this (?:building|running|loading)",
            "\(what) on my screen", "what am i looking at", "\(what) wrong in this window",
        ].joined(separator: "|") + ")(?: please)?$"
    }()

    /// The whole sentence has to be one of the phrases, so that nothing else ever takes a picture.
    static func asks(_ request: String) -> Bool {
        [request, Wake.wakeRequest(SpokenWords.withoutFillers(request))].compactMap { $0 }.contains {
            SpokenWords($0).words.joined(separator: " ").range(of: phrases, options: .regularExpression) != nil
        }
    }

    /// Highlighted text that the words refer to, as in "what's this error?", is sent instead of a picture. Never both.
    static func needsPicture(_ request: String, _ highlight: Highlight) -> Bool {
        guard asks(request) else { return false }
        if case .selected = highlight { return Selection.scope(request) == .none }
        return true
    }

    /// Why there is no answer. Never quotes macOS or Claude Code, whose own words could repeat what was sent.
    enum Problem: LocalizedError, Equatable {
        case permission, moved, window, blocked(String), password, field, secureInput
        case capture, blank, timeout
        case launch, slow(Int), answer

        var errorDescription: String? {
            let kept = "Your question is in Copy last result."
            let reason: String
            switch self {
            case .permission:
                return "Screen questions need Screen Recording for Ten4 in System Settings → Privacy & Security. Nothing sent. "
                    + "Reopen Ten4 after allowing it. " + kept
            case .slow(let seconds): return "Claude took longer than \(seconds) seconds. The picture may have been sent. " + kept
            case .answer:
                return "Claude gave no answer. The picture may have been sent. An ordinary question shows whether Claude works. " + kept
            case .moved: reason = "The window, app or field changed."
            case .window: reason = "Ten4 can't tell which window is in front."
            case .blocked(let app): reason = "\(app) is on the list of apps Ten4 never takes a picture of."
            case .password: reason = "A password field has the cursor."
            case .field: reason = "Ten4 can't tell if a password field has the cursor."
            case .secureInput: reason = "An app has secure keyboard input on, as for a password."
            case .capture: reason = "The picture could not be taken."
            case .blank: reason = "The picture was empty."
            case .timeout: reason = "Taking the picture took too long."
            case .launch: reason = "Could not start Claude Code."
            }
            return "\(reason) Nothing sent. \(kept)"
        }
    }
}
