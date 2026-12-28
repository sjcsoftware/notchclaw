import AppKit
import Foundation
import Observation

/// Conversation + run state for one OpenClaw session, driven by gateway events.
@MainActor
@Observable
final class AgentSession {
    nonisolated static let markdownInstruction =
        "<notchclaw-format>Reply in GitHub-flavored Markdown: short headings, lists, tables for comparisons, "
        + "**bold** key terms, and fenced code blocks with a language tag. When numbers are easier to grasp visually, "
        + "add a chart as a fenced ```chart block containing JSON like "
        + "{\"type\":\"bar|line|area|point|pie\",\"title\":\"…\",\"x\":\"axis label\",\"y\":\"axis label\","
        + "\"data\":[{\"x\":\"Mon\",\"y\":3,\"series\":\"optional\"}]}. When a picture is requested or would "
        + "clearly help, use your image generation tool. Keep it skimmable.</notchclaw-format>"

    var items: [ChatItem] = []
    var activity: AgentActivity = .idle
    var attention: AttentionReason?
    private(set) var approvals: [PendingApproval] = []
    var usage: UsageInfo?
    /// What API-key providers cost; nil when everything runs on a subscription login.
    var spend: APISpend?
    private(set) var models: [ModelOption] = []
    var sessionSettings = SessionSettings()
    private(set) var toast: String?
    private(set) var historyLoaded = false
    /// Decoded agent images keyed by attachment id.
    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var imageLoads: Set<String> = []

    /// How long a run may show no sign of life (text, tools, plan, commentary) before it counts as failed.
    nonisolated static let startupTimeLimit: Duration = .seconds(120)
    nonisolated static let noResponseMessage = "The model didn't respond. Check that it's reachable, then try again."

    @ObservationIgnored private let gateway: any AgentGateway
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let startupLimit: Duration
    /// The run the UI is following.
    @ObservationIgnored private var activeRunId: String?
    /// The newest message sent from here that hasn't ended: its idempotency key until the
    /// gateway names the run.
    @ObservationIgnored private var ownRunId: String?
    /// Every unfinished run started from here, including ones queued behind another.
    @ObservationIgnored private var sentRuns: Set<String> = []
    /// Messages whose `chat.send` hasn't been answered yet.
    @ObservationIgnored private var sending: [OutgoingMessage] = []
    /// Runs whose terminal event was already handled (terminal events can be re-delivered).
    @ObservationIgnored private var finalizedRuns = RecentRuns()
    /// Runs the user stopped (or that timed out). Nothing they still send is shown.
    @ObservationIgnored private var stoppedRuns = RecentRuns()
    /// Runs that have shown a sign of life, so the startup limit no longer applies.
    @ObservationIgnored private var producedRuns = RecentRuns()
    /// What the last stop ended, so a history reload keeps its message, partial reply, and error.
    @ObservationIgnored private var lastStopped: Set<String> = []
    @ObservationIgnored private var startupWait: StartupWait?
    /// Events from unknown runs, held while a stopped message's run id is still unknown.
    @ObservationIgnored private var heldEvents: [(name: String, payload: JSON)] = []
    /// Aborts and denials the gateway hasn't received; sent again after reconnecting.
    @ObservationIgnored private var pendingAborts: [(sessionKey: String, runId: String)] = []
    @ObservationIgnored private var pendingDenials: [PendingApproval] = []
    /// The session-wide abort in progress. A new message waits for it, so it can't be caught by it.
    @ObservationIgnored private var abortRequest: Task<Void, Never>?
    /// What the user last had on screen per run, to tell genuinely new replies from repeats.
    @ObservationIgnored private var seenContent: [String: String] = [:]
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?
    @ObservationIgnored private var usageTimer: Timer?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var usageRetries = 0
    @ObservationIgnored private var spendTask: Task<Void, Never>?
    @ObservationIgnored private var spendCheckedAt = Date.distantPast

    /// Lets the UI suppress attention while the user is already looking.
    @ObservationIgnored var isUserLooking: () -> Bool = { false }
    @ObservationIgnored var onAttention: ((AttentionReason) -> Void)?
    /// What the agent is doing in the current run (tools, commentary, plan).
    private(set) var progress = RunProgress()
    /// Recent sessions for the picker (newest first).
    private(set) var sessions: [SessionSummary] = []
    @ObservationIgnored private var sessionsReload: Task<Void, Never>?
    /// Switches the app to another session key (owned by AppModel, which persists the choice).
    @ObservationIgnored var onSwitchSession: ((String) -> Void)?
    /// Asked when an action needs `operator.admin` that this device doesn't have.
    @ObservationIgnored var onNeedsAdmin: (() -> Void)?
    /// Fired when the agent starts producing (or finishes) visible reply text.
    @ObservationIgnored var onAssistantOutput: (() -> Void)?
    /// Captures the screen for a message that shares it (nil when visual intelligence is off).
    @ObservationIgnored var captureScreen: ((_ maxBytes: Int?) async throws -> ScreenSnapshot)?

    init(gateway: any AgentGateway, settings: AppSettings, startupLimit: Duration = AgentSession.startupTimeLimit) {
        self.gateway = gateway
        self.settings = settings
        self.startupLimit = startupLimit
        gateway.onEvent = { [weak self] name, payload in self?.handleEvent(name, payload) }
        gateway.onConnected = { [weak self] in self?.didConnect() }
        usageTimer = Timer.scheduledTimer(withTimeInterval: 90, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshUsage()
                self?.refreshSpendIfOld()
            }
        }
    }

    var sessionKey: String { settings.resolvedSessionKey }
    var latestAssistantText: String? { items.last(where: { $0.role == .assistant })?.text }

    /// Called when the user opens the notch: everything on screen now counts as seen.
    func clearAttention() {
        attention = nil
        for item in items where item.role == .assistant {
            if let runId = item.runId { seenContent[runId] = Self.fingerprint(item) }
        }
    }

    private func markSeen(runId: String) {
        guard let item = items.last(where: { $0.role == .assistant && $0.runId == runId }) else { return }
        seenContent[runId] = Self.fingerprint(item)
    }

    /// True when the reply has text or images the user hasn't had on screen yet.
    private func hasUnseenContent(runId: String) -> Bool {
        guard let item = items.last(where: { $0.role == .assistant && $0.runId == runId }) else { return false }
        return seenContent[runId] != Self.fingerprint(item)
    }

    nonisolated static func fingerprint(_ item: ChatItem) -> String {
        item.text.trimmed + "|" + item.images.map(\.id).joined(separator: ",")
    }

    // MARK: Connection

    private func didConnect() {
        retryPendingStops()
        Task {
            _ = try? await gateway.request("sessions.messages.subscribe", ["key": .string(sessionKey)], timeout: 10)
        }
        loadHistory()
        refreshSessionSettings()
        loadModels()
        refreshUsage()
        refreshSpend()
        loadSessions()
    }

    /// Called when the configured session key changes.
    func sessionChanged(from previousKey: String? = nil) {
        if let previousKey, gateway.state.isConnected {
            Task { _ = try? await gateway.request("sessions.messages.unsubscribe", ["key": .string(previousKey)], timeout: 10) }
        }
        for outgoing in sending where outgoing.fate == .wanted {
            outgoing.fate = .abandoned
            outgoing.task?.cancel()
        }
        sending.removeAll { !$0.isRequested }
        heldEvents.removeAll()
        sentRuns.removeAll()
        lastStopped.removeAll()
        items.removeAll()
        activity = .idle
        goIdle()
        historyLoaded = false
        sessionSettings = SessionSettings()
        guard gateway.state.isConnected else { return }
        didConnect()
    }

    /// Rows per history page. Tool calls and results are rows too, so pages are generous.
    nonisolated static let historyPageSize = 150

    /// Whether older transcript rows exist beyond what's loaded.
    private(set) var hasOlderHistory = false
    private(set) var isLoadingOlder = false
    @ObservationIgnored private var olderOffset: Int?

    func loadHistory() {
        let key = sessionKey
        // Only runs that were already going can be judged by the answer, not ones sent meanwhile.
        var running = sentRuns.subtracting(sending.map(\.idempotencyKey))
        if let activeRunId { running.insert(activeRunId) }
        Task {
            do {
                let result = try await gateway.request(
                    "chat.history",
                    ["sessionKey": .string(key), "limit": .int(Int64(Self.historyPageSize))],
                    timeout: 25)
                guard key == sessionKey else { return }
                applyHistory(result, runningAtRequest: running)
            } catch {
                Log.error("chat.history failed: \(error.localizedDescription)")
            }
        }
    }

    /// Fetches the next older page(s) and prepends them. Skips ahead past pages that hold
    /// only tool rows so scrolling up always reveals earlier conversation.
    func loadOlderHistory() {
        guard hasOlderHistory, !isLoadingOlder, let start = olderOffset, gateway.state.isConnected else { return }
        isLoadingOlder = true
        Task {
            defer { isLoadingOlder = false }
            var offset = start
            for _ in 0..<5 {
                guard let result = try? await gateway.request(
                    "chat.history",
                    ["sessionKey": .string(sessionKey), "limit": .int(Int64(Self.historyPageSize)), "offset": .int(Int64(offset))],
                    timeout: 25)
                else { return }
                let older = Self.historyItems(from: result, page: offset)
                let known = Set(items.map(\.id))
                let fresh = older.filter { !known.contains($0.id) }
                items.insert(contentsOf: fresh, at: 0)
                updatePaging(result)
                guard let next = olderOffset, hasOlderHistory else { return }
                if !fresh.isEmpty { return }
                offset = next  // Only tool rows on that page: keep going.
            }
        }
    }

    private func updatePaging(_ result: JSON) {
        let next = result["nextOffset"]?.int.map(Int.init)
        hasOlderHistory = result["hasMore"]?.bool == true && next != nil
        olderOffset = next
    }

    /// Displayable user/assistant messages from a chat.history page.
    nonisolated static func historyItems(from result: JSON, page: Int) -> [ChatItem] {
        var restored: [ChatItem] = []
        for (index, message) in (result["messages"]?.array ?? []).enumerated() {
            let role = message["role"]?.string
            guard role == "user" || role == "assistant" else { continue }
            var text = MessageText.extract(message) ?? ""
            let attachments = role == "assistant" ? MessageText.images(message) : []
            guard !text.isEmpty || !attachments.isEmpty else { continue }
            var screen: ScreenShare?
            if role == "user" {
                if let stripped = ScreenContext.strip(text) {
                    text = stripped.text
                    screen = ScreenShare(state: .attached, app: stripped.sharedApp)
                }
                text = MessageText.stripInstruction(text)
            }
            let meta = message["__openclaw"]
            let id = meta?["id"]?.string ?? message["id"]?.string ?? message["messageId"]?.string ?? "h\(page)-\(index)"
            var item = ChatItem(id: id, role: role == "user" ? .user : .assistant, text: text, images: attachments)
            item.screen = screen
            item.runId = meta?["runId"]?.string
            if let ts = message["timestamp"]?.double ?? message["ts"]?.double {
                item.date = Date(timeIntervalSince1970: ts > 1e12 ? ts / 1000 : ts)
            }
            restored.append(item)
        }
        return restored
    }

    private func applyHistory(_ result: JSON, runningAtRequest: Set<String>) {
        let restored = Self.historyItems(from: result, page: 0)
        updatePaging(result)
        let inFlight = result["inFlightRun"]
        let inFlightId = inFlight?["runId"]?.text
        let listed = Set(result["sessionInfo"]?["activeRunIds"]?.array?.compactMap(\.string) ?? [])

        // A run that was going when we asked and isn't any more ended while we weren't listening.
        let current = sentRuns.union([activeRunId].compactMap { $0 })
        let missed = runningAtRequest.filter { current.contains($0) && $0 != inFlightId && !listed.contains($0) }
        let lastUser = restored.lastIndex { $0.role == .user }
        let latestReply = restored[(lastUser.map { $0 + 1 } ?? 0)...].last { $0.role == .assistant }
        // The transcript may not have reached the missed run's message; then that reply is an older one.
        let missedMessage = items.last { $0.role == .user && $0.runId.map(missed.contains) == true }
        let isAnswered = latestReply != nil && !missed.isEmpty
            && (missedMessage == nil || missedMessage?.text == lastUser.map { restored[$0].text })

        // Keep what history doesn't contain yet: a message just sent, a live or stopped reply, its error.
        let keep = current.union(lastStopped)
        let local = items.filter { item in
            let runId = item.runId ?? ""
            guard item.isStreaming || keep.contains(runId) else { return false }
            // A stopped reply can share its run with commentary history already has, so compare its text.
            let isStoppedReply = item.role == .assistant && stoppedRuns.contains(runId)
            if restored.contains(where: {
                $0.role == item.role && ($0.text == item.text || ($0.runId == item.runId && !isStoppedReply))
            }) { return false }
            guard item.role == .assistant, let latestReply else { return true }
            if missed.contains(runId), isAnswered { return false }  // The finished reply replaces the partial one.
            let (a, b) = (latestReply.text.trimmed, item.text.trimmed)
            return !(isStoppedReply && (a.hasPrefix(b) || b.hasPrefix(a)))
        }
        let sentMessages = Dictionary(
            items.filter { $0.role == .user }.compactMap { item in item.runId.map { ($0, item) } }, uniquingKeysWith: { $1 })
        items = restored + local

        let wasBusy = activity.isBusy
        for runId in missed {
            closeReply(runId: runId)
            endRun(runId)
        }
        if let inFlight, let inFlightId {
            let message = sentMessages[inFlightId]
            restoreInFlight(inFlight, runId: inFlightId, hasOutput: Self.hasOutput(result, sent: message))
        }
        if isAnswered, wasBusy, activity == .idle {
            onAssistantOutput?()
            raiseAttention(.reply)
        }
        if let info = result["sessionInfo"] {
            sessionSettings.merge(row: info)
        }
        historyLoaded = true
    }

    /// Picks up a run the gateway reports as still going.
    private func restoreInFlight(_ run: JSON, runId: String, hasOutput: Bool) {
        if stoppedRuns.contains(runId) {
            requestAbort(sessionKey: sessionKey, runId: runId, runs: [runId])
            return
        }
        guard !finalizedRuns.contains(runId) else { return }
        let text = run["text"]?.string ?? ""
        activeRunId = runId
        if progress.startedAt == nil { progress.startedAt = Date() }
        upsertAssistant(runId: runId) { $0.text = text }
        activity = text.isEmpty ? .thinking(phase: progress.headline) : .streaming
        if hasOutput { noteOutput(runId) } else { watchStartup(runId) }
    }

    /// Whether history shows the in-flight run doing anything yet: text, a plan, or rows after its message.
    nonisolated static func hasOutput(_ result: JSON, sent: ChatItem?) -> Bool {
        if result["inFlightRun"]?["text"]?.text != nil { return true }
        if result["inFlightRun"]?["plan"]?.isNull == false { return true }
        let rows = result["messages"]?.array ?? []
        guard let last = rows.lastIndex(where: { $0["role"]?.string == "user" }), last < rows.count - 1 else { return false }
        guard let sent else { return true }
        // The run's own message may not be in the transcript yet; then those rows are older.
        return historyItems(from: ["messages": .array([rows[last]])], page: 0).first?.text == sent.text
    }

    // MARK: Sending

    /// Sends a message. With `shareScreen`, a screenshot of the user's screen (plus its OCR text)
    /// goes along so the agent can answer questions about what's on screen.
    func send(_ raw: String, shareScreen: Bool = false) {
        let text = raw.trimmed
        guard !text.isEmpty else { return }
        guard gateway.state.isConnected else {
            showToast("Not connected — message not sent")
            return
        }
        let isCommand = text.hasPrefix("/")
        let capture = isCommand ? nil : (shareScreen ? captureScreen : nil)
        let outgoing = OutgoingMessage(
            itemId: UUID().uuidString, idempotencyKey: UUID().uuidString.lowercased(), sessionKey: sessionKey)
        var item = ChatItem(id: outgoing.itemId, role: .user, text: text, runId: outgoing.idempotencyKey)
        if capture != nil { item.screen = ScreenShare(state: .capturing) }
        items.append(item)
        progress = RunProgress(startedAt: Date())
        activity = .thinking(phase: capture == nil ? nil : "Reading your screen")
        attention = nil

        // Behind another run, the wait starts when this message's turn comes.
        let isQueued = activeRunId != nil || ownRunId != nil
        lastStopped.removeAll()
        activeRunId = nil
        ownRunId = outgoing.idempotencyKey
        sentRuns.insert(outgoing.idempotencyKey)
        sending.append(outgoing)
        if !isQueued { watchStartup(outgoing.idempotencyKey) }

        let formatted = (settings.injectMarkdownInstruction && !isCommand)
            ? Self.markdownInstruction + "\n\n" + text
            : text
        outgoing.task = Task { await deliver(outgoing, message: formatted, capture: capture) }
    }

    private func deliver(
        _ outgoing: OutgoingMessage, message formatted: String,
        capture: ((_ maxBytes: Int?) async throws -> ScreenSnapshot)?
    ) async {
        var message = formatted
        var params: [String: JSON] = [
            "sessionKey": .string(outgoing.sessionKey),
            "idempotencyKey": .string(outgoing.idempotencyKey),
        ]
        if let capture {
            do {
                let snapshot = try await capture(gateway.maxImageBytes)
                guard outgoing.fate == .wanted else { return }
                message = ScreenContext.block(for: snapshot) + "\n\n" + formatted
                params["attachments"] = [Self.attachment(for: snapshot)]
                setScreen(outgoing.itemId, ScreenShare(state: .attached, app: snapshot.appDescription))
            } catch {
                guard outgoing.fate == .wanted else { return }
                Log.error("Screen capture for message failed: \(error.localizedDescription)")
                setScreen(outgoing.itemId, ScreenShare(state: .unavailable(Self.shortReason(error))))
            }
            if activity == .thinking(phase: "Reading your screen") { activity = .thinking(phase: nil) }
        }
        await abortRequest?.value
        guard outgoing.fate == .wanted else { return }
        params["message"] = .string(message)
        outgoing.isRequested = true
        do {
            let ack = try await gateway.request("chat.send", .object(params), timeout: 45)
            sendAccepted(outgoing, runId: ack["runId"]?.text ?? outgoing.idempotencyKey)
        } catch {
            sendFailed(outgoing, error)
        }
        releaseHeldEvents()
    }

    private func sendAccepted(_ outgoing: OutgoingMessage, runId: String) {
        sending.removeAll { $0 === outgoing }
        switch outgoing.fate {
        case .abandoned:
            return
        case .stopped:
            stoppedRuns.insert(runId)
            requestAbort(sessionKey: outgoing.sessionKey, runId: runId, runs: [runId])
            return
        case .wanted:
            break
        }
        let key = outgoing.idempotencyKey
        if let index = items.firstIndex(where: { $0.id == outgoing.itemId }) { items[index].runId = runId }
        if sentRuns.remove(key) != nil { sentRuns.insert(runId) }
        if startupWait?.runId == key { startupWait?.runId = runId }
        guard ownRunId == key else { return }
        ownRunId = runId
        activeRunId = runId
        // Its terminal event can arrive before this answer does.
        if finalizedRuns.contains(runId) { endRun(runId) }
    }

    private func sendFailed(_ outgoing: OutgoingMessage, _ error: Error) {
        sending.removeAll { $0 === outgoing }
        let key = outgoing.idempotencyKey
        switch outgoing.fate {
        case .abandoned:
            return
        case .stopped:
            // The gateway may have accepted it anyway; it uses the idempotency key as the run id.
            requestAbort(sessionKey: outgoing.sessionKey, runId: key, runs: [key])
            return
        case .wanted:
            break
        }
        let message = "Couldn't send: \(error.localizedDescription)"
        guard ownRunId == key else {
            // A newer message is running; don't disturb it.
            sentRuns.remove(key)
            showToast(message)
            return
        }
        endRun(key)
        appendError(message)
    }

    private func setScreen(_ itemId: String, _ screen: ScreenShare) {
        guard let index = items.firstIndex(where: { $0.id == itemId }) else { return }
        items[index].screen = screen
    }

    nonisolated static func attachment(for snapshot: ScreenSnapshot) -> JSON {
        [
            "type": "image",
            "mimeType": .string(snapshot.mimeType),
            "fileName": .string("screen.\(snapshot.format == "png" ? "png" : "jpg")"),
            "content": .string(snapshot.base64),
            "sizeBytes": .int(Int64(snapshot.imageData.count)),
            "width": .int(Int64(snapshot.width)),
            "height": .int(Int64(snapshot.height)),
        ]
    }

    private nonisolated static func shortReason(_ error: Error) -> String {
        switch error as? ScreenReadError {
        case .permissionDenied: return "Screen Recording is off"
        case .disabled: return "Visual intelligence is off"
        default: return "Couldn't capture the screen"
        }
    }

    // MARK: Stopping

    /// Ends everything going on in this session. The UI goes idle right away, whether or not the
    /// gateway can be reached.
    func abort() {
        stopEverything()
        showToast("Stopped")
    }

    private func startupTimedOut() {
        Log.error("Run \(startupWait?.runId ?? "-") produced nothing within the startup limit")
        let runId = startupWait?.runId
        stopEverything()
        appendError(Self.noResponseMessage, runId: runId)
        raiseAttention(.error, runId: runId)
    }

    private func stopEverything() {
        var runs = sentRuns.union([activeRunId, ownRunId].compactMap { $0 })
        runs.formUnion(items.filter(\.isStreaming).compactMap(\.runId))
        for outgoing in sending where outgoing.fate == .wanted {
            outgoing.fate = .stopped
            outgoing.task?.cancel()
            if let index = items.firstIndex(where: { $0.id == outgoing.itemId }), items[index].screen?.state == .capturing {
                items[index].screen = nil
            }
        }
        let unsent = Set(sending.filter { !$0.isRequested }.map(\.idempotencyKey))
        sending.removeAll { !$0.isRequested }
        lastStopped = runs
        for runId in runs {
            stoppedRuns.insert(runId)
            closeReply(runId: runId)
        }
        sentRuns.removeAll()
        goIdle()
        // Without a run id the gateway aborts all of the session's active and queued runs, so a
        // stale id can't turn this into a no-op.
        requestAbort(sessionKey: sessionKey, runId: nil, runs: runs.subtracting(unsent))
        denyApprovals(stopped: runs)
    }

    /// Sends `chat.abort`. If it can't get through, `runs` are aborted one by one after
    /// reconnecting: by id, so a run started since then is left alone.
    private func requestAbort(sessionKey: String, runId: String?, runs: Set<String>) {
        guard gateway.state.isConnected else {
            queueAborts(sessionKey: sessionKey, runs: runs)
            return
        }
        var params: [String: JSON] = ["sessionKey": .string(sessionKey)]
        if let runId { params["runId"] = .string(runId) }
        let request = Task {
            do {
                _ = try await gateway.request("chat.abort", .object(params), timeout: 5)
            } catch {
                Log.error("chat.abort failed: \(error.localizedDescription)")
                queueAborts(sessionKey: sessionKey, runs: runs)
            }
        }
        if runId == nil { abortRequest = request }
    }

    private func queueAborts(sessionKey: String, runs: Set<String>) {
        for runId in runs where !pendingAborts.contains(where: { $0.runId == runId }) {
            pendingAborts.append((sessionKey, runId))
        }
    }

    private func retryPendingStops() {
        let aborts = pendingAborts
        pendingAborts.removeAll()
        for abort in aborts { requestAbort(sessionKey: abort.sessionKey, runId: abort.runId, runs: [abort.runId]) }
        let denials = pendingDenials
        pendingDenials.removeAll()
        denials.forEach(deny)
    }

    /// Clears this session's approval prompts. Prompts from other sessions stay.
    private func denyApprovals(stopped runs: Set<String>) {
        let mine = approvals.filter { approval in
            Self.matches(approval.sessionKey, sessionKey) || approval.runId.map(runs.contains) == true
        }
        guard !mine.isEmpty else { return }
        for approval in mine {
            removeApproval(approval.id)
            deny(approval)
        }
    }

    private func deny(_ approval: PendingApproval) {
        guard gateway.state.isConnected else {
            pendingDenials.append(approval)
            return
        }
        Task {
            do {
                _ = try await gateway.request(
                    approval.resolveMethod, ["id": .string(approval.id), "decision": "deny"], timeout: 15)
            } catch {
                // Usually the abort already withdrew it.
                Log.info("Denying approval \(approval.id) failed: \(error.localizedDescription)")
                if !gateway.state.isConnected { pendingDenials.append(approval) }
            }
        }
    }

    // MARK: Startup limit

    private var isAwaitingApproval: Bool { approvals.contains { Self.matches($0.sessionKey, sessionKey) } }

    /// Starts the countdown for a run that hasn't produced anything. Repeated calls don't extend it.
    private func watchStartup(_ runId: String) {
        guard startupWait == nil, !producedRuns.contains(runId), !finalizedRuns.contains(runId) else { return }
        startupWait = StartupWait(runId: runId, limit: startupLimit) { [weak self] in self?.startupTimedOut() }
        updateStartupWait()
    }

    /// The countdown stands still while the agent waits for the user.
    private func updateStartupWait() {
        if isAwaitingApproval { startupWait?.pause() } else { startupWait?.resume() }
    }

    private func cancelStartupWait() {
        startupWait?.cancel()
        startupWait = nil
    }

    private func noteOutput(_ runId: String) {
        producedRuns.insert(runId)
        if startupWait?.runId == runId || sentRuns.contains(runId) { cancelStartupWait() }
    }

    // MARK: Session settings

    func refreshSessionSettings() {
        Task {
            guard let result = try? await gateway.request("sessions.describe", ["key": .string(sessionKey)], timeout: 15)
            else { return }
            sessionSettings.merge(row: result["session"] ?? result["row"] ?? result)
        }
    }

    func loadModels() {
        Task {
            guard let result = try? await gateway.request("models.list", .object([:]), timeout: 25) else { return }
            models = (result["models"]?.array ?? []).compactMap { row in
                guard let id = row["id"]?.text, let provider = row["provider"]?.text else { return nil }
                let ref = id.contains("/") ? id : "\(provider)/\(id)"
                return ModelOption(id: ref, name: row["name"]?.text ?? id, provider: provider)
            }
        }
    }

    func setModel(_ ref: String?) {
        patchSession(["model": JSON(ref)], success: ref.map { "Model → \(Self.shortModelName($0))" } ?? "Model reset to default")
    }

    func setThinking(_ level: String?) {
        patchSession(["thinkingLevel": JSON(level)], success: "Effort → \(level ?? "default")")
    }

    private func patchSession(_ fields: [String: JSON], success: String) {
        var params = fields
        params["key"] = .string(sessionKey)
        Task {
            do {
                let result = try await gateway.request("sessions.patch", .object(params), timeout: 25)
                sessionSettings.merge(row: result["entry"] ?? result["session"] ?? result)
                for (key, value) in fields {
                    if key == "model" {
                        sessionSettings.model = value.text
                        if value.text != nil { sessionSettings.modelProvider = nil }
                    }
                    if key == "thinkingLevel" { sessionSettings.thinkingLevel = value.text }
                }
                refreshSessionSettings()
                showToast(success)
            } catch {
                showToast("Couldn't update: \(error.localizedDescription)")
            }
        }
    }

    func compact() {
        guard activity == .idle else {
            showToast("Wait for the current reply to finish")
            return
        }
        guard requireAdmin(for: "Compact") else { return }
        activity = .compacting
        Task {
            do {
                _ = try await gateway.request("sessions.compact", ["key": .string(sessionKey)], timeout: 180)
                showToast("Context compacted")
                refreshSessionSettings()
            } catch {
                if Self.isMissingAdmin(error) { adminMissing("Compact") } else {
                    showToast("Compaction failed: \(error.localizedDescription)")
                }
            }
            if activity == .compacting { activity = .idle }
        }
    }

    // MARK: Sessions

    var currentSessionTitle: String {
        sessions.first { Self.matches($0.key, sessionKey) }?.title ?? SessionSummary.title(forKey: sessionKey)
    }

    func loadSessions() {
        guard gateway.state.isConnected else { return }
        Task {
            guard let result = try? await gateway.request(
                "sessions.list",
                // Only long-standing params, so older gateways accept the request too.
                ["limit": 25, "sortBy": "updatedAt"],
                timeout: 20)
            else { return }
            sessions = Array((result["sessions"]?.array ?? []).compactMap { row -> SessionSummary? in
                guard let key = row["key"]?.text, row["archived"]?.bool != true, !Self.isBackgroundSession(row) else {
                    return nil
                }
                let updated = row["updatedAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }
                return SessionSummary(key: key, title: SessionSummary.title(for: row), updatedAt: updated)
            }.prefix(15))
        }
    }

    /// Sub-agent, cron, and other spawned sessions aren't conversations to pick from.
    nonisolated static func isBackgroundSession(_ row: JSON) -> Bool {
        let key = (row["key"]?.string ?? "").lowercased()
        if key.contains(":subagent:") || key.contains(":cron:") || key.hasPrefix("cron:") { return true }
        return row["spawnedBy"]?.text != nil || row["parentSessionKey"]?.text != nil
    }

    /// Starts a brand-new session (no admin needed) and switches to it.
    func createSession() {
        guard gateway.state.isConnected else {
            showToast("Not connected")
            return
        }
        Task {
            do {
                let result = try await gateway.request(
                    "sessions.create", ["idempotencyKey": .string(UUID().uuidString.lowercased())], timeout: 30)
                guard let key = result["key"]?.text ?? result["entry"]?["key"]?.text else {
                    showToast("The gateway didn't return a session")
                    return
                }
                onSwitchSession?(key)
                showToast("Started a new session")
                loadSessions()
            } catch {
                showToast("Couldn't start a session: \(error.localizedDescription)")
            }
        }
    }

    func switchSession(to key: String) {
        guard !Self.matches(key, sessionKey) else { return }
        onSwitchSession?(key)
    }

    /// Clears the current session in place (requires admin).
    func resetSession() {
        guard requireAdmin(for: "Reset session") else { return }
        Task {
            do {
                _ = try await gateway.request("sessions.reset", ["key": .string(sessionKey)], timeout: 30)
                items.removeAll()
                showToast("Session cleared")
                refreshSessionSettings()
            } catch {
                if Self.isMissingAdmin(error) { adminMissing("Reset session") } else {
                    showToast("Reset failed: \(error.localizedDescription)")
                }
            }
        }
    }

    /// OpenClaw only lets admin devices reset or compact a session.
    private func requireAdmin(for action: String) -> Bool {
        guard gateway.state.isConnected, !gateway.hasAdmin else { return true }
        adminMissing(action)
        return false
    }

    private func adminMissing(_ action: String) {
        if case .pending = gateway.adminAccess {
            showToast("\(action) needs admin access — approve it on your gateway")
        } else {
            showToast("\(action) needs admin access — see Settings › Gateway")
        }
        onNeedsAdmin?()
    }

    nonisolated static func isMissingAdmin(_ error: Error) -> Bool {
        guard let error = error as? GatewayError else { return false }
        if error.details?["missingScope"]?.string == GatewayClient.adminScope { return true }
        return error.code == "FORBIDDEN" && error.message.contains("operator.admin")
            || error.message.localizedCaseInsensitiveContains("missing scope: operator.admin")
    }

    func resolveApproval(_ approval: PendingApproval, decision: String) {
        removeApproval(approval.id)
        Task {
            do {
                _ = try await gateway.request(
                    approval.resolveMethod, ["id": .string(approval.id), "decision": .string(decision)], timeout: 15)
            } catch {
                showToast("Approval failed: \(error.localizedDescription)")
            }
        }
    }

    private func removeApproval(_ id: String) {
        approvals.removeAll { $0.id == id }
        if approvals.isEmpty, attention == .needsInput { attention = nil }
        updateStartupWait()
    }

    // MARK: Usage

    func refreshUsage() {
        guard gateway.state.isConnected else { return }
        Task {
            guard let result = try? await gateway.request("usage.status", .object([:]), timeout: 30) else { return }
            if result["refreshing"]?.bool == true, (result["providers"]?.array ?? []).isEmpty {
                // Cold cache: the gateway is fetching in the background. Poll briefly.
                guard usageRetries < 6 else { return }
                usageRetries += 1
                try? await Task.sleep(for: .seconds(2.5))
                refreshUsage()
                return
            }
            usageRetries = 0
            usage = Self.parseUsage(result)
        }
    }

    /// Loads API costs after each delay (in seconds). Adding them up can take the gateway a while
    /// the first time, so an unfinished answer is asked for again.
    func refreshSpend(after delays: [Double] = [0]) {
        spendTask?.cancel()
        spendTask = Task {
            for delay in delays {
                try? await Task.sleep(for: .seconds(delay))
                for attempt in 0..<8 {
                    guard !Task.isCancelled, settings.showUsage, gateway.state.isConnected else { return }
                    spendCheckedAt = Date()
                    guard let result = try? await gateway.request("sessions.usage", APISpend.requestParams(), timeout: 60),
                          !Task.isCancelled
                    else { break }
                    let auth = try? await gateway.request("models.authStatus", .object([:]), timeout: 20)
                    guard !Task.isCancelled else { return }
                    let isCounting = ["refreshing", "partial"].contains(result["cacheStatus"]?["status"]?.string)
                    if !isCounting || attempt == 7 {
                        // Without billing details, trust what's shown over a guess.
                        if auth?["providers"]?.array?.isEmpty == false || spend == nil {
                            spend = APISpend.parse(usage: result, auth: auth, hasCodexLogin: usage?.windows.isEmpty == false)
                        }
                        break
                    }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    /// Other devices and channels spend too, so look again now and then.
    private func refreshSpendIfOld() {
        if Date().timeIntervalSince(spendCheckedAt) > 300 { refreshSpend() }
    }

    /// The header shows money while the session's model is billed by API key, and otherwise the
    /// Codex limits if there are any.
    var showsSpend: Bool {
        guard let spend else { return false }
        let provider = sessionSettings.modelRef?.split(separator: "/").first.map { $0.lowercased() }
        if let provider, spend.providers.contains(provider) { return true }
        return usage?.windows.isEmpty ?? true
    }

    nonisolated static func parseUsage(_ result: JSON) -> UsageInfo? {
        let providers = result["providers"]?.array ?? []
        func isCodex(_ p: JSON) -> Bool {
            let id = (p["provider"]?.string ?? "").lowercased()
            let name = (p["displayName"]?.string ?? "").lowercased()
            return id.contains("codex") || id == "openai" || name.contains("codex") || name.contains("chatgpt")
        }
        guard let provider = providers.first(where: { isCodex($0) && !($0["windows"]?.array ?? []).isEmpty })
            ?? providers.first(where: isCodex)
        else { return nil }
        let windows: [UsageWindowInfo] = (provider["windows"]?.array ?? []).compactMap { w in
            guard let label = w["label"]?.text, let used = w["usedPercent"]?.double else { return nil }
            let reset = w["resetAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }
            return UsageWindowInfo(label: label, usedPercent: used.clamped(to: 0...100), resetAt: reset)
        }
        return UsageInfo(
            providerName: provider["displayName"]?.text ?? "Codex",
            plan: provider["plan"]?.text,
            windows: windows,
            error: provider["error"]?.text)
    }

    // MARK: Events

    private func handleEvent(_ name: String, _ payload: JSON) {
        switch name {
        case "chat":
            handleChat(payload)
        case "agent":
            handleAgent(payload)
        case "session.message":
            // A message was committed to the transcript; generated images arrive this way.
            let key = payload["sessionKey"]?.string ?? payload["key"]?.string ?? payload["session"]?["key"]?.string
            guard Self.matches(key, sessionKey), let message = payload["message"],
                  message["role"]?.string == "assistant",
                  message["__openclaw"]?["runId"]?.string.map(stoppedRuns.contains) != true
            else { return }
            attachImages(from: message)
        case "exec.approval.requested", "plugin.approval.requested":
            handleApprovalRequested(payload, isPlugin: name.hasPrefix("plugin."))
        case "exec.approval.resolved", "plugin.approval.resolved":
            if let id = payload["id"]?.string ?? payload["approvalId"]?.string {
                removeApproval(id)
            }
        case "sessions.changed":
            if let row = payload["session"], Self.matches(row["key"]?.string, sessionKey) {
                sessionSettings.merge(row: row)
            }
            sessionsReload?.cancel()
            sessionsReload = Task {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                loadSessions()
            }
        default:
            break
        }
    }

    /// While a stopped message's run id is unknown, an unfamiliar run might be that one. Its events
    /// wait until the gateway answers, then are dropped or handled.
    private func holdIfUnknown(_ name: String, _ payload: JSON, runId: String) -> Bool {
        guard sending.contains(where: { $0.fate == .stopped && Self.matches($0.sessionKey, sessionKey) }),
              runId != activeRunId, !sentRuns.contains(runId), !finalizedRuns.contains(runId),
              !items.contains(where: { $0.runId == runId })
        else { return false }
        heldEvents.append((name, payload))
        return true
    }

    private func releaseHeldEvents() {
        let held = heldEvents
        heldEvents.removeAll()
        for event in held { handleEvent(event.name, event.payload) }
    }

    nonisolated static func matches(_ incoming: String?, _ current: String) -> Bool {
        guard let incoming = incoming?.lowercased() else { return false }
        let current = current.lowercased()
        if incoming == current { return true }
        // "main" is the alias for the default agent's main session ("agent:<id>:main").
        let parts = incoming.split(separator: ":")
        if parts.count >= 3, parts[0] == "agent", parts.dropFirst(2).joined(separator: ":") == current { return true }
        let cparts = current.split(separator: ":")
        if cparts.count >= 3, cparts[0] == "agent", cparts.dropFirst(2).joined(separator: ":") == incoming { return true }
        return false
    }

    private func handleChat(_ p: JSON) {
        guard Self.matches(p["sessionKey"]?.string, sessionKey) else { return }
        guard let runId = p["runId"]?.text, !stoppedRuns.contains(runId), !holdIfUnknown("chat", p, runId: runId) else { return }
        switch p["state"]?.string {
        case "status":
            // Another run in the session doesn't take over from the message waiting for a reply.
            guard !finalizedRuns.contains(runId), ownRunId == nil || sentRuns.contains(runId) else { return }
            let switched = activeRunId != runId
            activeRunId = runId
            if progress.startedAt == nil { progress.startedAt = Date() }
            progress.phase = Self.phaseText(p["phase"]?.string, retry: p["retry"])
            if switched || activity != .streaming {
                activity = .thinking(phase: progress.headline)
            }
            if p["phase"]?.string != "waiting_for_state" { watchStartup(runId) }
        case "delta":
            guard !finalizedRuns.contains(runId) else { return }
            activeRunId = runId
            let delta = p["deltaText"]?.string ?? ""
            let snapshot = p["message"].flatMap(MessageText.extract)
            let snapshotImages = p["message"].map(MessageText.images) ?? []
            let replace = p["replace"]?.bool == true
            upsertAssistant(runId: runId) { item in
                // A supplied snapshot already includes deltaText; never append it twice.
                if let snapshot { item.text = snapshot }
                else if replace { item.text = delta }
                else { item.text += delta }
                if !snapshotImages.isEmpty { item.images = Self.uniqueImages(item.images + snapshotImages) }
            }
            if delta.nonEmpty != nil || snapshot?.nonEmpty != nil || !snapshotImages.isEmpty { noteOutput(runId) }
            if isUserLooking() { markSeen(runId: runId) }
            let wasStreaming = activity == .streaming
            activity = .streaming
            if !wasStreaming { onAssistantOutput?() }
        case "final":
            let alreadyFinal = finalizedRuns.contains(runId)
            finalizedRuns.insert(runId)
            let hadItem = items.contains { $0.role == .assistant && $0.runId == runId }
            let finalText = p["message"].flatMap { $0["openclawDisplayContent"].flatMap(MessageText.extract) ?? MessageText.extract($0) }
            let finalImages = p["message"].map { MessageText.images($0["openclawDisplayContent"] ?? .null) + MessageText.images($0) } ?? []
            // A second commit of the latest reply under another run id (e.g. a mirrored
            // transcript write) is not a new message: don't duplicate it or glow.
            if !hadItem, finalImages.isEmpty, let finalText,
               let latest = items.last(where: { $0.role == .assistant }), latest.text.trimmed == finalText.trimmed {
                Log.info("Ignoring duplicate final for run \(runId)")
                endRun(runId)
                return
            }
            upsertAssistant(runId: runId) { item in
                if let finalText { item.text = finalText }
                if !finalImages.isEmpty { item.images = Self.uniqueImages(finalImages) }
                item.isStreaming = false
            }
            removeEmptyAssistant(runId: runId)
            endRun(runId)
            let visible = items.contains { $0.role == .assistant && $0.runId == runId }
            if visible, !alreadyFinal {
                onAssistantOutput?()
                if isUserLooking() {
                    markSeen(runId: runId)
                } else if hasUnseenContent(runId: runId) {
                    raiseAttention(.reply, runId: runId)
                } else {
                    Log.info("Final for run \(runId) adds nothing unseen; no glow")
                }
            } else {
                Log.info("No glow for run \(runId): \(alreadyFinal ? "repeat final" : "silent run")")
            }
            reconcileAttachments()
            refreshUsage()
            // Again a little later: the gateway caches these totals for up to 30 seconds.
            refreshSpend(after: [2, 35])
            refreshSessionSettings()
        case "aborted":
            finalizedRuns.insert(runId)
            closeReply(runId: runId)
            if endRun(runId) { showToast("Stopped") }
        case "error":
            closeReply(runId: runId)
            endRun(runId)
            guard !finalizedRuns.contains(runId) else { return }
            finalizedRuns.insert(runId)
            appendError(p["errorMessage"]?.text ?? "The agent hit an error.")
            raiseAttention(.error, runId: runId)
        default:
            break
        }
    }

    /// A run is over. Clears the UI if it's the one on screen; an unrelated run leaves the message
    /// being waited on alone. Returns true if the UI went from busy to idle.
    @discardableResult
    private func endRun(_ runId: String) -> Bool {
        let wasSent = sentRuns.remove(runId) != nil
        let wasActive = activeRunId == runId
        if startupWait?.runId == runId { cancelStartupWait() }
        if ownRunId == runId {
            ownRunId = nil
            // An earlier message can still be replying; anything else was only passing through.
            if !wasActive, let activeRunId, sentRuns.contains(activeRunId) { return false }
            return goIdle()
        }
        guard let ownRunId else {
            return wasActive || activeRunId == nil ? goIdle() : false
        }
        let isUnanswered = sending.contains { $0.idempotencyKey == ownRunId }
        if wasActive {
            // The newest message is still ahead: keep waiting for it. If it was queued behind this
            // run, its own events bring the UI back.
            if wasSent, !isUnanswered { return goIdle() }
            activeRunId = isUnanswered ? nil : ownRunId
            activity = .thinking(phase: progress.headline)
        }
        watchStartup(ownRunId)
        return false
    }

    @discardableResult
    private func goIdle() -> Bool {
        let wasBusy = activity.isBusy && activity != .compacting
        activeRunId = nil
        ownRunId = nil
        cancelStartupWait()
        progress = RunProgress()
        // Compaction isn't a run; it reports its own end.
        if activity != .compacting { activity = .idle }
        return wasBusy
    }

    /// Ends a reply's bubble, keeping whatever text it has.
    private func closeReply(runId: String) {
        for index in items.indices where items[index].role == .assistant && items[index].runId == runId {
            items[index].isStreaming = false
        }
        removeEmptyAssistant(runId: runId)
    }

    // MARK: Live progress

    /// `agent` events: tool calls, activity items, commentary, plans, and lifecycle.
    private func handleAgent(_ p: JSON) {
        if let key = p["sessionKey"]?.string {
            guard Self.matches(key, sessionKey) else { return }
        } else {
            // Unscoped events: only follow the run this session is showing.
            guard let runId = p["runId"]?.string, runId == activeRunId || runId == ownRunId else { return }
        }
        guard let runId = p["runId"]?.text, !stoppedRuns.contains(runId), !holdIfUnknown("agent", p, runId: runId) else { return }
        let data = p["data"] ?? .null
        let phase = data["phase"]?.string

        switch p["stream"]?.string {
        case "lifecycle":
            if phase == "start" {
                guard !finalizedRuns.contains(runId), ownRunId == nil || sentRuns.contains(runId) else { return }
                if activeRunId != runId, runId != ownRunId || !progress.isEmpty { progress = RunProgress(startedAt: Date()) }
                activeRunId = runId
                if activity == .idle { activity = .thinking(phase: nil) }
                watchStartup(runId)
            } else if phase == "end" || phase == "error" {
                progress.finishAll()
            }
            return
        case let stream? where stream != "error":
            guard !finalizedRuns.contains(runId) else { return }
            // Any other stream (tools, plan, reasoning, compaction) means the run is alive.
            if data["kind"]?.string != "preamble" || data["progressText"]?.text != nil { noteOutput(runId) }
        default:
            return
        }

        switch p["stream"]?.string {
        case "item":
            if data["kind"]?.string == "preamble" {
                if let text = data["progressText"]?.text {
                    progress.note = Self.lastSentences(text)
                }
            } else {
                guard data["suppressChannelProgress"]?.bool != true, data["hideFromChannelProgress"]?.bool != true,
                      let id = data["toolCallId"]?.text ?? data["itemId"]?.text
                else { return }
                let status = data["status"]?.string?.lowercased()
                let title = data["title"]?.text
                    ?? data["name"]?.text.map { ToolTitles.title(name: $0, args: data["args"]) }
                progress.upsert(id: id, title: title, active: phase != "end",
                                error: status == "error" || status == "failed")
            }
        case "tool":
            guard let id = data["toolCallId"]?.text, let name = data["name"]?.text else { return }
            switch phase {
            case "start":
                // Activity items usually carry a nicer title; only fill in when absent.
                let exists = progress.steps.contains { $0.id == id }
                progress.upsert(id: id, title: exists ? nil : ToolTitles.title(name: name, args: data["args"]), active: true)
            case "result", "end":
                progress.upsert(id: id, title: nil, active: false, error: data["isError"]?.bool == true)
            default:
                break
            }
        case "plan":
            guard phase == "update" || phase == nil else { return }
            progress.plan = (data["steps"]?.array ?? []).compactMap { step in
                guard let text = step["step"]?.text ?? step["text"]?.text ?? step["title"]?.text else { return nil }
                return RunProgress.PlanItem(text: text, status: step["status"]?.string ?? "pending")
            }
        default:
            return
        }
        if progress.startedAt == nil { progress.startedAt = Date() }
        if case .thinking = activity { activity = .thinking(phase: progress.headline) }
    }

    /// Keeps commentary short enough for a single line or two.
    nonisolated static func lastSentences(_ text: String, limit: Int = 160) -> String {
        let trimmed = text.trimmed
        guard trimmed.count > limit else { return trimmed }
        return "…" + String(trimmed.suffix(limit - 1)).trimmed
    }

    private func upsertAssistant(runId: String, _ update: (inout ChatItem) -> Void) {
        if let index = items.lastIndex(where: { $0.role == .assistant && $0.runId == runId }) {
            update(&items[index])
        } else {
            var item = ChatItem(id: "run-\(runId)", role: .assistant, text: "", runId: runId, isStreaming: true)
            update(&item)
            items.append(item)
        }
    }

    private func removeEmptyAssistant(runId: String) {
        items.removeAll { $0.role == .assistant && $0.runId == runId && $0.text.trimmed.isEmpty && $0.images.isEmpty }
    }

    nonisolated static func uniqueImages(_ images: [ImageAttachment]) -> [ImageAttachment] {
        var seen = Set<String>()
        return images.filter { seen.insert($0.id).inserted }
    }

    // MARK: Images

    /// Starts loading an attachment's pixels if needed; views observe `images`.
    func loadImage(_ attachment: ImageAttachment) {
        guard images[attachment.id] == nil, !imageLoads.contains(attachment.id) else { return }
        if let inline = attachment.inlineBase64, let data = Data(base64Encoded: inline), let image = NSImage(data: data) {
            images[attachment.id] = image
            return
        }
        guard let artifactId = attachment.artifactId, gateway.state.isConnected else { return }
        imageLoads.insert(attachment.id)
        Task {
            defer { imageLoads.remove(attachment.id) }
            // Managed images return a short-lived ticket URL; if it expires mid-fetch, ask once more.
            for attempt in 0..<2 {
                do {
                    let result = try await gateway.request(
                        "artifacts.download",
                        ["sessionKey": .string(sessionKey), "artifactId": .string(artifactId)],
                        timeout: 30)
                    if let base64 = result["data"]?.string, let data = Data(base64Encoded: base64),
                       let image = NSImage(data: data) {
                        images[attachment.id] = image
                        return
                    }
                    guard let path = result["url"]?.text, let url = gateway.httpURL(forPath: path) else {
                        Log.error("artifacts.download returned no bytes or URL for \(artifactId)")
                        return
                    }
                    if let image = try await Self.fetchImage(url) {
                        images[attachment.id] = image
                        return
                    }
                } catch {
                    Log.error("Image load failed (attempt \(attempt + 1)): \(error.localizedDescription)")
                }
            }
        }
    }

    /// Downloads a gateway media URL. The ticket in the URL is scoped to this one image.
    nonisolated static func fetchImage(_ url: URL) async throws -> NSImage? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 45
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        guard http.statusCode == 200 else {
            throw GatewayError(code: "HTTP_\(http.statusCode)", message: "Image download returned HTTP \(http.statusCode)")
        }
        // OpenClaw's client guidance caps source images at 12 MiB.
        guard data.count <= 12 * 1024 * 1024 else {
            throw GatewayError(code: "TOO_LARGE", message: "Image is larger than 12 MB")
        }
        return NSImage(data: data)
    }

    /// Live terminal events can omit attachments: the image is committed to the transcript
    /// separately, sometimes after the run ends. Check the transcript a few times.
    func reconcileAttachments() {
        reconcileTask?.cancel()
        reconcileTask = Task {
            for delay in [0.6, 2.0, 4.0, 8.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                guard let result = try? await gateway.request(
                    "chat.history", ["sessionKey": .string(sessionKey), "limit": 8], timeout: 20)
                else { continue }
                var attachedAny = false
                for message in result["messages"]?.array ?? [] where message["role"]?.string == "assistant" {
                    if attachImages(from: message) { attachedAny = true }
                }
                // Once the latest reply has its images, stop polling.
                if attachedAny || items.last(where: { $0.role == .assistant })?.images.isEmpty == false { return }
            }
        }
    }

    /// Attaches a committed assistant message's images to the reply it belongs to.
    /// Returns true if it added images that weren't shown yet.
    @discardableResult
    func attachImages(from message: JSON) -> Bool {
        let found = MessageText.images(message)
        guard !found.isEmpty else { return false }
        // Already showing all of them?
        let shown = Set(items.flatMap(\.images).map(\.id))
        guard !found.allSatisfy({ shown.contains($0.id) }) else { return false }

        let runId = message["__openclaw"]?["runId"]?.string
        let text = MessageText.extract(message)?.trimmed ?? ""
        // 1) same run, 2) the live reply that contains this caption, 3) the latest reply.
        let index = items.lastIndex(where: { $0.role == .assistant && runId != nil && $0.runId == runId })
            ?? items.lastIndex(where: { $0.role == .assistant && !text.isEmpty && $0.text.trimmed.contains(text) })
            ?? (items.last?.role == .assistant ? items.indices.last : nil)
        if let index {
            items[index].images = Self.uniqueImages(items[index].images + found)
        } else {
            items.append(ChatItem(id: message["__openclaw"]?["id"]?.string ?? UUID().uuidString,
                                  role: .assistant, text: text, runId: runId, images: found))
        }
        Log.info("Attached \(found.count) image(s) from the transcript")
        return true
    }

    private func handleApprovalRequested(_ p: JSON, isPlugin: Bool) {
        guard let id = p["id"]?.text ?? p["approvalId"]?.text else { return }
        let request = p["request"] ?? p
        let command = request["command"]?.text
            ?? request["commandText"]?.text
            ?? request["argv"]?.array?.compactMap(\.string).joined(separator: " ")
        let title = command ?? p["title"]?.text ?? request["title"]?.text ?? "The agent needs your approval"
        let detail = request["cwd"]?.text.map { "in \($0)" } ?? request["description"]?.text ?? p["description"]?.text
        let decisions = (p["allowedDecisions"]?.array ?? request["allowedDecisions"]?.array)?.compactMap(\.string)
        let expires = (p["expiresAtMs"]?.double ?? request["expiresAtMs"]?.double).map { Date(timeIntervalSince1970: $0 / 1000) }
        let approval = PendingApproval(
            id: id, title: title, detail: detail,
            decisions: decisions?.isEmpty == false ? decisions! : ["allow-once", "allow-always", "deny"],
            expiresAt: expires,
            sessionKey: request["sessionKey"]?.text ?? p["sessionKey"]?.text,
            runId: request["runId"]?.text ?? p["runId"]?.text,
            isPlugin: isPlugin)
        if let runId = approval.runId, stoppedRuns.contains(runId) {
            deny(approval)
            return
        }
        approvals.removeAll { $0.id == id }
        approvals.append(approval)
        updateStartupWait()
        raiseAttention(.needsInput)
    }

    private func raiseAttention(_ reason: AttentionReason, runId: String? = nil) {
        guard settings.glowOnReply || reason == .needsInput else { return }
        if isUserLooking(), reason != .needsInput { return }
        Log.info("Attention raised: \(reason) run=\(runId ?? "-")")
        attention = reason
        onAttention?(reason)
    }

    private func appendError(_ message: String, runId: String? = nil) {
        items.append(ChatItem(id: UUID().uuidString, role: .error, text: message, runId: runId))
    }

    func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    nonisolated static func phaseText(_ phase: String?, retry: JSON?) -> String? {
        if retry != nil { return "Rate limited — retrying" }
        switch phase {
        case "waiting_for_state": return "Waiting"
        case "preparing_workspace": return "Preparing workspace"
        case "naming_worktree", "creating_worktree": return "Creating worktree"
        case "running_setup": return "Running setup"
        case "provisioning_environment": return "Provisioning"
        case "preparing_context": return "Gathering context"
        case "memory_flushing": return "Saving memory"
        case "starting_model": return "Waking the model"
        default: return nil
        }
    }

    /// The model's name without its provider, short enough to sit beside the notch:
    /// "claude-sonnet-5-6" → "sonnet-5-6", "gpt-6.2-sol" → "sol-6-2". Other models keep their id.
    nonisolated static func shortModelName(_ ref: String) -> String {
        let id = ref.split(separator: "/").last.map(String.init) ?? ref
        if let match = id.wholeMatch(of: #/(?i:claude)-(.+?)(?:-\d{8})?/#) { return String(match.1) }
        if let match = id.wholeMatch(of: #/(?i:gpt)-(\d+(?:\.\d+)*)(?:-(.+))?/#) {
            let version = match.1.replacing(".", with: "-")
            return "\(match.2 ?? "gpt")-\(version)"
        }
        return id
    }
}

/// Extracts display text from gateway message objects (string or content blocks).
enum MessageText {
    static func extract(_ message: JSON) -> String? {
        if let s = message.string { return s }
        if let content = message["content"] {
            if let s = content.string { return s }
            if let blocks = content.array {
                let parts = blocks.compactMap { block -> String? in
                    if let s = block.string { return s }
                    let type = block["type"]?.string ?? "text"
                    guard type == "text" || type == "output_text" || type == "markdown" else { return nil }
                    return block["text"]?.string
                }
                return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
            }
        }
        if let blocks = message.array {
            return extract(["content": .array(blocks)])
        }
        return message["text"]?.string
    }

    /// Image content blocks (`type: "image"`) with an artifact id or inline base64 data.
    static func images(_ message: JSON) -> [ImageAttachment] {
        let blocks = message["content"]?.array ?? message.array ?? []
        return blocks.compactMap { block in
            guard block["type"]?.string == "image" || block["type"]?.string == "output_image" else { return nil }
            let artifactId = block["artifactId"]?.text
            let inline = block["data"]?.text ?? block["source"]?["data"]?.text ?? block["image_url"]?.text.flatMap(dataURLPayload)
            guard artifactId != nil || inline != nil else { return nil }
            return ImageAttachment(
                id: artifactId ?? String(inline!.suffix(48)),
                artifactId: artifactId,
                inlineBase64: inline,
                mimeType: block["mimeType"]?.text ?? block["source"]?["media_type"]?.text,
                alt: block["alt"]?.text ?? block["title"]?.text,
                width: block["width"]?.double,
                height: block["height"]?.double)
        }
    }

    private static func dataURLPayload(_ url: String) -> String? {
        guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else { return nil }
        return String(url[url.index(after: comma)...])
    }

    static func stripInstruction(_ text: String) -> String {
        guard let end = text.range(of: "</notchclaw-format>") else { return text }
        guard text.hasPrefix("<notchclaw-format>") else { return text }
        return String(text[end.upperBound...]).trimmed
    }
}
