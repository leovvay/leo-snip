import os

/// os_log categories. Timings and counts only: the recognized text is never logged.
enum Log {
    static let app = Logger(subsystem: AppInfo.bundleID, category: "app")
    static let capture = Logger(subsystem: AppInfo.bundleID, category: "capture")
    static let recognition = Logger(subsystem: AppInfo.bundleID, category: "recognition")
    static let helper = Logger(subsystem: AppInfo.bundleID, category: "helper")
    static let worker = Logger(subsystem: AppInfo.bundleID, category: "worker")
    static let hotkey = Logger(subsystem: AppInfo.bundleID, category: "hotkey")
}
