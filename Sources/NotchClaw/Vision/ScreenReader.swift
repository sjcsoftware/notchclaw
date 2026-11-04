import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

/// One look at the user's screen: an encoded image plus what NotchClaw could read from it.
struct ScreenSnapshot {
    var imageData: Data
    /// "jpeg" or "png", as OpenClaw's `screen.snapshot` contract spells it.
    var format: String
    var width: Int
    var height: Int
    /// Position in `NSScreen.screens` (0 is the main display).
    var displayIndex: Int
    var displayCount: Int
    var displayName: String
    var appName: String?
    var windowTitle: String?
    /// On-device OCR, top to bottom. Empty when nothing was recognized.
    var text: String
    var capturedAt: Date

    var mimeType: String { format == "png" ? "image/png" : "image/jpeg" }
    var base64: String { imageData.base64EncodedString() }

    /// "Safari — Page title", or whichever half is known.
    var appDescription: String? {
        switch (appName?.nonEmpty, windowTitle?.nonEmpty) {
        case let (app?, title?) where app != title: return "\(app) — \(title)"
        case let (app?, _): return app
        case let (nil, title?): return title
        default: return nil
        }
    }
}

enum ScreenReadError: LocalizedError, Equatable {
    case disabled
    case permissionDenied
    case noDisplay
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .disabled:
            return "Visual intelligence is turned off in NotchClaw Settings › Screen."
        case .permissionDenied:
            return "NotchClaw doesn't have Screen Recording permission. Allow it in System Settings › Privacy & Security › Screen & System Audio Recording, then try again."
        case .noDisplay:
            return "NotchClaw couldn't find a display to capture."
        case .failed(let message):
            return "NotchClaw couldn't capture the screen: \(message)"
        }
    }

    /// Error code for `node.invoke.result`.
    var code: String {
        switch self {
        case .disabled: return "DISABLED"
        case .permissionDenied: return "PERMISSION_DENIED"
        case .noDisplay: return "NO_DISPLAY"
        case .failed: return "CAPTURE_FAILED"
        }
    }
}

/// Captures the display the user is working on (never NotchClaw's own windows) and reads its text.
@MainActor
final class ScreenReader {
    struct Options {
        /// Display index; nil picks the display with the user's frontmost window.
        var screenIndex: Int?
        var maxWidth = 1600
        var format = "jpeg"
        var quality = 0.72
        var maxBytes: Int?
        var maxTextLength = 12_000
        /// How long to wait for OCR before sending the image without text.
        var ocrTimeout: TimeInterval = 5
    }

    /// Called with the display being read when a capture starts, and with nil when it's done.
    var onReading: ((NSScreen?) -> Void)?

    /// The last app the user worked in other than NotchClaw (NotchClaw is frontmost while typing to it).
    private(set) var lastActiveApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?

    init() {
        if let front = NSWorkspace.shared.frontmostApplication, Self.isWorkApp(front) {
            lastActiveApp = front
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let app, Self.isWorkApp(app) else { return }
                self?.lastActiveApp = app
            }
        }
    }

    /// A regular app other than NotchClaw (menu-bar utilities and popovers don't count).
    private static func isWorkApp(_ app: NSRunningApplication) -> Bool {
        app.processIdentifier != getpid() && app.activationPolicy == .regular
    }

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt the first time; afterwards macOS only offers System Settings.
    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func capture(_ options: Options = Options()) async throws -> ScreenSnapshot {
        guard Self.hasPermission else {
            Self.requestPermission()
            throw ScreenReadError.permissionDenied
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw Self.isPermissionError(error) ? ScreenReadError.permissionDenied : ScreenReadError.failed(error.localizedDescription)
        }

        let screens = NSScreen.screens
        let app = lastActiveApp
        let window = app.flatMap { Self.frontWindow(of: $0.processIdentifier) }
        let index = Self.displayIndex(requested: options.screenIndex, screens: screens, windowBounds: window?.bounds)
        guard screens.indices.contains(index),
              let displayID = screens[index].deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first
        else { throw ScreenReadError.noDisplay }

        let screen = screens[index]
        onReading?(screen)
        defer { onReading?(nil) }
        let own = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let config = SCStreamConfiguration()
        // Capture at the larger of the requested width and the OCR width; both copies are
        // downscaled from this one.
        let maxWidth = options.maxWidth.clamped(to: 320...3840)
        let pixelWidth = Int(CGFloat(display.width) * screen.backingScaleFactor)
        let captureWidth = min(pixelWidth, max(maxWidth, Self.ocrWidth))
        config.width = captureWidth
        config.height = Int((CGFloat(captureWidth) * CGFloat(display.height) / CGFloat(max(display.width, 1))).rounded())
        config.showsCursor = false
        config.capturesAudio = false

        let full: CGImage
        do {
            full = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw Self.isPermissionError(error) ? ScreenReadError.permissionDenied : ScreenReadError.failed(error.localizedDescription)
        }

        let format = options.format == "png" ? "png" : "jpeg"
        let quality = options.quality, maxBytes = options.maxBytes, textLimit = options.maxTextLength
        async let recognized = Self.recognizeText(in: full, limit: textLimit, timeout: options.ocrTimeout)
        let encoded = await Task.detached(priority: .userInitiated) {
            Self.encode(full, maxWidth: maxWidth, format: format, quality: quality, maxBytes: maxBytes)
        }.value
        let text = await recognized
        guard let encoded else { throw ScreenReadError.failed("couldn't encode the image") }

        return ScreenSnapshot(
            imageData: encoded.data, format: format, width: encoded.width, height: encoded.height,
            displayIndex: index, displayCount: screens.count, displayName: screen.localizedName,
            appName: app?.localizedName, windowTitle: window?.title, text: text, capturedAt: Date())
    }

    // MARK: Helpers

    private static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.userDeclined.rawValue
    }

    /// The requested display if valid; otherwise the one showing most of the user's front window,
    /// then the one under the pointer, then the main display.
    nonisolated static func displayIndex(requested: Int?, screens: [NSScreen], windowBounds: CGRect?) -> Int {
        if let requested, screens.indices.contains(requested) { return requested }
        let frames = screens.map(\.frame)
        let primaryHeight = frames.first?.height ?? 0
        if let bounds = windowBounds, let best = bestDisplay(for: bounds, frames: frames, primaryHeight: primaryHeight) {
            return best
        }
        let mouse = NSEvent.mouseLocation
        return frames.firstIndex { $0.contains(mouse) } ?? 0
    }

    /// `bounds` is in CoreGraphics coordinates (origin top-left of the main display).
    nonisolated static func bestDisplay(for bounds: CGRect, frames: [CGRect], primaryHeight: CGFloat) -> Int? {
        // Flip AppKit frames (origin bottom-left) into CG space.
        let cgFrames = frames.map { CGRect(x: $0.minX, y: primaryHeight - $0.maxY, width: $0.width, height: $0.height) }
        let areas = cgFrames.map { frame -> CGFloat in
            let overlap = frame.intersection(bounds)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        guard let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 else { return nil }
        return best
    }

    /// The frontmost normal window of an app: its title and bounds.
    private static func frontWindow(of pid: pid_t) -> (title: String?, bounds: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 40, bounds.height > 40
            else { continue }
            return ((info[kCGWindowName as String] as? String)?.nonEmpty, bounds)
        }
        return nil
    }

    /// Downscales to `maxWidth` and encodes, shrinking further if the result exceeds `maxBytes`.
    nonisolated static func encode(
        _ image: CGImage, maxWidth: Int, format: String, quality: Double, maxBytes: Int?
    ) -> (data: Data, width: Int, height: Int)? {
        var width = min(maxWidth, image.width)
        var quality = quality
        for _ in 0..<6 {
            let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
            guard let scaled = scale(image, width: width, height: height),
                  let data = encodeImage(scaled, format: format, quality: quality)
            else { return nil }
            if let maxBytes, data.count > maxBytes {
                width = Int(Double(width) * 0.75)
                quality = max(0.45, quality - 0.1)
                continue
            }
            return (data, width, height)
        }
        return nil
    }

    nonisolated static func scale(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        if width == image.width && height == image.height { return image }
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private nonisolated static func encodeImage(_ image: CGImage, format: String, quality: Double) -> Data? {
        let data = NSMutableData()
        let type = (format == "png" ? UTType.png : UTType.jpeg).identifier as CFString
        guard let destination = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        let properties: [CFString: Any] = format == "png" ? [:] : [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Vision's accurate recognizer is fast up to roughly this width but can take a minute on a
    /// full-resolution Retina capture, so OCR always runs on a copy at most this wide.
    nonisolated static let ocrWidth = 2048

    /// Accurate, language-detecting OCR with a deadline. Past `timeout` the caller moves on with
    /// no text (the image still goes out); the recognition keeps running in the background, which
    /// also finishes warming Vision's models for next time.
    nonisolated static func recognizeText(in image: CGImage, limit: Int, timeout: TimeInterval) async -> String {
        let once = OnceContinuation()
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            Task.detached(priority: .userInitiated) {
                once.resume(with: recognizeTextNow(in: image, limit: limit))
            }
            Task.detached {
                try? await Task.sleep(for: .seconds(timeout))
                once.resume(with: "")
            }
        }
    }

    nonisolated static func recognizeTextNow(in image: CGImage, limit: Int) -> String {
        let width = min(image.width, ocrWidth)
        let height = max(1, image.height * width / max(image.width, 1))
        guard let source = scale(image, width: width, height: height) else { return "" }
        let t = Date()
        let observations = OCREngine.shared.recognize(source)
        debugTrace("ocr \(width)x\(height) \(observations.count) lines in \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        let lines = observations.compactMap { observation -> OCRLine? in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence > 0.3 else { return nil }
            return OCRLine(text: candidate.string, box: observation.boundingBox)
        }
        return OCRLine.join(lines, limit: limit)
    }

    /// Vision loads its text models on first use, which can take a minute or more on a busy Mac,
    /// and releases them once no request holds them. `OCREngine` keeps one request alive for the
    /// app's lifetime; warming it at launch, on a full-size sample in the user's languages, keeps
    /// every later question fast. A capture that still misses the OCR deadline sends the image alone.
    nonisolated static func warmUp(after delay: TimeInterval = 15, preferredLanguages: [String] = Locale.preferredLanguages) {
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(delay))  // Stay out of the way while the app starts.
            let started = Date()
            let lines = warmUpLanguages(preferredLanguages: preferredLanguages).compactMap { warmUpSamples[$0] }
            guard let image = sampleTextImage(lines) else { return }
            let found = OCREngine.shared.recognize(image).count
            debugTrace("warm-up \(found) lines in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            Log.info("Vision text recognition warmed up in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        }
    }

    nonisolated static func debugTrace(_ message: String) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["NOTCHCLAW_CAPTURE_TEST"] != nil {
            print("  [vision] \(message) t=\(String(format: "%.1f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)))")
            fflush(stdout)
        }
        #endif
    }

    private nonisolated static let warmUpSamples: [String: String] = [
        "en-US": "NotchClaw reads your screen", "ko-KR": "화면을 읽고 번역합니다", "ja-JP": "画面を読み取って翻訳します",
        "zh-Hans": "读取屏幕并翻译", "zh-Hant": "讀取螢幕並翻譯", "fr-FR": "Lire et traduire l'écran",
        "de-DE": "Bildschirm lesen und übersetzen", "es-ES": "Leer y traducir la pantalla",
    ]

    /// English plus up to two of the user's preferred languages that Vision supports.
    nonisolated static func warmUpLanguages(preferredLanguages: [String]) -> [String] {
        var result = ["en-US"]
        for preferred in preferredLanguages {
            let lower = preferred.lowercased()
            let match: String?
            if lower.hasPrefix("zh") {
                match = lower.contains("hant") || lower.hasSuffix("-tw") || lower.hasSuffix("-hk") ? "zh-Hant" : "zh-Hans"
            } else {
                let code = String(lower.prefix(2))
                match = warmUpSamples.keys.first { $0.lowercased().hasPrefix(code) }
            }
            if let match, !result.contains(match) { result.append(match) }
            if result.count >= 3 { break }
        }
        return result
    }

    /// A screen-sized white image with a few lines of text, so warm-up loads the same models a
    /// real capture needs.
    private nonisolated static func sampleTextImage(_ lines: [String]) -> CGImage? {
        let size = NSSize(width: ocrWidth, height: ocrWidth * 10 / 16)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: NSPoint(x: 80, y: 120 + CGFloat(index) * 90),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])
            }
            return true
        }
        var rect = NSRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: NSAffineTransform()])
    }
}

/// One long-lived text recognizer. Keeping the request alive keeps Vision's models loaded
/// (a fresh request after a minute idle can take a minute to load them again). Vision requests
/// aren't thread-safe, so calls are serialized.
final class OCREngine: @unchecked Sendable {
    static let shared = OCREngine()
    private let lock = NSLock()
    private let request: VNRecognizeTextRequest

    private init() {
        request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
    }

    func recognize(_ image: CGImage) -> [VNRecognizedTextObservation] {
        lock.lock()
        defer { lock.unlock() }
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return []
        }
        return request.results ?? []
    }
}

/// Resumes a continuation exactly once, from whichever of several racers finishes first.
private final class OnceContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Never>?
    private var pending: String?

    func set(_ continuation: CheckedContinuation<String, Never>) {
        lock.lock()
        if let pending {
            lock.unlock()
            continuation.resume(returning: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(with value: String) {
        lock.lock()
        guard let continuation else {
            if pending == nil { pending = value }  // set() hasn't run yet; it'll deliver this.
            lock.unlock()
            return
        }
        self.continuation = nil
        pending = value  // later racers find no continuation and a non-nil pending: ignored.
        lock.unlock()
        continuation.resume(returning: value)
    }
}

/// A recognized line in Vision's normalized coordinates (origin bottom-left).
struct OCRLine: Equatable {
    var text: String
    var box: CGRect

    /// Groups lines into rows (similar vertical centers), reads rows top to bottom and each row
    /// left to right, and stops at `limit` characters.
    static func join(_ lines: [OCRLine], limit: Int) -> String {
        let sorted = lines.sorted { $0.box.midY > $1.box.midY }
        var rows: [[OCRLine]] = []
        for line in sorted {
            if let last = rows.last?.first, abs(last.box.midY - line.box.midY) < max(last.box.height, line.box.height) * 0.5 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        var output = ""
        for row in rows {
            let text = row.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: "   ")
            if output.count + text.count + 1 > limit {
                output += (output.isEmpty ? "" : "\n") + "[…more text on screen, truncated]"
                break
            }
            output += (output.isEmpty ? "" : "\n") + text
        }
        return output
    }
}

