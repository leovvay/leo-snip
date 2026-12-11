import Foundation

/// hybrid-B: RapidOCRLite in the resident helper and Apple Vision in-process run concurrently on the same file,
/// then the helper merges the two records with the frozen rules.
@MainActor
final class HybridRecognitionService: TextRecognitionService {
    private let resources: BundledResources
    private let installer: VenvInstaller
    private let vision: VisionTextRecognizing
    private var supervisor: HelperSupervisor!
    private var prepareTask: Task<StartupTimings, Never>?
    private var nextRequestID = 0
    private var prepared = false
    private let clock = ContinuousClock()

    /// CLI debugging: directory that receives vision.jsonl and rapid.jsonl (the two engine records).
    var dumpDirectory: URL?

    private(set) var status: RecognitionStatus = .starting {
        didSet {
            if status != oldValue { onStatusChange?(status) }
        }
    }
    var onStatusChange: ((RecognitionStatus) -> Void)?

    var isReady: Bool { prepared }
    var helperProcessIdentifier: Int32? {
        get async { await supervisor.current()?.processIdentifier }
    }

    init(resources: BundledResources, vision: VisionTextRecognizing = VisionRecognizer()) {
        self.resources = resources
        self.vision = vision
        self.installer = VenvInstaller(venvDirectory: AppInfo.venvDirectory, setupScript: resources.setupScript,
                                       requirements: resources.requirements)
        let config = PythonHelperProcess.Configuration(
            python: installer.python, script: resources.helperScript, warmupImage: resources.warmupImage,
            workingDirectory: AppInfo.supportDirectory, logFile: AppInfo.helperLogFile)
        self.supervisor = HelperSupervisor(
            factory: { PythonHelperProcess(configuration: config) },
            onAvailabilityChange: { [weak self] available, error in
                Task { @MainActor in self?.helperAvailabilityChanged(available: available, error: error) }
            })
    }

    // MARK: - Start-up

    @discardableResult
    func prepare() async -> StartupTimings {
        if let task = prepareTask { return await task.value }
        let task = Task { await self.runPrepare() }
        prepareTask = task
        return await task.value
    }

    /// The engines of this service stay loaded for the life of the process: the worker (or file mode) that owns it
    /// is what comes and goes.
    func engage() {
        Task { await prepare() }
    }

    func disengage() {}

    private func runPrepare() async -> StartupTimings {
        var timings = StartupTimings()
        let t0 = clock.now

        // Vision warm-up does not need the venv: start it right away (first run of a build compiles the model).
        let visionWarm = Task { () -> Double? in
            let v0 = ContinuousClock().now
            do {
                _ = try await self.vision.recognize(imageAt: self.resources.warmupImage)
                return milliseconds(ContinuousClock().now - v0)
            } catch {
                Log.recognition.error("Vision warm-up failed: \(String(describing: error), privacy: .public)")
                return nil
            }
        }

        var helperError: String?
        if !installer.isInstalled {
            status = .settingUp("creating environment")
            let i0 = clock.now
            do {
                try await installer.install { step in
                    Task { @MainActor in
                        guard case .settingUp = self.status else { return }  // late progress after the install ended
                        switch step {
                        case .venv: self.status = .settingUp("creating environment")
                        case .packages: self.status = .settingUp("downloading packages")
                        case .verify: self.status = .settingUp("verifying")
                        case .done: break
                        }
                    }
                }
                timings.venvInstall = milliseconds(clock.now - i0)
            } catch {
                helperError = "couldn't create environment: \(error)"
                Log.helper.error("venv setup failed: \(String(describing: error), privacy: .public)")
            }
        }
        if case .settingUp = status { status = .warming }
        if status == .starting { status = .warming }

        if helperError == nil {
            let h0 = clock.now
            if let info = await supervisor.start() {
                timings.helper = info
                timings.helperReady = milliseconds(clock.now - h0)
            } else {
                helperError = await supervisor.lastError ?? "helper failed to start"
            }
        }
        timings.visionWarm = await visionWarm.value
        timings.total = milliseconds(clock.now - t0)

        prepared = true
        status = helperError.map { .helperError($0) } ?? .ready
        Log.app.info("ready: total_ms=\(timings.total) helper_ms=\(timings.helperReady ?? -1) vision_warm_ms=\(timings.visionWarm ?? -1) venv_ms=\(timings.venvInstall ?? -1)")
        return timings
    }

    private func helperAvailabilityChanged(available: Bool, error: String?) {
        guard prepared else { return }  // during start-up prepare() owns the status
        if available {
            status = .ready
        } else if let error {
            status = .helperError(error)
        } else {
            status = .warming  // restarting
        }
    }

    func shutdown() async {
        await supervisor.stop()
    }

    // MARK: - Recognition

    func recognize(imageAt url: URL) async -> RecognitionResult {
        await prepare()
        let t0 = clock.now
        var timings = RecognitionTimings()

        // 1. RapidOCRLite starts first, in the helper.
        var helper = await supervisor.current()
        var requestID = newRequestID()
        if let h = helper {
            do {
                try h.begin(id: requestID, imagePath: url.path)
            } catch {
                helper = nil
            }
        }

        // 2. Vision runs here, concurrently.
        var visionRecord: VisionRecord?
        var visionError: String?
        do {
            let record = try await vision.recognize(imageAt: url)
            visionRecord = record
            timings.vision = milliseconds(clock.now - t0)
            timings.visionOCR = record.ocrMs
        } catch {
            visionError = "\(error)"
            Log.recognition.error("Vision failed: \(String(describing: error), privacy: .public)")
        }
        let visionJSON = visionRecord?.json()
        if let dir = dumpDirectory, let visionJSON {
            Self.appendLine(visionJSON, to: dir.appendingPathComponent("vision.jsonl"))
        }
        let dumpRapid = dumpDirectory?.appendingPathComponent("rapid.jsonl").path

        // 3. The helper merges. If it died, restart it once and repeat its half.
        var merged: HelperMergeResult?
        var helperNote: String?
        for attempt in 0..<2 {
            if attempt == 1 {
                helper = await supervisor.recover(from: helper)
                guard let h = helper else { break }
                requestID = newRequestID()
                do {
                    try h.begin(id: requestID, imagePath: url.path)
                } catch {
                    helperNote = "\(error)"
                    break
                }
            }
            guard let h = helper else { continue }
            do {
                merged = try await h.finish(id: requestID, visionRecordJSON: visionJSON, dumpRapidTo: dumpRapid)
                await supervisor.requestSucceeded()
                break
            } catch {
                helperNote = "\(error)"
                Log.helper.error("helper request failed: \(String(describing: error), privacy: .public)")
            }
        }

        var result: RecognitionResult
        if let merged {
            timings.rapid = merged.rapidRoundTripMs
            timings.rapidEngine = merged.rapidEngineMs
            timings.merge = merged.mergeRoundTripMs
            timings.mergeFunction = merged.mergeFunctionMs
            let engine: RecognitionEngine
            switch (merged.rapidOK, merged.visionOK) {
            case (true, true): engine = .hybrid
            case (true, false): engine = .rapidOnly
            case (false, true): engine = .visionOnly
            case (false, false): engine = .none
            }
            let note = merged.rapidOK ? visionError : (merged.rapidError ?? "RapidOCRLite failed")
            result = RecognitionResult(text: merged.text, engine: engine, timings: timings, note: note)
        } else if let visionRecord {
            let startError = await supervisor.lastError
            let note = helperNote ?? startError ?? "helper unavailable"
            result = RecognitionResult(text: visionRecord.text, engine: .visionOnly, timings: timings, note: note)
        } else {
            result = RecognitionResult(text: "", engine: .none, timings: timings, note: visionError ?? helperNote)
        }
        result.timings.total = milliseconds(clock.now - t0)
        return result
    }

    private func newRequestID() -> Int {
        nextRequestID += 1
        return nextRequestID
    }

    private static func appendLine(_ line: String, to url: URL) {
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}
