import Foundation

/// Runs the app's recognition pipeline on image files, without UI. One resident helper for the whole run.
@MainActor
struct CommandLineRunner {
    let options: CommandLineOptions

    func run() async -> Int32 {
        if let action = options.loginItem { return LoginItemCommand.run(action) }
        guard let resources = BundledResources.locate() else {
            err("helper files not found: run the binary inside \"OCR Hotkey.app\" (scripts/build.sh)")
            return 3
        }
        let service = HybridRecognitionService(resources: resources)
        if let dir = options.dumpDirectory {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            service.dumpDirectory = url
        }
        service.onStatusChange = { status in
            if case .settingUp(let step) = status { err("setting up the helper environment: \(step)") }
        }

        let startup = await service.prepare()
        var helperError: String?
        if case .helperError(let message) = service.status {
            helperError = message
            err("helper unavailable, Vision only: \(message)")
        }
        if options.json {
            emit([
                ("type", jsonEscape("startup")),
                ("status", jsonEscape(helperError == nil ? "ready" : "helper-error")),
                ("error", helperError.map(jsonEscape) ?? "null"),
                ("ms", object([
                    ("total", number(startup.total)),
                    ("venv_install", number(startup.venvInstall)),
                    ("helper_ready", number(startup.helperReady)),
                    ("helper_import", number(startup.helper?.importMs)),
                    ("helper_warm", number(startup.helper?.warmMs)),
                    ("vision_warm", number(startup.visionWarm)),
                ])),
            ])
        } else if options.warmupOnly {
            print(String(format: "ready in %.0f ms (helper %.0f ms, Vision warm-up %.0f ms)%@", startup.total,
                         startup.helperReady ?? -1, startup.visionWarm ?? -1,
                         helperError == nil ? "" : " - helper unavailable"))
        }

        var failures = 0
        var count = 0
        for pass in 1...options.passes {
            for path in options.files {
                let result = await service.recognize(imageAt: URL(fileURLWithPath: path))
                count += 1
                if result.engine == .none { failures += 1 }
                if options.json {
                    emit(resultLine(path: path, pass: pass, result: result))
                } else {
                    if options.files.count * options.passes > 1 { print("==> \(path) <==") }
                    print(result.text)
                    if let note = result.note { err("\(path): \(result.engine.rawValue): \(note)") }
                }
            }
        }

        if options.json {
            let helperPID = await service.helperProcessIdentifier
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            emit([
                ("type", jsonEscape("summary")),
                ("images", "\(count)"),
                ("failed", "\(failures)"),
                ("rss_kb", object([
                    ("app", residentKB(ProcessInfo.processInfo.processIdentifier).map(String.init) ?? "null"),
                    ("app_peak", "\(usage.ru_maxrss / 1024)"),
                    ("helper", helperPID.flatMap(residentKB).map(String.init) ?? "null"),
                ])),
            ])
        }
        await service.shutdown()
        return failures == 0 ? 0 : 1
    }

    private func resultLine(path: String, pass: Int, result: RecognitionResult) -> [(String, String)] {
        let t = result.timings
        return [
            ("type", jsonEscape("result")),
            ("image", jsonEscape(URL(fileURLWithPath: path).lastPathComponent)),
            ("pass", "\(pass)"),
            ("engine", jsonEscape(result.engine.rawValue)),
            ("note", result.note.map(jsonEscape) ?? "null"),
            ("chars", "\(result.text.count)"),
            ("ms", object([
                ("total", number(t.total)),
                ("vision", number(t.vision)),
                ("vision_ocr", number(t.visionOCR)),
                ("rapid", number(t.rapid)),
                ("rapid_engine", number(t.rapidEngine)),
                ("merge", number(t.merge)),
                ("merge_fn", number(t.mergeFunction)),
            ])),
            ("text", jsonEscape(result.text)),
        ]
    }

    // MARK: - Output helpers

    private func number(_ value: Double?) -> String {
        value.map { String(format: "%.2f", $0) } ?? "null"
    }

    private func object(_ pairs: [(String, String)]) -> String {
        "{" + pairs.map { jsonEscape($0.0) + ":" + $0.1 }.joined(separator: ",") + "}"
    }

    private func emit(_ pairs: [(String, String)]) {
        print(object(pairs))
        fflush(stdout)
    }

    private func err(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    /// Resident set size of a process in kilobytes (`ps -o rss=`).
    private func residentKB(_ pid: Int32) -> Int? {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-o", "rss=", "-p", "\(pid)"]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        return Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
