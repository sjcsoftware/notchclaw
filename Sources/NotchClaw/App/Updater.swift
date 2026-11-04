import AppKit
import CryptoKit
import Foundation
import Observation

/// A dotted numeric version such as "0.7.0". A leading "v" and any "-beta"/"+build" suffix are ignored.
struct AppVersion: Comparable, CustomStringConvertible {
    let parts: [Int]

    init?(_ string: String) {
        var core = Substring(string.trimmed)
        if core.first == "v" || core.first == "V" { core = core.dropFirst() }
        core = core.prefix { $0 != "-" && $0 != "+" }
        let numbers = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !numbers.isEmpty, !numbers.contains(nil) else { return nil }
        parts = numbers.compactMap { $0 }
    }

    private func component(_ index: Int) -> Int { index < parts.count ? parts[index] : 0 }

    static func == (a: AppVersion, b: AppVersion) -> Bool {
        (0..<max(a.parts.count, b.parts.count)).allSatisfy { a.component($0) == b.component($0) }
    }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) where a.component(i) != b.component(i) {
            return a.component(i) < b.component(i)
        }
        return false
    }

    var description: String { parts.map(String.init).joined(separator: ".") }
}

/// The newest published release on GitHub, reduced to what the updater needs.
struct UpdateRelease: Equatable {
    var version: AppVersion
    var tag: String
    var notes: String
    var pageURL: URL
    /// The zipped app (`NotchClaw-x.y.z.zip`). The DMG is for people installing by hand.
    /// Nil for releases published before in-app updates existed (they only have a DMG).
    var archiveURL: URL?
    var archiveName: String?
    /// SHA-256 of the zip from GitHub's asset `digest`, when the API provides it.
    var sha256: String?
    /// The `<zip>.sha256` asset published next to the zip.
    var checksumURL: URL?

    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
            let digest: String?
        }
        let tag_name: String
        let body: String?
        let html_url: URL
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]
    }

    /// Parses GitHub's `GET /repos/{owner}/{repo}/releases/latest` response.
    static func parse(_ data: Data) throws -> UpdateRelease {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let version = AppVersion(payload.tag_name) else {
            throw UpdateError.message("The latest release has an unexpected tag (\(payload.tag_name)).")
        }
        let zip = payload.assets.first {
            $0.name.lowercased().hasPrefix("notchclaw") && $0.name.lowercased().hasSuffix(".zip")
        }
        let checksum = zip.flatMap { zip in payload.assets.first { $0.name == zip.name + ".sha256" } }
        return UpdateRelease(
            version: version, tag: payload.tag_name, notes: payload.body ?? "", pageURL: payload.html_url,
            archiveURL: zip?.browser_download_url, archiveName: zip?.name,
            sha256: zip?.digest.flatMap(parseDigest), checksumURL: checksum?.browser_download_url)
    }

    /// Accepts GitHub's `sha256:<hex>` digest or a `shasum -a 256` line (`<hex>  file.zip`).
    static func parseDigest(_ text: String) -> String? {
        var token = Substring(text.trimmed.split(whereSeparator: \.isWhitespace).first ?? "")
        if token.lowercased().hasPrefix("sha256:") { token = token.dropFirst(7) }
        let hex = token.lowercased()
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        return hex
    }
}

enum UpdateError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

/// Checks GitHub Releases for a newer NotchClaw and, when there is one, downloads the zipped app,
/// verifies its checksum and signature, swaps it in for the running app, and relaunches.
/// Settings (UserDefaults) and credentials (Application Support) live outside the bundle,
/// so they carry over untouched.
@MainActor
@Observable
final class Updater {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate(String)
        case downloading(version: String, fraction: Double)
        case installing(String)
        case relaunching(String)
        case failed(String)
    }

    nonisolated static let repository = "sjcsoftware/notchclaw"
    nonisolated static var releasesPage: URL { URL(string: "https://github.com/\(repository)/releases/latest")! }
    private static let updatedFromKey = "updatedFromVersion"

    private(set) var phase: Phase = .idle
    private(set) var lastChecked: Date?
    /// The release found by the last check, used for the release-notes link.
    private(set) var latest: UpdateRelease?
    /// Set on the first launch after an update: the version NotchClaw was updated from.
    let updatedFrom: String?

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        updatedFrom = defaults.string(forKey: Self.updatedFromKey)
        defaults.removeObject(forKey: Self.updatedFromKey)
    }

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .installing, .relaunching: return true
        default: return false
        }
    }

    func checkForUpdates() {
        guard !isBusy else { return }
        Task { await run() }
    }

    private func run() async {
        phase = .checking
        var work: URL?
        do {
            let release = try await Self.fetchLatest()
            latest = release
            lastChecked = Date()
            guard let current = AppVersion(AppInfo.version) else {
                throw UpdateError.message("This is a development build, so it can't update itself. Latest release: \(release.version).")
            }
            guard release.version > current else {
                phase = .upToDate(current.description)
                return
            }
            guard let archiveURL = release.archiveURL, let archiveName = release.archiveName else {
                throw UpdateError.message("NotchClaw \(release.version) is out, but its app archive for automatic updates isn't uploaded yet. Try again in a few minutes, or download it from GitHub.")
            }
            Log.info("Updating NotchClaw \(current) → \(release.version)")
            let target = try Self.installedBundle()
            let workDir = try FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
            work = workDir

            let version = release.version.description
            phase = .downloading(version: version, fraction: 0)
            let archive = workDir.appendingPathComponent(archiveName)
            try await Self.download(archiveURL, to: archive) { [weak self] fraction in
                // Progress hops arrive asynchronously; never let a late one undo a later phase.
                guard let self, case .downloading = self.phase else { return }
                self.phase = .downloading(version: version, fraction: fraction)
            }

            phase = .installing(version)
            try await Self.verifyChecksum(of: archive, release: release)
            let staged = try await Self.stage(archive: archive, in: workDir, expecting: release.version)
            try Self.swap(installed: target, with: staged, backupIn: workDir)

            defaults.set(current.description, forKey: Self.updatedFromKey)
            phase = .relaunching(version)
            do {
                try Self.relaunch(target, cleaning: workDir)
            } catch {
                throw UpdateError.message("NotchClaw \(version) is installed, but it couldn't restart itself. Quit and reopen NotchClaw.")
            }
        } catch {
            if let work { try? FileManager.default.removeItem(at: work) }
            Log.error("Update failed: \(error.localizedDescription)")
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: Steps

    private nonisolated static var feedURL: URL {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["NOTCHCLAW_UPDATE_FEED"].flatMap(URL.init(string:)) {
            return override
        }
        #endif
        return URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }

    private nonisolated static func fetchLatest() async throws -> UpdateRelease {
        var request = URLRequest(url: feedURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NotchClaw/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200: return try UpdateRelease.parse(data)
        case 404: throw UpdateError.message("No releases are published yet.")
        case 403, 429: throw UpdateError.message("GitHub is rate-limiting update checks. Try again in a little while.")
        default: throw UpdateError.message("GitHub returned an error (HTTP \(status)).")
        }
    }

    /// The running app bundle, if it's somewhere NotchClaw can replace it.
    private static func installedBundle() throws -> URL {
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard bundle.pathExtension == "app" else {
            throw UpdateError.message("NotchClaw isn't running from an app bundle, so it can't update itself.")
        }
        if bundle.path.contains("/AppTranslocation/") || bundle.path.hasPrefix("/Volumes/") {
            throw UpdateError.message("Move NotchClaw to your Applications folder, open it from there, and try again.")
        }
        let parent = bundle.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else {
            throw UpdateError.message("NotchClaw can't write to \(parent). Download the new version from GitHub instead.")
        }
        return bundle
    }

    private nonisolated static func download(
        _ url: URL, to destination: URL, progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        var request = URLRequest(url: url)
        request.setValue("NotchClaw/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 60
        let box = ObservationBox()
        defer { box.observation?.invalidate() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let task = URLSession.shared.downloadTask(with: request) { location, response, error in
                if let error { continuation.resume(throwing: error); return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard let location, (200..<300).contains(status) else {
                    continuation.resume(throwing: UpdateError.message("The download failed (HTTP \(status)).")); return
                }
                do {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: location, to: destination)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            box.observation = task.progress.observe(\.fractionCompleted) { value, _ in
                let fraction = value.fractionCompleted
                Task { @MainActor in progress(fraction) }
            }
            task.resume()
        }
    }

    private nonisolated static func verifyChecksum(of archive: URL, release: UpdateRelease) async throws {
        var expected = release.sha256
        if expected == nil, let url = release.checksumURL {
            let (data, _) = try await URLSession.shared.data(from: url)
            expected = UpdateRelease.parseDigest(String(decoding: data, as: UTF8.self))
        }
        guard let expected else {
            throw UpdateError.message("The release has no checksum, so NotchClaw won't install it.")
        }
        let actual = try await Task.detached {
            SHA256.hash(data: try Data(contentsOf: archive, options: .mappedIfSafe))
                .map { String(format: "%02x", $0) }.joined()
        }.value
        guard actual == expected else {
            throw UpdateError.message("The download didn't match its checksum. Try again.")
        }
    }

    /// Unpacks the zip next to the install location and checks it's really NotchClaw.
    /// (A zip rather than the DMG: mounting a disk image needs volume access macOS may deny.)
    private nonisolated static func stage(archive: URL, in work: URL, expecting version: AppVersion) async throws -> URL {
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try? FileManager.default.removeItem(at: unpacked)
        try await shell("/usr/bin/ditto", "-x", "-k", archive.path, unpacked.path)
        let apps = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard let staged = apps.first(where: { $0.lastPathComponent == "NotchClaw.app" }) ?? apps.first else {
            throw UpdateError.message("The downloaded archive doesn't contain NotchClaw.")
        }

        guard let info = Bundle(url: staged)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier
        else {
            throw UpdateError.message("The downloaded app isn't NotchClaw.")
        }
        guard let stagedVersion = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init),
              stagedVersion == version
        else {
            throw UpdateError.message("The downloaded app's version doesn't match release \(version).")
        }
        do {
            try await shell("/usr/bin/codesign", "--verify", "--deep", "--strict", staged.path)
        } catch {
            throw UpdateError.message("The downloaded app's code signature is invalid.")
        }
        _ = try? await shell("/usr/bin/xattr", "-dr", "com.apple.quarantine", staged.path)
        return staged
    }

    /// Moves the old bundle aside and the new one into its place; puts the old one back on failure.
    private static func swap(installed: URL, with staged: URL, backupIn work: URL) throws {
        let fm = FileManager.default
        let backup = work.appendingPathComponent("NotchClaw-previous.app", isDirectory: true)
        try? fm.removeItem(at: backup)
        do {
            try fm.moveItem(at: installed, to: backup)
        } catch {
            throw UpdateError.message("Couldn't replace \(installed.path): \(error.localizedDescription)")
        }
        do {
            try fm.moveItem(at: staged, to: installed)
        } catch {
            try? fm.moveItem(at: backup, to: installed)
            throw UpdateError.message("Couldn't install the new version: \(error.localizedDescription)")
        }
    }

    /// Starts a tiny shell helper that waits for this process to exit, opens the new app, and
    /// cleans up the download, then quits.
    private static func relaunch(_ app: URL, cleaning work: URL) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c",
            "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$1\"; /bin/rm -rf \"$2\"",
            "notchclaw-relaunch", app.path, work.path,
        ]
        try helper.run()
        NSApp.terminate(nil)
    }

    @discardableResult
    private nonisolated static func shell(_ tool: String, _ arguments: String...) async throws -> String {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            guard process.terminationStatus == 0 else {
                throw UpdateError.message("\((tool as NSString).lastPathComponent) failed: \(text.trimmed)")
            }
            return text
        }.value
    }
}

/// Keeps a KVO observation alive across an `await`.
private final class ObservationBox: @unchecked Sendable {
    var observation: NSKeyValueObservation?
}
