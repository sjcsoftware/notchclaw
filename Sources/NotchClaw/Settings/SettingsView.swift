import AVFoundation
import Carbon.HIToolbox
import Speech
import SwiftUI

struct SettingsView: View {
    let app: AppModel

    var body: some View {
        VStack(spacing: 0) {
            tabs
            Divider()
            AppControls(updater: app.updater)
        }
        .frame(width: 520)
    }

    private var tabs: some View {
        TabView(selection: Binding(get: { app.settingsTab }, set: { app.settingsTab = $0 })) {
            GatewaySettings(app: app)
                .tabItem { Label("Gateway", systemImage: "network") }
                .tag(AppModel.SettingsTab.gateway)
            AgentSettings(app: app)
                .tabItem { Label("Agent", systemImage: "face.smiling") }
                .tag(AppModel.SettingsTab.agent)
            NotchSettings(app: app)
                .tabItem { Label("Notch", systemImage: "rectangle.topthird.inset.filled") }
                .tag(AppModel.SettingsTab.notch)
            VoiceSettings(app: app)
                .tabItem { Label("Voice", systemImage: "mic") }
                .tag(AppModel.SettingsTab.voice)
            ScreenSettings(app: app)
                .tabItem { Label("Screen", systemImage: "eye") }
                .tag(AppModel.SettingsTab.screen)
            UpdateSettings(app: app)
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
                .tag(AppModel.SettingsTab.updates)
        }
        .frame(minHeight: 430)
    }
}

/// Restart and Quit, under every tab: NotchClaw has no Dock icon, and its menu bar icon can be hidden.
private struct AppControls: View {
    let updater: Updater
    @State private var restartError: String?

    var body: some View {
        HStack {
            if let restartError {
                Text(restartError).font(.callout).foregroundStyle(.red).lineLimit(2)
            }
            Spacer()
            Button("Restart NotchClaw") {
                do { try AppRelaunch.now() }
                catch { restartError = "Couldn't restart: \(error.localizedDescription)" }
            }
            .help("Quit NotchClaw and open it again")
            Button("Quit NotchClaw") { NSApp.terminate(nil) }
                .help("Quit NotchClaw. Open it from Applications to use it again.")
        }
        .disabled(isReplacingApp)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// Quitting while an update swaps the app bundle could leave it half installed.
    private var isReplacingApp: Bool {
        switch updater.phase {
        case .installing, .relaunching: return true
        default: return false
        }
    }
}

// MARK: - Gateway

private struct GatewaySettings: View {
    let app: AppModel
    @State private var url = ""
    @State private var token = ""
    @State private var sessionKey = ""
    @State private var revealToken = false
    @State private var copiedDevice = false

    var body: some View {
        Form {
            Section {
                TextField("Gateway URL", text: $url, prompt: Text("ws://127.0.0.1:18789"))
                    .onSubmit(apply)
                HStack {
                    Group {
                        if revealToken {
                            TextField("Token", text: $token, prompt: Text("gateway.auth.token"))
                        } else {
                            SecureField("Token", text: $token, prompt: Text("gateway.auth.token"))
                        }
                    }
                    .onSubmit(apply)
                    Button {
                        revealToken.toggle()
                    } label: {
                        Image(systemName: revealToken ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(revealToken ? "Hide token" : "Show token")
                }
                TextField("Session", text: $sessionKey, prompt: Text("main"))
                    .onSubmit(apply)
            } header: {
                Text("Connection")
            } footer: {
                Text("Find these with `openclaw config get gateway` on the gateway host.")
                    .foregroundStyle(.secondary)
            }

            Section("Status") {
                LabeledContent("State") {
                    HStack(spacing: 6) {
                        Circle().fill(stateColor).frame(width: 8, height: 8)
                        Text(stateText).textSelection(.enabled)
                    }
                }
                if let version = app.gateway.serverVersion, app.gateway.state.isConnected {
                    LabeledContent("OpenClaw", value: version)
                }
                if case .pairingRequired(let requestId) = app.gateway.state {
                    LabeledContent("Approve with") {
                        Text("openclaw devices approve \(requestId ?? "--latest")")
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                LabeledContent("Device ID") {
                    HStack {
                        Text(String(SecureStore.shared.identity.deviceId.prefix(16)) + "…")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Button(copiedDevice ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(SecureStore.shared.identity.deviceId, forType: .string)
                            copiedDevice = true
                        }
                        .controlSize(.small)
                    }
                }
            }

            AdminAccessSection(app: app)

            Section {
                HStack {
                    Spacer()
                    Button("Reconnect") { app.gateway.reconnectNow(reason: "settings") }
                        .disabled(!isDirty && app.gateway.state == .idle)
                    Button("Save & Connect", action: apply)
                        .keyboardShortcut(.defaultAction)
                        .disabled(GatewayClient.normalizedURL(url) == nil)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            url = app.settings.gatewayURL
            token = app.settings.gatewayToken
            sessionKey = app.settings.sessionKey
        }
    }

    private var isDirty: Bool {
        url != app.settings.gatewayURL || token != app.settings.gatewayToken || sessionKey != app.settings.sessionKey
    }

    private func apply() {
        let sessionChanged = sessionKey.trimmed != app.settings.sessionKey
        app.settings.gatewayURL = url.trimmed
        app.settings.gatewayToken = token.trimmed
        app.settings.sessionKey = sessionKey.trimmed
        app.applyConnectionSettings()
        if sessionChanged { app.session.sessionChanged() }
        if !app.gateway.state.isConnected { app.gateway.reconnectNow(reason: "settings saved") }
    }

    private var stateText: String {
        switch app.gateway.state {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .offline(let reason): return "Offline — \(reason)"
        case .pairingRequired: return "Waiting for approval on the gateway"
        case .authFailed(let message): return message
        case .idle: return "Not configured"
        }
    }

    private var stateColor: Color {
        switch app.gateway.state {
        case .connected: return .green
        case .connecting, .pairingRequired: return .orange
        case .idle: return .gray
        default: return .red
        }
    }
}

// MARK: - Agent

private struct AgentSettings: View {
    let app: AppModel
    @State private var customEmoji = ""
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var launchError: String?

    private static let emojis = [
        "🦞", "🦀", "🐙", "🦑", "🐳", "🦊", "🐱", "🐶", "🐼", "🦉", "🐝", "🦄",
        "🤖", "👾", "🧠", "✨", "⚡️", "🔥", "🌙", "🪐", "🚀", "🛸", "🧙", "🥷",
        "🎩", "🍀", "🌵", "🍄", "🧊", "💎", "🎧", "🕹️",
    ]

    var body: some View {
        Form {
            Section("Identity") {
                TextField("Name", text: Binding(get: { app.settings.agentName }, set: { app.settings.agentName = $0 }),
                          prompt: Text("OpenClaw"))
                LabeledContent("Emoji") {
                    HStack(spacing: 8) {
                        Text(app.settings.resolvedEmoji).font(.system(size: 26))
                        TextField("Custom", text: $customEmoji, prompt: Text("Type any emoji"))
                            .frame(width: 120)
                            .onChange(of: customEmoji) { _, value in
                                if let first = value.trimmed.first { app.settings.agentEmoji = String(first) }
                            }
                        Button {
                            NSApp.orderFrontCharacterPalette(nil)
                        } label: {
                            Image(systemName: "face.smiling")
                        }
                        .help("Open the emoji picker")
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 12), spacing: 6) {
                    ForEach(Self.emojis, id: \.self) { emoji in
                        Button {
                            app.settings.agentEmoji = emoji
                        } label: {
                            Text(emoji)
                                .font(.system(size: 20))
                                .frame(width: 32, height: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(app.settings.resolvedEmoji == emoji ? Color.accentColor.opacity(0.25) : .clear))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Use \(emoji)")
                    }
                }
            }

            Section("Replies") {
                Toggle("Ask for rich replies (Markdown, charts, images)", isOn: Binding(
                    get: { app.settings.injectMarkdownInstruction }, set: { app.settings.injectMarkdownInstruction = $0 }))
                Text("Asks the agent for Markdown, charts, and images. Slash commands are sent as is.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("App") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, value in
                        do { try LaunchAtLogin.set(value); launchError = nil }
                        catch { launchError = error.localizedDescription; launchAtLogin = LaunchAtLogin.isEnabled }
                    }
                if let launchError { Text(launchError).font(.callout).foregroundStyle(.red) }
                Toggle("Show menu bar icon", isOn: Binding(
                    get: { app.settings.showMenuBarIcon }, set: { app.settings.showMenuBarIcon = $0 }))
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Notch

private struct NotchSettings: View {
    let app: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Show usage", isOn: Binding(get: { app.settings.showUsage }, set: {
                    app.settings.showUsage = $0
                    if $0 { app.session.refreshSpend() }
                }))
                Picker("Codex window", selection: Binding(get: { app.settings.usageWindow }, set: { app.settings.usageWindow = $0 })) {
                    ForEach(UsageWindowChoice.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!app.settings.showUsage)
                Picker("API spend", selection: Binding(get: { app.settings.spendPeriod }, set: { app.settings.spendPeriod = $0 })) {
                    ForEach(SpendPeriod.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!app.settings.showUsage)
                if let usage = app.session.usage, !usage.windows.isEmpty {
                    LabeledContent("Codex now") {
                        Text(usage.windows.map { "\($0.label) \(Int($0.usedPercent))%" }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                    }
                }
                if let spend = app.session.spend {
                    LabeledContent("API spend now") {
                        Text(SpendPeriod.allCases.map { "\($0.title) \(APISpend.format(spend.total($0)))" }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Usage")
            } footer: {
                Text("With a Codex (ChatGPT) login, the notch shows your limit. With an API key, it shows what you spent, estimated by OpenClaw from list prices.")
                    .foregroundStyle(.secondary)
            }

            NotchSizeTuner(app: app)

            Section("Expanded size limit") {
                LabeledContent("Max height") {
                    HStack {
                        Slider(value: Binding(get: { app.settings.maxHeightFraction }, set: { app.settings.maxHeightFraction = $0 }),
                               in: 0.3...0.9, step: 0.05)
                        Text("\(Int(app.settings.maxHeightFraction * 100))% of screen")
                            .monospacedDigit()
                            .frame(width: 110, alignment: .trailing)
                    }
                }
                LabeledContent("Max width") {
                    HStack {
                        Slider(value: Binding(get: { app.settings.maxWidthFraction }, set: { app.settings.maxWidthFraction = $0 }),
                               in: 0.3...0.8, step: 0.05)
                        Text("\(Int(app.settings.maxWidthFraction * 100))% of screen")
                            .monospacedDigit()
                            .frame(width: 110, alignment: .trailing)
                    }
                }
            }

            Section("Feedback") {
                Toggle("Glow when the agent replies or needs you", isOn: Binding(
                    get: { app.settings.glowOnReply }, set: { app.settings.glowOnReply = $0 }))
                Toggle("Haptic tap when the notch opens", isOn: Binding(
                    get: { app.settings.hapticFeedback }, set: { app.settings.hapticFeedback = $0 }))
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Screen (visual intelligence)

private struct ScreenSettings: View {
    let app: AppModel
    @State private var permitted = ScreenReader.hasPermission
    @State private var testing = false
    @State private var preview: NSImage?
    @State private var testResult: String?
    @State private var copied: String?
    @State private var resetNote: String?

    private var node: ScreenNode { app.screenNode }

    var body: some View {
        Form {
            Section {
                Toggle("Let NotchClaw read your screen when you ask", isOn: Binding(
                    get: { app.settings.visualIntelligence }, set: { app.settings.visualIntelligence = $0 }))
                Toggle("Share the screen automatically when a message refers to it", isOn: Binding(
                    get: { app.settings.autoAttachScreen }, set: { app.settings.autoAttachScreen = $0 }))
                    .disabled(!app.settings.visualIntelligence)
            } header: {
                Text("Visual intelligence")
            } footer: {
                Text("NotchClaw reads the text on your screen on-device, and sends both with your message. Turn this off and nothing is ever captured.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Screen Recording") {
                    Label(permitted ? "Allowed" : "Not allowed",
                          systemImage: permitted ? "checkmark.circle.fill" : "xmark.circle")
                        .foregroundStyle(permitted ? .green : .secondary)
                }
                HStack {
                    if !permitted {
                        Button("Quit & Reopen") { try? AppRelaunch.now() }
                            .help("macOS applies a new Screen Recording permission after NotchClaw restarts")
                    }
                    Spacer()
                    if !permitted {
                        Button("Reset Permission", action: resetScreenPermission)
                            .help("Use this if NotchClaw is already switched on in System Settings but still not allowed")
                    }
                    Button("Open Privacy Settings") { ScreenReader.openPrivacySettings() }
                }
                if !permitted {
                    Text(resetNote ?? "Already on in System Settings? Click Reset Permission, allow NotchClaw again, then quit and reopen.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 12) {
                    if let preview {
                        Image(nsImage: preview)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 160, maxHeight: 100)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                            .accessibilityLabel("Preview of the captured screen")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Button(testing ? "Capturing…" : "Test Capture", action: test)
                                .disabled(testing || !app.settings.visualIntelligence)
                            if preview != nil || testResult != nil {
                                Button("Clear") {
                                    preview = nil
                                    testResult = nil
                                }
                                .disabled(testing)
                            }
                        }
                        if let testResult {
                            Text(testResult).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            } header: {
                Text("Permission")
            } footer: {
                Text("macOS needs Screen Recording permission for NotchClaw. After allowing it, quit and reopen NotchClaw.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Status") { nodeStatus }
                if !node.approvalCommands.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(app.gateway.hasAdmin
                             ? "Approving automatically. If it doesn't finish, run on the gateway host:"
                             : "Run once on the gateway host (or turn on Admin access to approve automatically):")
                            .font(.callout)
                        ForEach(node.approvalCommands, id: \.self) { command($0) }
                    }
                    .padding(.vertical, 2)
                }
                LabeledContent("Agent tool") {
                    Text(ScreenNode.toolName).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                }
                LabeledContent("Skill") {
                    Text(ScreenNode.skillName).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                }
                if let last = node.lastAgentRead {
                    LabeledContent("Last looked") {
                        Text(last, style: .relative).foregroundStyle(.secondary) + Text(" ago").foregroundStyle(.secondary)
                    }
                }
                if let problem = node.publishError {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
            } header: {
                Text("Agent access")
            } footer: {
                Text("Lets your agent look at your screen on its own. The notch flashes each time.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { permitted = ScreenReader.hasPermission }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permitted = ScreenReader.hasPermission
        }
    }

    @ViewBuilder
    private var nodeStatus: some View {
        switch node.status {
        case .off:
            Label("Off", systemImage: "eye.slash").foregroundStyle(.secondary)
        case .waitingForGateway:
            Label("Waits for the gateway connection", systemImage: "clock").foregroundStyle(.secondary)
        case .connecting:
            Label("Connecting…", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
        case .needsDeviceApproval:
            Label("Waiting for approval of this Mac's node", systemImage: "hourglass").foregroundStyle(.orange)
        case .needsCommandApproval:
            Label("Waiting for approval of screen access", systemImage: "hourglass").foregroundStyle(.orange)
        case .approving:
            Label("Approving…", systemImage: "checkmark.shield").foregroundStyle(.secondary)
        case .ready:
            Label("Ready: your agent can look when needed", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    private func resetScreenPermission() {
        if PrivacyReset.reset(["ScreenCapture"]) {
            ScreenReader.requestPermission()
            resetNote = "Reset. Allow NotchClaw in the prompt or in System Settings, then click Quit & Reopen."
        } else {
            ScreenReader.openPrivacySettings()
            resetNote = "Couldn't reset automatically. In System Settings, select NotchClaw, click −, add it again, then quit and reopen."
        }
    }

    private func test() {
        testing = true
        testResult = nil
        let started = Date()
        Task {
            defer { testing = false }
            do {
                let snapshot = try await app.screenReader.capture()
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                preview = NSImage(data: snapshot.imageData)
                let words = snapshot.text.split(whereSeparator: \.isWhitespace).count
                testResult = "Read \(words) words from \(snapshot.appDescription ?? "the screen") in \(ms) ms."
            } catch {
                preview = nil
                testResult = error.localizedDescription
            }
            permitted = ScreenReader.hasPermission
        }
    }

    private func command(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            Spacer()
            Button(copied == text ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = text
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
    }
}

// MARK: - Updates

private struct UpdateSettings: View {
    let app: AppModel

    private var updater: Updater { app.updater }

    var body: some View {
        Form {
            Section {
                LabeledContent("Installed version") {
                    Text(installedVersion).monospacedDigit().textSelection(.enabled)
                }
                if let from = updater.updatedFrom, updater.phase == .idle {
                    Label("Updated from \(from) to \(AppInfo.version)", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                }
                status
                HStack {
                    if let latest = updater.latest {
                        Link("Release notes for \(latest.version.description)", destination: latest.pageURL)
                    }
                    Spacer()
                    Button("Check for Updates") { updater.checkForUpdates() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(updater.isBusy)
                }
            } header: {
                Text("NotchClaw")
            } footer: {
                Text("After an update, you must allow microphone and screen access again.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var installedVersion: String {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        return AppInfo.version + (build.map { " (\($0))" } ?? "")
    }

    @ViewBuilder
    private var status: some View {
        switch updater.phase {
        case .idle:
            EmptyView()
        case .checking:
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking GitHub…")
                }
            }
        case .upToDate(let version):
            LabeledContent("Status") {
                Label("You're up to date (\(version))", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        case .downloading(let version, let fraction):
            VStack(alignment: .leading, spacing: 6) {
                Text("Downloading NotchClaw \(version)…")
                ProgressView(value: fraction)
                    .accessibilityLabel("Download progress")
            }
        case .installing(let version):
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Installing \(version)…")
                }
            }
        case .relaunching(let version):
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Restarting into \(version)…")
                }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                Link("Open the Releases page", destination: Updater.releasesPage)
                    .font(.callout)
            }
        }
    }
}

// MARK: - Voice

private struct VoiceSettings: View {
    let app: AppModel
    @State private var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var speechStatus = SFSpeechRecognizer.authorizationStatus()

    var body: some View {
        Form {
            Section {
                Toggle("Hold-to-talk shortcut", isOn: Binding(
                    get: { app.settings.pushToTalkEnabled },
                    set: { app.settings.pushToTalkEnabled = $0; app.applyHotKey() }))
                LabeledContent("Shortcut") {
                    ShortcutRecorder(app: app)
                }
                .disabled(!app.settings.pushToTalkEnabled)
                if let error = app.hotKeyError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
                Toggle("Send automatically when released", isOn: Binding(
                    get: { app.settings.autoSendVoice }, set: { app.settings.autoSendVoice = $0 }))
                Picker("Language", selection: Binding(get: { app.settings.speechLocale }, set: { app.settings.speechLocale = $0 })) {
                    Text("System (\(Locale.current.localizedString(forIdentifier: Locale.current.identifier) ?? "default"))").tag("")
                    ForEach(Self.locales, id: \.self) { id in
                        Text(Locale.current.localizedString(forIdentifier: id) ?? id).tag(id)
                    }
                }
            } header: {
                Text("Push to talk")
            } footer: {
                Text("Hold the shortcut, speak, and release. Say “set effort to high”, “switch model to sonnet”, “new session”, or “stop” to control the agent.")
                    .foregroundStyle(.secondary)
            }

            Section("Permissions") {
                LabeledContent("Microphone") { permission(micStatus == .authorized) }
                LabeledContent("Speech recognition") { permission(speechStatus == .authorized) }
                HStack {
                    Spacer()
                    Button("Request Access") {
                        Task {
                            _ = await VoiceController.ensurePermissions()
                            micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
                            speechStatus = SFSpeechRecognizer.authorizationStatus()
                        }
                    }
                    Button("Reset Permission") {
                        if PrivacyReset.reset(["Microphone", "SpeechRecognition"]) {
                            Task {
                                _ = await VoiceController.ensurePermissions()
                                micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
                                speechStatus = SFSpeechRecognizer.authorizationStatus()
                            }
                        } else {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                        }
                    }
                    .help("Use this if NotchClaw is already switched on in System Settings but still not allowed")
                    Button("Open Privacy Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private static var locales: [String] {
        SFSpeechRecognizer.supportedLocales().map(\.identifier).sorted()
    }

    private func permission(_ granted: Bool) -> some View {
        Label(granted ? "Allowed" : "Not allowed", systemImage: granted ? "checkmark.circle.fill" : "xmark.circle")
            .foregroundStyle(granted ? .green : .secondary)
    }
}

/// Click, then press a key combination. Esc cancels.
private struct ShortcutRecorder: View {
    let app: AppModel
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack {
            Button {
                recording ? stop() : start()
            } label: {
                Text(recording ? "Press shortcut…" : app.settings.pushToTalk.display)
                    .frame(minWidth: 120)
            }
            .help("Click and press a new shortcut")
            if app.settings.pushToTalk != .defaultPushToTalk {
                Button("Reset") { app.settings.pushToTalk = .defaultPushToTalk; app.applyHotKey() }
                    .controlSize(.small)
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        app.isRecordingShortcut = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stop()
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var carbon: UInt32 = 0
            if flags.contains(.command) { carbon |= UInt32(cmdKey) }
            if flags.contains(.option) { carbon |= UInt32(optionKey) }
            if flags.contains(.control) { carbon |= UInt32(controlKey) }
            if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
            let isFunctionKey = (Int(kVK_F1)...Int(kVK_F20)).contains(Int(event.keyCode))
                || [kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19].contains(Int(event.keyCode))
            guard carbon != 0 || isFunctionKey else {
                NSSound.beep()
                return nil
            }
            app.settings.pushToTalk = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: carbon)
            stop()
            app.applyHotKey()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        app.isRecordingShortcut = false
    }
}

/// Live fine-tuning of the minimized notch so it lines up with the hardware cutout.
private struct NotchSizeTuner: View {
    let app: AppModel

    var body: some View {
        let geometry = app.notch.geometry
        let size = app.notch.closedSize
        Section {
            LabeledContent("Detected notch") {
                Text("\(Int(geometry.notchWidth)) × \(Int(geometry.notchHeight)) pt")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            adjustRow(
                "Width", value: Binding(get: { app.settings.notchWidthAdjust }, set: { app.settings.notchWidthAdjust = $0 }),
                range: AppSettings.notchWidthAdjustRange, result: size.width)
            adjustRow(
                "Height", value: Binding(get: { app.settings.notchHeightAdjust }, set: { app.settings.notchHeightAdjust = $0 }),
                range: AppSettings.notchHeightAdjustRange, result: size.height)
            HStack {
                Text("Outlined in blue while this page is open.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset") {
                    app.settings.notchWidthAdjust = 0
                    app.settings.notchHeightAdjust = 0
                }
                .disabled(app.settings.notchWidthAdjust == 0 && app.settings.notchHeightAdjust == 0)
            }
        } header: {
            Text("Minimized notch size")
        } footer: {
            Text("Nudge until the black box covers your Mac's notch.")
                .foregroundStyle(.secondary)
        }
    }

    private func adjustRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, result: CGFloat) -> some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: value, in: range, step: 1)
                    .frame(minWidth: 140)
                    .accessibilityLabel("\(title) adjustment")
                Text(value.wrappedValue == 0 ? "±0" : String(format: "%+.0f", value.wrappedValue))
                    .monospacedDigit()
                    .frame(width: 34, alignment: .trailing)
                Stepper(title, value: value, in: range, step: 1)
                    .labelsHidden()
                    .accessibilityLabel("\(title) adjustment")
                Text("\(Int(result)) pt")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
            }
        }
    }
}

/// Explains and requests `operator.admin`, which OpenClaw requires for Reset and Compact.
private struct AdminAccessSection: View {
    let app: AppModel
    @State private var copied: String?

    var body: some View {
        Section {
            Toggle("Request admin access", isOn: Binding(
                get: { app.settings.requestAdminAccess },
                set: { value in
                    app.settings.requestAdminAccess = value
                    app.gateway.setRequestAdmin(value)
                }))
            LabeledContent("Status") { status }
            if app.settings.requestAdminAccess, !app.gateway.hasAdmin {
                VStack(alignment: .leading, spacing: 8) {
                    Text("On the gateway host, run:")
                        .font(.callout)
                    command("openclaw devices list")
                    command("openclaw devices approve \(pendingRequestId ?? "--latest")")
                    Text(pendingRequestId == nil
                         ? "`--latest` approves the newest request; check it's NotchClaw's first."
                         : "NotchClaw switches over within a few seconds of approval.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Admin access")
        } footer: {
            Text("Needed to reset or compact a session. NotchClaw keeps working until you approve it.")
                .foregroundStyle(.secondary)
        }
    }

    private var pendingRequestId: String? {
        if case .pending(let id) = app.gateway.adminAccess { return id }
        return nil
    }

    @ViewBuilder
    private var status: some View {
        if app.gateway.hasAdmin {
            Label("Granted — Reset and Compact are available", systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
        } else if !app.settings.requestAdminAccess {
            Label("Not requested — Reset and Compact are unavailable", systemImage: "lock")
                .foregroundStyle(.secondary)
        } else if !app.gateway.state.isConnected {
            Label("Will request when connected", systemImage: "clock")
                .foregroundStyle(.secondary)
        } else {
            Label("Waiting for approval on the gateway", systemImage: "hourglass")
                .foregroundStyle(.orange)
        }
    }

    private func command(_ text: String) -> some View {
        HStack {
            Text(text)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
            Spacer()
            Button(copied == text ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = text
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
    }
}
