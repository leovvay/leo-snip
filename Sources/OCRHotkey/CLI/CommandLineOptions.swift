import Foundation

/// File mode: `OCRHotkey --file <png> [--json]`, `--files-from <list>`, `--warmup`.
struct CommandLineOptions {
    var files: [String] = []
    var json = false
    /// Only start up (venv check, helper, Vision warm-up) and report the timings.
    var warmupOnly = false
    /// Repeat the file list this many times (latency runs).
    var passes = 1
    /// Write the two merge inputs (vision.jsonl, rapid.jsonl) into this directory.
    var dumpDirectory: String?
    /// Read or change "Launch at Login" for this copy of the app, then exit.
    var loginItem: LoginItemCommand.Action?

    static let usage = """
        usage: OCRHotkey --file <image> [--file <image> ...] [--json]
               OCRHotkey --files-from <list of image paths, one per line> [--json] [--passes N]
               OCRHotkey --warmup [--json]
               OCRHotkey --login-item status|on|off
        options:
          --json               one JSON line per image (text, engine, timings) plus start-up and summary lines
          --passes N           go through the files N times
          --dump-records DIR   append the Vision and RapidOCRLite records to DIR/vision.jsonl and DIR/rapid.jsonl
          --login-item ACTION  show or set "Launch at Login" for this copy of the app (same as the menu item);
                               after moving the app, "off" then "on" points the login item at the new place
        Without these options the menu-bar app starts.
        """

    /// nil when the arguments do not ask for file mode (the GUI starts).
    static func parse(_ args: [String]) -> CommandLineOptions? {
        let triggers: Set<String> = ["--file", "--files-from", "--warmup", "--login-item", "--help", "-h"]
        guard args.contains(where: triggers.contains) else { return nil }

        var o = CommandLineOptions()
        var i = 0
        func value(_ flag: String) -> String {
            i += 1
            guard i < args.count else { fail("missing value for \(flag)") }
            return args[i]
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--file":
                o.files.append(value(a))
            case "--files-from":
                let path = value(a)
                guard let list = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read \(path)") }
                o.files += list.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            case "--json":
                o.json = true
            case "--warmup":
                o.warmupOnly = true
            case "--passes":
                guard let n = Int(value(a)), n >= 1 else { fail("--passes must be an integer >= 1") }
                o.passes = n
            case "--dump-records":
                o.dumpDirectory = value(a)
            case "--login-item":
                guard let action = LoginItemCommand.Action(rawValue: value(a)) else {
                    fail("--login-item must be status, on or off")
                }
                o.loginItem = action
            case "--help", "-h":
                print(usage)
                exit(0)
            default:
                fail("unknown option \(a)")
            }
            i += 1
        }
        if !o.warmupOnly && o.loginItem == nil && o.files.isEmpty { fail("no images given") }
        return o
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n" + usage + "\n").utf8))
        exit(2)
    }
}
