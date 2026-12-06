import Foundation

/// Fixed identity of the app. The bundle id must stay stable: Vision caches its compiled models per identity
/// under ~/Library/Caches/<bundle id>.
enum AppInfo {
    static let bundleID = "local.leovvay.leosnip"
    static let name = "Leo Snip"

    /// ~/Library/Application Support/leo-snip
    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/leo-snip", isDirectory: true)
    }

    /// Where the running executable is now. Unlike `Bundle.main`, which remembers the launch path, this follows the
    /// app when it is moved.
    static var executableURL: URL {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if proc_pidpath(getpid(), &buffer, UInt32(buffer.count)) > 0 {
            return URL(fileURLWithPath: String(cString: buffer))
        }
        return Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    }

    /// The .app around the executable (<bundle>/Contents/MacOS/<name>).
    static var bundleURL: URL {
        executableURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The build this process is, taken when the process starts. Changes with every build of the app and every
    /// system update: the two things after which the engines need a first run that can be slow (venv check, Vision
    /// compiling its model).
    static let buildStamp: String = stamp(of: executableURL)
        ?? "\(ProcessInfo.processInfo.operatingSystemVersionString)|0"

    /// A different build now sits where this process was started from (an update was installed over the running
    /// app). The agent must not start that file as its worker: the two would not be the same program.
    static var isExecutableReplaced: Bool {
        guard let now = stamp(of: executableURL) else { return false }  // gone: nothing to start over into
        return now != buildStamp
    }

    private static func stamp(of executable: URL) -> String? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: executable.path)
        guard let modified = attributes?[.modificationDate] as? Date else { return nil }
        return "\(ProcessInfo.processInfo.operatingSystemVersionString)|\(modified.timeIntervalSince1970)"
    }

    /// Memory-saving switches that Info.plist (LSEnvironment) sets for the resident agent. They trade speed for
    /// space, so they stop at the agent.
    private static let agentOnlyEnvironment = ["MallocSpaceEfficient", "LIBDISPATCH_CONTINUATION_ALLOCATOR"]

    /// The environment for a process the agent starts.
    static var childEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        for key in agentOnlyEnvironment { environment.removeValue(forKey: key) }
        return environment
    }

    /// Region screenshots wait here for recognition. Nothing in it outlives a capture: the agent empties it when it
    /// starts and when it quits, which covers a capture cut short by a quit, a crash or a kill.
    static var captureDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("leo-snip-captures", isDirectory: true)
    }

    static var venvDirectory: URL { supportDirectory.appendingPathComponent("venv", isDirectory: true) }
    static var helperLogFile: URL { supportDirectory.appendingPathComponent("helper.log") }
}

/// Files shipped in Contents/Resources of the app bundle.
struct BundledResources {
    let helperScript: URL
    let requirements: URL
    let setupScript: URL
    let warmupImage: URL

    static func locate() -> BundledResources? {
        guard let root = Bundle.main.resourceURL else { return nil }
        let res = BundledResources(
            helperScript: root.appendingPathComponent("helper/ocr_helper.py"),
            requirements: root.appendingPathComponent("helper/requirements.txt"),
            setupScript: root.appendingPathComponent("setup-venv.sh"),
            warmupImage: root.appendingPathComponent("warmup.png"))
        let fm = FileManager.default
        let all = [res.helperScript, res.requirements, res.setupScript, res.warmupImage]
        return all.allSatisfy { fm.fileExists(atPath: $0.path) } ? res : nil
    }
}
