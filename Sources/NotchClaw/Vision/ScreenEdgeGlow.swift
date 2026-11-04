import AppKit
import Observation
import SwiftUI

/// While NotchClaw reads the screen, the edges of the work area (below the menu bar, above the
/// Dock, side to side) glow like the notch does when the agent replies, so a capture never goes
/// unnoticed. The glow lives in a click-through panel that is itself kept out of every capture.
@MainActor
final class ScreenEdgeGlow {
    /// Keeps the glow up long enough to register even when a capture takes a fraction of a second.
    static let minimumVisible: TimeInterval = 1.3

    private let state = EdgeGlowState()
    private var panel: NSPanel?
    private var shownAt: Date?
    private var hideTask: Task<Void, Never>?
    private var activeReads = 0

    /// Starts (or extends) the glow around `screen`'s visible frame.
    func begin(on screen: NSScreen) {
        activeReads += 1
        guard !AppInfo.isHeadless else { return }
        hideTask?.cancel()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(screen.visibleFrame, display: true)
        panel.orderFrontRegardless()
        if !state.visible { shownAt = Date() }
        state.visible = true
    }

    /// Ends one read; the glow fades once every read is done and it has been seen for a moment.
    func end() {
        activeReads = max(0, activeReads - 1)
        guard activeReads == 0 else { return }
        let elapsed = Date().timeIntervalSince(shownAt ?? .distantPast)
        let wait = max(0, Self.minimumVisible - elapsed)
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled, self.activeReads == 0 else { return }
            self.state.visible = false
            try? await Task.sleep(for: .seconds(0.6))  // Let the fade finish.
            guard !Task.isCancelled, self.activeReads == 0 else { return }
            self.panel?.orderOut(nil)
        }
    }

    var isVisible: Bool { state.visible }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Never part of a screenshot, NotchClaw's or anyone else's.
        panel.sharingType = .none
        #if DEBUG
        if ProcessInfo.processInfo.environment["NOTCHCLAW_GLOW_DEMO"] != nil { panel.sharingType = .readOnly }
        #endif
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: EdgeGlowView(state: state))
        panel.setAccessibilityElement(false)
        return panel
    }
}

@MainActor
@Observable
final class EdgeGlowState {
    var visible = false
}

/// A rotating Siri-colored glow hugging the panel's edges and bleeding inward.
struct EdgeGlowView: View {
    let state: EdgeGlowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || !state.visible)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let gradient = AngularGradient(
                colors: NotchPalette.siri + [NotchPalette.siri[0]], center: .center,
                angle: .degrees(reduceMotion ? 0 : (t * 60).truncatingRemainder(dividingBy: 360)))
            let breathe = reduceMotion ? 1 : 0.82 + 0.18 * sin(t * 2.4)
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            ZStack {
                shape.stroke(gradient, lineWidth: 34).blur(radius: 26).opacity(0.8)
                shape.stroke(gradient, lineWidth: 12).blur(radius: 9).opacity(0.9)
                shape.stroke(gradient, lineWidth: 3)
            }
            .opacity(breathe)
        }
        .opacity(state.visible ? 1 : 0)
        .animation(.easeInOut(duration: state.visible ? 0.25 : 0.5), value: state.visible)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
