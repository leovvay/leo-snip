import Foundation

/// The system region picker: `/usr/sbin/screencapture -i -x <tmp>.png`. Escape leaves no file.
struct ScreencaptureRegionCapture: RegionCapturing {
    private static let tool = "/usr/sbin/screencapture"

    func captureRegion() async -> CaptureOutcome {
        let directory = AppInfo.captureDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.tool)
        process.arguments = ["-i", "-x", file.path]
        process.environment = AppInfo.childEnvironment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let clock = ContinuousClock()
        let t0 = clock.now
        do {
            let _: Void = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { _ in continuation.resume() }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } catch {
            return .failed("screencapture: \(error.localizedDescription)")
        }
        let ms = milliseconds(clock.now - t0)

        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? nil
        guard let size, size > 0 else {
            try? FileManager.default.removeItem(at: file)
            return .cancelled
        }
        return .captured(file: file, milliseconds: ms)
    }
}
