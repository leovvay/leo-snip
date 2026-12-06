import Foundation

/// One agent per user. A lock file, not a look at the running applications: the worker is a second process of the
/// same app and must not count.
enum SingleInstanceLock {
    private static var descriptor: Int32 = -1

    /// Takes the lock for the life of the process. False when another agent holds it.
    static func acquire() -> Bool {
        let directory = AppInfo.supportDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.appendingPathComponent("agent.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return true }  // cannot tell: do not keep the app from starting
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        descriptor = fd
        return true
    }

    /// Gives the lock up early, for an agent that is handing over to its successor.
    static func release() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }
}
