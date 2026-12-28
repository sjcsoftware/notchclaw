import AppKit
import Observation

/// Root object wiring settings, the gateway connection, the agent session,
/// push-to-talk, and the notch UI state together.
@MainActor
@Observable
final class AppModel {
    let settings: AppSettings
    let gateway: GatewayClient
    let session: AgentSession
    let voice: VoiceController
    let notch: NotchViewModel
    let updater: Updater
    let screenReader: ScreenReader
    let screenNode: ScreenNode
    @ObservationIgnored let edgeGlow = ScreenEdgeGlow()
    @ObservationIgnored private var visionWarmedUp = false
    @ObservationIgnored let hotKey: HotKey
    @ObservationIgnored var openSettings: () -> Void = {}

    /// Set while the user is recording a new shortcut, so the hotkey doesn't fire.
    var isRecordingShortcut = false {
        didSet { applyHotKey() }
    }

    init() {
        settings = AppSettings()
        gateway = GatewayClient()
        var startupLimit = AgentSession.startupTimeLimit
        #if DEBUG
        if let seconds = ProcessInfo.processInfo.environment["NOTCHCLAW_STARTUP_LIMIT"].flatMap(Double.init) {
            startupLimit = .seconds(seconds)
        }
        #endif
        session = AgentSession(gateway: gateway, settings: settings, startupLimit: startupLimit)
        voice = VoiceController()
        notch = NotchViewModel()
        updater = Updater()
        screenReader = ScreenReader()
        screenNode = ScreenNode(operatorClient: gateway, settings: settings, reader: screenReader)
        hotKey = HotKey()

        notch.sizeAdjust = CGSize(width: settings.notchWidthAdjust, height: settings.notchHeightAdjust)
        session.isUserLooking = { [weak self] in self?.notch.isExpanded ?? false }
        session.onAssistantOutput = { [weak self] in self?.assistantProduced() }
        session.onNeedsAdmin = { [weak self] in self?.openAdminSettings() }
        session.onSwitchSession = { [weak self] key in self?.switchSession(to: key) }
        session.captureScreen = { [weak self] maxBytes in
            guard let self, self.settings.visualIntelligence else { throw ScreenReadError.disabled }
            var options = ScreenReader.Options()
            options.maxBytes = maxBytes
            return try await self.screenReader.capture(options)
        }
        screenNode.onAgentRead = { [weak self] result in self?.agentReadScreen(result) }
        screenReader.onReading = { [weak self] screen in
            guard let self else { return }
            if let screen { self.edgeGlow.begin(on: screen) } else { self.edgeGlow.end() }
        }
        voice.onFinished = { [weak self] text in self?.handleTranscript(text) }
        voice.onFailed = { [weak self] in self?.voiceFailed() }
        hotKey.onPress = { [weak self] in self?.pushToTalkPressed() }
        hotKey.onRelease = { [weak self] in self?.pushToTalkReleased() }
    }

    func start() {
        applyConnectionSettings()
        applyHotKey()
        observeNotchSize()
        observeScreenNode()
    }

    /// The node follows the operator connection and the visual intelligence switch.
    private func observeScreenNode() {
        withObservationTracking {
            _ = gateway.state
            _ = settings.visualIntelligence
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.screenNode.apply()
                self?.warmUpVisionIfNeeded()
                self?.observeScreenNode()
            }
        }
        screenNode.apply()
        warmUpVisionIfNeeded()
    }

    private func warmUpVisionIfNeeded() {
        guard settings.visualIntelligence, !visionWarmedUp else { return }
        visionWarmedUp = true
        ScreenReader.warmUp()
    }

    // MARK: Visual intelligence

    /// Whether a message should carry a screenshot: the composer's eye toggle wins, otherwise
    /// NotchClaw attaches the screen when the message refers to it.
    func shouldShareScreen(for text: String, override: Bool? = nil) -> Bool {
        guard settings.visualIntelligence, !text.trimmed.hasPrefix("/") else { return false }
        if let override { return override }
        return settings.autoAttachScreen && ScreenIntent.refersToScreen(text)
    }

    /// The agent looked at the screen through the node: say so, so it never happens unnoticed.
    private func agentReadScreen(_ result: Result<ScreenSnapshot, ScreenReadError>) {
        switch result {
        case .success(let snapshot):
            let place = snapshot.appName.map { " (\($0))" } ?? ""
            session.showToast("\(settings.resolvedName) looked at your screen\(place)")
            notch.flashScreenRead()
        case .failure(.permissionDenied):
            session.showToast("Allow Screen Recording so \(settings.resolvedName) can see your screen")
        case .failure:
            break
        }
    }

    /// Keeps the minimized notch in sync with the Settings fine-tuner, live.
    private func observeNotchSize() {
        withObservationTracking {
            notch.sizeAdjust = CGSize(width: settings.notchWidthAdjust, height: settings.notchHeightAdjust)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeNotchSize() }
        }
    }

    func applyConnectionSettings() {
        gateway.setRequestAdmin(settings.requestAdminAccess)
        gateway.configure(urlString: settings.gatewayURL, token: settings.gatewayToken)
    }

    /// Points the app at another session and reloads its transcript.
    func switchSession(to key: String) {
        let previous = settings.resolvedSessionKey
        settings.sessionKey = key
        session.sessionChanged(from: previous)
    }

    /// Opens Settings on the Gateway tab, where admin access is explained and requested.
    func openAdminSettings() {
        settingsTab = .gateway
        openSettings()
    }

    /// Opens Settings on the Updates tab and starts a check, so progress is visible.
    func checkForUpdates() {
        settingsTab = .updates
        openSettings()
        updater.checkForUpdates()
    }

    enum SettingsTab: Hashable { case gateway, agent, notch, voice, screen, updates }

    /// The Settings tab and window visibility decide when the notch shows its tuning outline.
    var settingsTab: SettingsTab = .gateway { didSet { updateTuning() } }
    var settingsVisible = false { didSet { updateTuning() } }

    private func updateTuning() {
        notch.isTuningSize = settingsVisible && settingsTab == .notch
    }

    /// Set when the shortcut couldn't be registered (usually another app owns it).
    private(set) var hotKeyError: String?

    func applyHotKey() {
        let combo = settings.pushToTalkEnabled && !isRecordingShortcut ? settings.pushToTalk : nil
        let ok = hotKey.register(combo)
        if let combo, !ok {
            hotKeyError = "\(combo.display) is already used by another app. Pick a different shortcut."
        } else if !isRecordingShortcut {
            hotKeyError = nil
        }
    }

    // MARK: Push-to-talk

    /// The last thing the user said, shown in the speech bubble under the agent until it replies.
    var spokenText: String?
    @ObservationIgnored private var expandedForVoice = false
    @ObservationIgnored private var bubbleTask: Task<Void, Never>?

    func toggleListening() {
        if voice.isActive { pushToTalkReleased() } else { pushToTalkPressed() }
    }

    private func pushToTalkPressed() {
        Log.info("Push-to-talk pressed (expanded=\(notch.isExpanded))")
        expandedForVoice = !notch.isExpanded
        // Talking always happens on the default screen, with the agent front and center.
        notch.expand(page: .home)
        session.clearAttention()
        bubbleTask?.cancel()
        spokenText = nil
        voice.begin(localeIdentifier: settings.speechLocale)
    }

    private func pushToTalkReleased() {
        Log.info("Push-to-talk released (phase=\(voice.phase), page=\(notch.page), expanded=\(notch.isExpanded))")
        voice.end()
    }

    /// Leave the error in the bubble long enough to read, then tidy up if we opened for voice.
    private func voiceFailed() {
        guard expandedForVoice else { return }
        bubbleTask?.cancel()
        bubbleTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !notch.isHovering, notch.page == .home, !voice.isActive else { return }
            notch.collapse()
        }
    }

    private func handleTranscript(_ text: String) {
        spokenText = text
        if let command = VoiceCommand.parse(text) {
            perform(command)
            clearBubble(after: 2.5, collapse: true)
        } else if settings.autoSendVoice {
            session.send(text, shareScreen: shouldShareScreen(for: text))
            // Stay open on the home screen while the agent thinks; the reply opens chat.
        } else {
            spokenText = nil
            notch.composerText = text
            notch.showChat(focusComposer: true)
        }
    }

    private func clearBubble(after delay: TimeInterval, collapse: Bool) {
        bubbleTask?.cancel()
        bubbleTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            spokenText = nil
            if collapse, expandedForVoice, !notch.isHovering, notch.page == .home, !voice.isActive {
                notch.collapse()
            }
        }
    }

    /// Replies always land in the chat screen: switch now if open, otherwise on next open.
    private func assistantProduced() {
        bubbleTask?.cancel()
        spokenText = nil
        if notch.isExpanded {
            notch.showChat(focusComposer: false)
        } else {
            notch.chatPending = true
        }
    }

    func perform(_ command: VoiceCommand) {
        switch command {
        case .stop:
            session.abort()
        case .compact:
            session.compact()
        case .newSession:
            session.createSession()
        case .setEffort(let level):
            session.setThinking(level)
        case .setModel(let query):
            if ["default", "the default", "auto"].contains(query) {
                session.setModel(nil)
            } else if let model = VoiceCommand.matchModel(query, in: session.models) {
                session.setModel(model.id)
            } else {
                session.showToast("No model matching “\(query)”")
            }
        }
    }
}
