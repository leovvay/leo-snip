import Foundation

/// The HUD as the agent sees it: the window belongs to the worker, so the agent never creates one.
@MainActor
final class WorkerHUD: HUDPresenting {
    private let worker: WorkerClient

    init(worker: WorkerClient) {
        self.worker = worker
    }

    func show(_ message: String, duration: TimeInterval?) {
        worker.send(.showHUD(message: message, duration: duration))
    }

    func hide() {
        if worker.isRunning { worker.send(.hideHUD) }
    }
}
