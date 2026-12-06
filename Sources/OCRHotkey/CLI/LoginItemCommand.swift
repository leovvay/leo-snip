import Foundation
import ServiceManagement

/// `--login-item status|on|off`: "Launch at Login" from the command line, for the copy of the app the binary is in.
/// The login item records where the app was when it was registered, so after moving the app: "off", then "on".
enum LoginItemCommand {
    enum Action: String {
        case status, on, off
    }

    static func run(_ action: Action) -> Int32 {
        let item = MainAppLoginItem()
        do {
            switch action {
            case .status: break
            case .on: try item.setEnabled(true)
            case .off: try item.setEnabled(false)
            }
        } catch {
            FileHandle.standardError.write(Data("login item: \(error.localizedDescription)\n".utf8))
            print(describe(SMAppService.mainApp.status))
            return 1
        }
        print(describe(SMAppService.mainApp.status))
        return 0
    }

    private static func describe(_ status: SMAppService.Status) -> String {
        switch status {
        case .enabled: return "enabled"
        case .notRegistered: return "not registered"
        case .requiresApproval: return "requires approval"
        case .notFound: return "not found"
        @unknown default: return "unknown"
        }
    }
}
