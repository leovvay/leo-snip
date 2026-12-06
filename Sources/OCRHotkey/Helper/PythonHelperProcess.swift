import Foundation

/// Launches Resources/helper/ocr_helper.py with the venv python and speaks its JSON-lines protocol
/// (described at the top of that file).
final class PythonHelperProcess: OCRHelping, @unchecked Sendable {
    struct Configuration {
        var python: URL
        var script: URL
        var warmupImage: URL?
        var workingDirectory: URL
        var logFile: URL
        var readyTimeout: Double = 120
        var requestTimeout: Double = 60
    }

    private let config: Configuration
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let mailbox = LineMailbox()
    private let writeQueue = DispatchQueue(label: "local.leovvay.ocrhotkey.helper.write")
    private let stateLock = NSLock()
    private var launched = false
    private var stopping = false
    private var beginSent: [Int: ContinuousClock.Instant] = [:]

    /// Called once when the process exits without `stop()` having been called.
    var onUnexpectedExit: (() -> Void)?

    init(configuration: Configuration) {
        self.config = configuration
    }

    var isRunning: Bool {
        stateLock.withLock { launched } && process.isRunning
    }

    var processIdentifier: Int32? { isRunning ? process.processIdentifier : nil }

    func start() async throws -> HelperReadyInfo {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: config.python.path) else {
            throw HelperError.fatal("python not found in the venv")
        }
        try? fm.createDirectory(at: config.workingDirectory, withIntermediateDirectories: true)
        fm.createFile(atPath: config.logFile.path, contents: nil)  // truncate: one log per helper run
        let log = try FileHandle(forWritingTo: config.logFile)

        var args = ["-I", "-B", "-u", config.script.path]
        if let warm = config.warmupImage { args += ["--warmup", warm.path] }
        process.executableURL = config.python
        process.arguments = args
        process.currentDirectoryURL = config.workingDirectory
        process.environment = [
            "HOME": fm.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin",
            "TMPDIR": NSTemporaryDirectory(),
            "LANG": "en_US.UTF-8",
        ]
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = log
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            let expected = self.stateLock.withLock { self.stopping }
            if !expected { self.onUnexpectedExit?() }
        }
        try process.run()
        try? log.close()
        stateLock.withLock { launched = true }
        startReader()

        let line = try await nextMessage(timeout: config.readyTimeout)
        switch line.json["type"] as? String {
        case "ready":
            return HelperReadyInfo(
                importMs: line.json["import_ms"] as? Double ?? 0,
                initMs: line.json["init_ms"] as? Double ?? 0,
                warmMs: line.json["warm_ms"] as? Double,
                python: line.json["python"] as? String ?? "?")
        case "fatal":
            throw HelperError.fatal(line.json["error"] as? String ?? "helper refused to start")
        default:
            throw HelperError.badAnswer("expected ready")
        }
    }

    func begin(id: Int, imagePath: String) throws {
        guard isRunning else { throw HelperError.notRunning }
        let line = "{\"op\":\"begin\",\"id\":\(id),\"path\":" + jsonEscape(imagePath) + "}\n"
        stateLock.withLock { beginSent = [id: ContinuousClock().now] }
        // Small line into an idle helper: cannot block.
        try write(line)
    }

    func finish(id: Int, visionRecordJSON: String?, dumpRapidTo: String?) async throws -> HelperMergeResult {
        guard isRunning else { throw HelperError.notRunning }
        var line = "{\"op\":\"merge\",\"id\":\(id),\"vision\":" + (visionRecordJSON ?? "null")
        if let dump = dumpRapidTo { line += ",\"dump_rapid\":" + jsonEscape(dump) }
        line += "}\n"

        let clock = ContinuousClock()
        let sent = clock.now
        // The record can exceed the pipe buffer while RapidOCRLite is still busy: write off the caller's thread.
        try await writeAsync(line)

        let began = stateLock.withLock { beginSent[id] }
        var rapidRoundTrip: Double?
        while true {
            let msg = try await nextMessage(timeout: config.requestTimeout)
            guard (msg.json["id"] as? Int) == id else { continue }  // answers of an abandoned request
            switch msg.json["type"] as? String {
            case "rapid":
                if let began { rapidRoundTrip = milliseconds(msg.arrived - began) }
            case "result":
                guard msg.json["ok"] as? Bool == true, let text = msg.json["text"] as? String else {
                    throw HelperError.badAnswer(msg.json["error"] as? String ?? "result without text")
                }
                return HelperMergeResult(
                    text: text,
                    rapidOK: msg.json["rapid_ok"] as? Bool ?? false,
                    rapidError: msg.json["rapid_error"] as? String,
                    visionOK: msg.json["vision_ok"] as? Bool ?? false,
                    rapidRoundTripMs: rapidRoundTrip,
                    rapidEngineMs: msg.json["rapid_ms"] as? Double,
                    mergeRoundTripMs: milliseconds(msg.arrived - sent),
                    mergeFunctionMs: msg.json["merge_ms"] as? Double)
            default:
                continue
            }
        }
    }

    /// Closes stdin (the helper exits on EOF) and makes sure the process is gone.
    func stop() {
        let wasLaunched = markStopping()
        guard wasLaunched else { return }
        try? stdinPipe.fileHandleForWriting.close()
        let process = self.process
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
            if process.isRunning { process.terminate() }
        }
    }

    /// Kills a helper that stopped answering, so its late answers cannot be mistaken for new ones.
    func kill() {
        if markStopping(), process.isRunning { process.terminate() }
    }

    /// Returns whether the process was ever launched.
    private func markStopping() -> Bool {
        stateLock.withLock {
            stopping = true
            return launched
        }
    }

    // MARK: - Pipes

    private struct Message {
        let json: [String: Any]
        let arrived: ContinuousClock.Instant
    }

    private func nextMessage(timeout: Double) async throws -> Message {
        do {
            let line = try await mailbox.next(timeout: timeout)
            guard let data = line.text.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { throw HelperError.badAnswer("not a JSON object") }
            return Message(json: obj, arrived: line.arrived)
        } catch LineMailbox.Failure.closed {
            throw HelperError.died
        } catch LineMailbox.Failure.timeout {
            throw HelperError.timeout
        }
    }

    private func write(_ line: String) throws {
        do {
            try stdinPipe.fileHandleForWriting.write(contentsOf: Data(line.utf8))
        } catch {
            throw HelperError.died
        }
    }

    private func writeAsync(_ line: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async {
                do {
                    try self.write(line)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func startReader() {
        let handle = stdoutPipe.fileHandleForReading
        let mailbox = self.mailbox
        let thread = Thread {
            var pending = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }  // EOF: the helper is gone
                pending.append(chunk)
                while let nl = pending.firstIndex(of: 0x0A) {
                    let lineData = pending.subdata(in: pending.startIndex..<nl)
                    pending.removeSubrange(pending.startIndex...nl)
                    if let text = String(data: lineData, encoding: .utf8), !text.isEmpty {
                        mailbox.push(text)
                    }
                }
            }
            mailbox.close()
        }
        thread.name = "ocr-helper-reader"
        thread.qualityOfService = .userInitiated
        thread.start()
    }
}
