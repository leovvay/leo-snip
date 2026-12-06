import CryptoKit
import Foundation

/// Creates the helper's uv venv by running the bundled setup-venv.sh (the same script as scripts/setup-venv.sh).
/// This is the only place the app downloads anything, and only when the venv is missing or outdated.
struct VenvInstaller {
    enum Step: String {
        case venv, packages, verify, done
    }

    struct InstallError: Error, CustomStringConvertible {
        var description: String
    }

    let venvDirectory: URL
    let setupScript: URL
    let requirements: URL

    var python: URL { venvDirectory.appendingPathComponent("bin/python") }

    /// True when the venv exists, was built from the bundled requirements file and has its bytecode compiled.
    var isInstalled: Bool {
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.fileExists(atPath: venvDirectory.appendingPathComponent(".bytecode-compiled").path),
              let req = try? Data(contentsOf: requirements),
              let stamp = try? String(contentsOf: venvDirectory.appendingPathComponent(".requirements.sha256"), encoding: .utf8)
        else { return false }
        let want = SHA256.hash(data: req).map { String(format: "%02x", $0) }.joined()
        return stamp.trimmingCharacters(in: .whitespacesAndNewlines) == want
    }

    func install(progress: @escaping @Sendable (Step) -> Void) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [setupScript.path, "--venv", venvDirectory.path, "--requirements", requirements.path]
        process.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin",
            "TMPDIR": NSTemporaryDirectory(),
            "LANG": "en_US.UTF-8",
        ]
        let out = Pipe()
        let err = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err

        let errTail = TailBuffer()
        err.fileHandleForReading.readabilityHandler = { handle in
            errTail.append(handle.availableData)
        }
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(separator: "\n") where line.hasPrefix("STEP ") {
                if let step = Step(rawValue: String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)) {
                    progress(step)
                }
            }
        }

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { p in continuation.resume(returning: p.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        guard status == 0 else {
            let tail = errTail.text.split(separator: "\n").last.map(String.init) ?? "setup-venv.sh exited with \(status)"
            throw InstallError(description: tail)
        }
    }
}

/// Keeps the last few kilobytes of a stream.
private final class TailBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        if data.count > 4096 { data = data.suffix(4096) }
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
