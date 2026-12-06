import Foundation

/// Owns the resident helper: starts it, hands it out, and restarts it once when it dies.
/// After a request succeeds the single restart is available again.
actor HelperSupervisor {
    typealias Factory = @Sendable () -> PythonHelperProcess

    private let factory: Factory
    private var helper: PythonHelperProcess?
    private var startTask: Task<HelperReadyInfo?, Never>?
    private var restartAvailable = true
    private var shutDown = false
    private(set) var lastError: String?
    private let onAvailabilityChange: @Sendable (Bool, String?) -> Void

    /// `onAvailabilityChange(available, error)` reports every change of "is RapidOCRLite usable".
    init(factory: @escaping Factory, onAvailabilityChange: @escaping @Sendable (Bool, String?) -> Void) {
        self.factory = factory
        self.onAvailabilityChange = onAvailabilityChange
    }

    /// Starts the helper (or joins a start in progress). Returns nil when it could not start.
    @discardableResult
    func start() async -> HelperReadyInfo? {
        if let task = startTask { return await task.value }
        guard !shutDown else { return nil }
        let candidate = factory()
        candidate.onUnexpectedExit = { [weak self, weak candidate] in
            guard let self, let candidate else { return }
            Task { await self.helperExited(candidate) }
        }
        let task = Task<HelperReadyInfo?, Never> {
            do {
                let info = try await candidate.start()
                self.started(candidate)
                Log.helper.info("helper ready: import_ms=\(info.importMs) init_ms=\(info.initMs) warm_ms=\(info.warmMs ?? -1)")
                return info
            } catch {
                candidate.kill()
                self.failed("\(error)")
                return nil
            }
        }
        startTask = task
        let info = await task.value
        startTask = nil
        return info
    }

    /// The running helper, if any.
    func current() -> PythonHelperProcess? {
        guard let helper, helper.isRunning else { return nil }
        return helper
    }

    /// After a failed request: get rid of `broken` and restart once. Returns the new helper or nil.
    func recover(from broken: PythonHelperProcess?) async -> PythonHelperProcess? {
        if let broken, broken === helper {
            broken.kill()
            helper = nil
        }
        if let running = current() { return running }  // already restarted by the exit notification
        if startTask == nil {
            guard restartAvailable, !shutDown else { return nil }
            restartAvailable = false
            Log.helper.notice("restarting helper")
        }
        await start()
        return current()
    }

    func requestSucceeded() {
        restartAvailable = true
    }

    func stop() {
        shutDown = true
        helper?.stop()
        helper = nil
    }

    private func started(_ candidate: PythonHelperProcess) {
        guard !shutDown else {
            candidate.stop()
            return
        }
        helper = candidate
        lastError = nil
        onAvailabilityChange(true, nil)
    }

    private func failed(_ message: String) {
        lastError = message
        Log.helper.error("helper failed to start: \(message, privacy: .public)")
        onAvailabilityChange(false, message)
    }

    /// The process died on its own (idle or mid-request): restart it once in the background.
    private func helperExited(_ dead: PythonHelperProcess) async {
        guard dead === helper, !shutDown else { return }
        helper = nil
        Log.helper.error("helper exited unexpectedly")
        guard restartAvailable, startTask == nil else {
            if startTask == nil { failed("helper exited") }
            return
        }
        restartAvailable = false
        onAvailabilityChange(false, nil)
        await start()
    }
}
