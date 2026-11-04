import AppKit
import Foundation
import os

enum AppPaths {
    static var supportDirectory: URL {
        #if DEBUG
        // Test runs keep their own credentials, never the installed app's.
        if let override = ProcessInfo.processInfo.environment["NOTCHCLAW_SUPPORT_DIR"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("NotchClaw", isDirectory: true)
    }
}

enum Log {
    private static let logger = Logger(subsystem: "dev.notchclaw.app", category: "app")
    static func info(_ message: String) { logger.info("\(message, privacy: .public)") }
    static func error(_ message: String) { logger.error("\(message, privacy: .public)") }
}

enum AppInfo {
    /// DEBUG test runs with `NOTCHCLAW_HEADLESS` show no notch panel or windows.
    static var isHeadless: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["NOTCHCLAW_HEADLESS"] != nil
        #else
        return false
        #endif
    }

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonEmpty: String? { let t = trimmed; return t.isEmpty ? nil : t }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

/// Clears NotchClaw's macOS privacy entries so the system asks again. Needed once for builds
/// signed before the stable signing requirement: their stored grant names an older build, so
/// System Settings shows the switch on while macOS keeps denying access.
enum PrivacyReset {
    /// `services` are tccutil names such as "ScreenCapture", "Microphone", "SpeechRecognition".
    /// Returns false if any reset failed (the user can still remove the entry in System Settings).
    static func reset(_ services: [String]) -> Bool {
        guard let bundleId = Bundle.main.bundleIdentifier else { return false }
        var ok = true
        for service in services {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", service, bundleId]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus != 0 { ok = false }
            } catch {
                ok = false
            }
        }
        Log.info("Privacy reset \(services) -> \(ok)")
        return ok
    }
}

enum AppRelaunch {
    /// Starts a tiny shell helper that waits for this process to exit, reopens `app`, and removes
    /// `cleaning` if given, then quits.
    @MainActor
    static func now(_ app: URL = Bundle.main.bundleURL, cleaning: URL? = nil) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c",
            "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$1\"; [ -n \"$2\" ] && /bin/rm -rf \"$2\"",
            "notchclaw-relaunch", app.path, cleaning?.path ?? "",
        ]
        try helper.run()
        NSApp.terminate(nil)
    }
}
