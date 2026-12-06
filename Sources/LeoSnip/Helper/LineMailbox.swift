import Foundation

/// Lines read from the helper's stdout, each stamped on arrival, handed to one waiter at a time.
final class LineMailbox: @unchecked Sendable {
    struct Line {
        let text: String
        let arrived: ContinuousClock.Instant
    }

    enum Failure: Error {
        case closed
        case timeout
    }

    private let lock = NSLock()
    private var buffer: [Line] = []
    private var closed = false
    private var waiter: (id: Int, continuation: CheckedContinuation<Line, Error>)?
    private var lastWaiterID = 0

    func push(_ text: String) {
        let line = Line(text: text, arrived: ContinuousClock().now)
        lock.lock()
        if let w = waiter {
            waiter = nil
            lock.unlock()
            w.continuation.resume(returning: line)
        } else {
            buffer.append(line)
            lock.unlock()
        }
    }

    /// No more lines will come. Buffered lines stay readable.
    func close() {
        lock.lock()
        closed = true
        let w = waiter
        waiter = nil
        lock.unlock()
        w?.continuation.resume(throwing: Failure.closed)
    }

    func next(timeout seconds: Double) async throws -> Line {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Line, Error>) in
            lock.lock()
            if !buffer.isEmpty {
                let line = buffer.removeFirst()
                lock.unlock()
                continuation.resume(returning: line)
                return
            }
            if closed {
                lock.unlock()
                continuation.resume(throwing: Failure.closed)
                return
            }
            lastWaiterID += 1
            let id = lastWaiterID
            waiter = (id, continuation)
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.expire(id)
            }
        }
    }

    private func expire(_ id: Int) {
        lock.lock()
        guard let w = waiter, w.id == id else {
            lock.unlock()
            return
        }
        waiter = nil
        lock.unlock()
        w.continuation.resume(throwing: Failure.timeout)
    }
}
