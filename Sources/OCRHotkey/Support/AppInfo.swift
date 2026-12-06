import Foundation

/// Fixed identity of the app. The bundle id must stay stable: Vision caches its compiled models per identity
/// under ~/Library/Caches/<bundle id>.
enum AppInfo {
    static let bundleID = "local.leovvay.ocrhotkey"
    static let name = "OCR Hotkey"

    /// ~/Library/Application Support/ocr-hotkey
    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ocr-hotkey", isDirectory: true)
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
