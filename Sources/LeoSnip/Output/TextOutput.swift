import AppKit

/// Where recognized text goes.
@MainActor
protocol TextOutput {
    func copy(_ text: String)
}

struct GeneralPasteboardOutput: TextOutput {
    func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

enum LineJoiner {
    /// "Join Lines": wrapped lines become one line, separated by single spaces.
    static func join(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

enum CharacterCount {
    /// "1 character", "2 characters".
    static func characters(_ n: Int) -> String {
        n == 1 ? "1 character" : "\(n) characters"
    }
}
