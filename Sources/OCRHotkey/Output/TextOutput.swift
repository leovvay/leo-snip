import AppKit

/// Where recognized text goes.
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
    /// «Склеивать строки»: wrapped lines become one line, separated by single spaces.
    static func join(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

enum RussianPlural {
    /// 1 символ, 2 символа, 5 символов.
    static func characters(_ n: Int) -> String {
        let mod10 = n % 10, mod100 = n % 100
        if mod10 == 1 && mod100 != 11 { return "\(n) символ" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "\(n) символа" }
        return "\(n) символов"
    }
}
