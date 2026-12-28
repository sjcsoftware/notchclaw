import AppKit
import Observation

/// Physical notch measurements for the screen hosting the overlay.
struct NotchGeometry: Equatable {
    var screenFrame: CGRect
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    var hasNotch: Bool

    static let fallback = NotchGeometry(
        screenFrame: CGRect(x: 0, y: 0, width: 1470, height: 956), notchWidth: 185, notchHeight: 32, hasNotch: false)

    @MainActor
    static func of(_ screen: NSScreen) -> NotchGeometry {
        let hasNotch = screen.safeAreaInsets.top > 0
        var width: CGFloat = 185
        if let left = screen.auxiliaryTopLeftArea?.width, let right = screen.auxiliaryTopRightArea?.width {
            width = screen.frame.width - left - right
        }
        let menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
        let height = hasNotch ? screen.safeAreaInsets.top : max(24, min(menuBarHeight, 32))
        return NotchGeometry(screenFrame: screen.frame, notchWidth: width, notchHeight: height, hasNotch: hasNotch)
    }

    /// Prefer the built-in display with a notch; otherwise the main screen.
    @MainActor
    static func preferredScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }
}

enum NotchLayout {
    static let homeWidth: CGFloat = 620
    static let headerTopPadding: CGFloat = 10
    static let baseExpandedWidth: CGFloat = 620
    static let minExpandedHeight: CGFloat = 150
    static let glowPadding: CGFloat = 36
    static let closedCorners = (top: CGFloat(6), bottom: CGFloat(13))
    static let openCorners = (top: CGFloat(14), bottom: CGFloat(26))
    /// Side inset for expanded content: clears the concave top "ears" plus a comfortable visible margin.
    static let contentInset: CGFloat = openCorners.top + 26
    /// Extra inset for the header row, which sits closest to the curved top corners.
    static let headerInset: CGFloat = 6
    /// Space between the header's contents and each side of the notch.
    static let notchClearance: CGFloat = 6
}

/// UI state for the notch overlay.
@MainActor
@Observable
final class NotchViewModel {
    enum Page { case home, chat }

    var geometry: NotchGeometry = .fallback
    private(set) var isExpanded = false
    /// Home (agent + controls) is the default; chat opens on demand or when a reply arrives.
    var page: Page = .home
    /// A reply arrived while collapsed: the next open goes straight to chat.
    var chatPending = false
    var isHovering = false
    /// SwiftUI's own hover signal for the visible notch content.
    var viewHovering = false
    /// Visible notch content frame in the hosting view's (top-left origin) coordinates.
    var contentFrame: CGRect = .zero
    var composerText = ""
    var composerFocused = false
    var isPinned = false
    var isMenuOpen = false
    /// Last measured transcript height, so the chat page opens at full size.
    @ObservationIgnored var chatContentHeight: CGFloat = 0
    /// Asks the composer to take keyboard focus once it is on screen.
    var wantsComposerFocus = false
    /// True while the size tuner in Settings is visible: outlines the minimized notch.
    var isTuningSize = false
    /// Width/height fine-tuning from Settings, applied to the minimized notch.
    var sizeAdjust: CGSize = .zero
    /// Makes the overlay panel key so the composer can receive typing.
    @ObservationIgnored var requestKeyWindow: () -> Void = {}
    /// Share-screen choice for the next message from the composer's eye button (nil: automatic).
    var screenOverride: Bool?
    /// Briefly true after the agent reads the screen, so it never happens unnoticed.
    private(set) var isScreenReadFlashing = false
    @ObservationIgnored private var flashTask: Task<Void, Never>?

    func flashScreenRead() {
        isScreenReadFlashing = true
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            self?.isScreenReadFlashing = false
        }
    }

    /// The minimized notch frame. Its visible body matches the detected hardware notch (the
    /// concave top "ears" extend past it on each side) plus the user's fine-tuning.
    var closedSize: CGSize {
        CGSize(
            width: max(40, geometry.notchWidth + NotchLayout.closedCorners.top * 2 + sizeAdjust.width),
            height: max(8, geometry.notchHeight + sizeAdjust.height))
    }

    func maxExpandedSize(settings: AppSettings) -> CGSize {
        let frame = geometry.screenFrame
        let width = max(NotchLayout.baseExpandedWidth, frame.width * settings.maxWidthFraction)
        let height = max(NotchLayout.minExpandedHeight + 120, frame.height * settings.maxHeightFraction)
        return CGSize(width: min(width, frame.width - 40), height: min(height, frame.height - 40))
    }

    func expand(page requested: Page? = nil) {
        if let requested { page = requested }
        guard !isExpanded else { return }
        if requested == nil { page = chatPending ? .chat : .home }
        chatPending = false
        isExpanded = true
        if UserDefaults.standard.object(forKey: "hapticFeedback") as? Bool ?? true {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    func collapse() {
        guard isExpanded else { return }
        isExpanded = false
        composerFocused = false
        viewHovering = false
        if !isPinned { page = .home }
    }

    func showChat(focusComposer: Bool) {
        page = .chat
        if focusComposer { wantsComposerFocus = true }
    }

    /// Whether leaving the panel should close it.
    var canAutoCollapse: Bool {
        !isPinned && !isMenuOpen && !(composerFocused && !composerText.trimmed.isEmpty)
    }
}
