import Foundation

/// The pasteboard as the agent sees it: the worker, which has AppKit loaded anyway, does the copying.
@MainActor
final class WorkerOutput: TextOutput {
    private let worker: WorkerClient

    init(worker: WorkerClient) {
        self.worker = worker
    }

    func copy(_ text: String) {
        worker.send(.copy(text: text))
    }
}
