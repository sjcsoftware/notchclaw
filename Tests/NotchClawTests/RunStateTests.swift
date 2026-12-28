import Foundation
import Testing
@testable import NotchClaw

/// Stands in for the gateway: records requests and answers when the test says so.
@MainActor
private final class FakeGateway: AgentGateway {
    var state: ConnectionState = .connected
    var hasAdmin = true
    var adminAccess: GatewayClient.AdminAccess = .granted
    var maxImageBytes: Int?
    var onEvent: ((String, JSON) -> Void)?
    var onConnected: (() -> Void)?

    private(set) var calls: [(method: String, params: JSON)] = []
    /// Methods whose answers wait for `answer` or `fail`.
    var held: Set<String> = []
    var history: JSON = ["messages": []]
    private var waiting: [(method: String, continuation: CheckedContinuation<JSON, Error>)] = []

    func request(_ method: String, _ params: JSON, timeout: TimeInterval) async throws -> JSON {
        guard state.isConnected else { throw GatewayError.notConnected }
        calls.append((method, params))
        if held.contains(method) {
            return try await withCheckedThrowingContinuation { waiting.append((method, $0)) }
        }
        switch method {
        case "chat.send": return ["runId": params["idempotencyKey"] ?? .null]
        case "chat.history": return history
        default: return ["ok": true]
        }
    }

    func httpURL(forPath path: String) -> URL? { nil }

    func answer(_ method: String, _ result: JSON) {
        guard let index = waiting.firstIndex(where: { $0.method == method }) else { Issue.record("no \(method) waiting"); return }
        waiting.remove(at: index).continuation.resume(returning: result)
    }

    func disconnect() {
        state = .offline("Connection lost")
        let dropped = waiting
        waiting.removeAll()
        for item in dropped { item.continuation.resume(throwing: GatewayError(code: "DISCONNECTED", message: "Connection lost")) }
    }

    func reconnect() {
        state = .connected
        onConnected?()
    }

    func chat(_ runId: String, _ state: String, _ fields: [String: JSON] = [:]) {
        var payload = fields
        payload["runId"] = .string(runId)
        payload["sessionKey"] = "agent:main:main"
        payload["state"] = .string(state)
        onEvent?("chat", .object(payload))
    }

    func agent(_ runId: String, _ stream: String, _ data: JSON) {
        onEvent?("agent", ["runId": .string(runId), "sessionKey": "agent:main:main", "stream": .string(stream), "data": data])
    }

    func count(_ method: String) -> Int { calls.filter { $0.method == method }.count }
    func params(_ method: String) -> [JSON] { calls.filter { $0.method == method }.map(\.params) }
}

@MainActor
struct RunStateTests {
    private let gateway = FakeGateway()
    private let session: AgentSession

    init() throws {
        session = try Self.makeSession(gateway)
    }

    private static func makeSession(_ gateway: FakeGateway, limit: Duration = .seconds(120)) throws -> AgentSession {
        let defaults = try #require(UserDefaults(suiteName: "notchclaw-tests-\(UUID().uuidString)"))
        return AgentSession(gateway: gateway, settings: AppSettings(defaults: defaults), startupLimit: limit)
    }

    /// Lets the session's tasks run until `condition` holds.
    private func settle(_ what: String = "condition", _ condition: () -> Bool) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("timed out waiting for \(what)")
    }

    private func pause(_ milliseconds: Int = 40) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    /// Sends a message and waits for its run id.
    private func start(_ text: String, on session: AgentSession? = nil, _ gateway: FakeGateway? = nil) async -> String {
        let (session, gateway) = (session ?? self.session, gateway ?? self.gateway)
        let before = gateway.count("chat.send")
        session.send(text)
        await settle("chat.send") { gateway.count("chat.send") == before + 1 }
        await pause(15)
        return gateway.params("chat.send").last?["idempotencyKey"]?.string ?? ""
    }

    private var replies: [String] { session.items.filter { $0.role == .assistant }.map(\.text) }
    private var errors: [String] { session.items.filter { $0.role == .error }.map(\.text) }

    // MARK: Stop

    @Test func testStopWhileWakingTheModel() async {
        let run = await start("hi")
        gateway.chat(run, "status", ["phase": "starting_model"])
        #expect(session.activity == .thinking(phase: "Waking the model"))

        session.abort()
        #expect(session.activity == .idle)
        #expect(session.progress == RunProgress())
        #expect(session.toast == "Stopped")

        // Nothing it still sends brings it back.
        gateway.chat(run, "status", ["phase": "starting_model"])
        gateway.agent(run, "lifecycle", ["phase": "start"])
        gateway.agent(run, "tool", ["phase": "start", "name": "exec", "toolCallId": "t1"])
        gateway.chat(run, "delta", ["deltaText": "late"])
        gateway.chat(run, "aborted")
        gateway.chat(run, "final", ["message": ["content": "late"]])
        #expect(session.activity == .idle)
        #expect(session.progress == RunProgress())
        #expect(replies.isEmpty)

        await settle("abort") { gateway.count("chat.abort") == 1 }
        #expect(gateway.params("chat.abort").first?["runId"] == nil)  // Every run in the session.
    }

    @Test func testStopMidReplyKeepsPartialText() async {
        let run = await start("hi")
        gateway.chat(run, "delta", ["deltaText": "Half a"])
        session.abort()
        gateway.chat(run, "delta", ["deltaText": " reply"])
        #expect(replies == ["Half a"])
        #expect(session.items.last?.isStreaming == false)
        #expect(session.activity == .idle)
    }

    @Test func testStopWhileOfflineStaysStoppedAfterReconnecting() async {
        let run = await start("hi")
        gateway.chat(run, "delta", ["deltaText": "Half"])
        gateway.disconnect()
        session.abort()
        #expect(session.activity == .idle)
        #expect(gateway.count("chat.abort") == 0)

        // The gateway is still on it when we come back.
        gateway.history = ["messages": [["role": "user", "content": "hi"]], "inFlightRun": ["runId": .string(run), "text": "Half a reply"]]
        gateway.reconnect()
        await settle("history") { session.historyLoaded }
        await settle("abort") { gateway.count("chat.abort") >= 1 }
        #expect(gateway.params("chat.abort").allSatisfy { $0["runId"]?.string == run })
        #expect(session.activity == .idle)
        #expect(replies == ["Half"])
        #expect(session.items.filter { $0.role == .user }.count == 1)
    }

    @Test func testStoppedReplySurvivesNextToItsOwnCommentary() async {
        let run = await start("hi")
        gateway.chat(run, "delta", ["deltaText": "Half"])
        session.abort()
        gateway.history = ["messages": [
            ["role": "user", "content": "hi"],
            ["role": "assistant", "content": "Let me look.", "__openclaw": ["id": "c1", "runId": .string(run)]],
        ]]
        gateway.reconnect()
        await settle("history") { session.historyLoaded }
        #expect(replies == ["Let me look.", "Half"])
    }

    @Test func testFailedAbortIsRetriedForThatRunOnly() async {
        let run = await start("hi")
        gateway.held = ["chat.abort"]
        session.abort()
        await settle("abort") { gateway.count("chat.abort") == 1 }
        gateway.held = []
        gateway.disconnect()
        await pause()
        gateway.reconnect()
        await settle("retry") { gateway.count("chat.abort") == 2 }
        #expect(gateway.params("chat.abort").last?["runId"]?.string == run)
    }

    @Test func testStopDuringScreenCaptureNeverSends() async {
        var finishCapture: CheckedContinuation<Void, Never>?
        session.captureScreen = { _ in
            await withCheckedContinuation { finishCapture = $0 }
            throw ScreenReadError.disabled
        }
        session.send("what's this?", shareScreen: true)
        await settle("capture") { finishCapture != nil }
        #expect(session.activity == .thinking(phase: "Reading your screen"))
        session.abort()
        #expect(session.activity == .idle)
        #expect(session.items.first?.screen == nil)
        finishCapture?.resume()
        await pause()
        #expect(gateway.count("chat.send") == 0)
        #expect(errors.isEmpty)
        #expect(session.activity == .idle)
    }

    @Test func testStopBeforeTheRunIdIsKnownAbortsItOnceItIs() async {
        gateway.held = ["chat.send"]
        session.send("hi")
        await settle("chat.send") { gateway.count("chat.send") == 1 }
        session.abort()
        #expect(session.activity == .idle)

        // Events can beat the answer; the run isn't known to be the stopped one yet.
        gateway.chat("run-7", "status", ["phase": "starting_model"])
        gateway.chat("run-7", "delta", ["deltaText": "ghost"])
        #expect(session.activity == .idle)

        gateway.answer("chat.send", ["runId": "run-7"])
        await settle("targeted abort") { gateway.params("chat.abort").contains { $0["runId"]?.string == "run-7" } }
        gateway.chat("run-7", "delta", ["deltaText": "ghost"])
        #expect(session.activity == .idle)
        #expect(replies.isEmpty)
        #expect(errors.isEmpty)
    }

    @Test func testNewMessageRightAfterStop() async {
        gateway.held = ["chat.send"]
        session.send("first")
        await settle("first send") { gateway.count("chat.send") == 1 }
        session.abort()
        session.send("second")
        await settle("second send") { gateway.count("chat.send") == 2 }

        // The stopped message fails while the new one is running: no error, still thinking.
        gateway.answer("chat.send", ["runId": "run-1"])
        await pause()
        #expect(session.activity.isBusy)
        gateway.answer("chat.send", ["runId": "run-2"])
        await pause()
        gateway.chat("run-1", "delta", ["deltaText": "old"])
        gateway.chat("run-2", "delta", ["deltaText": "new"])
        #expect(replies == ["new"])
        gateway.chat("run-2", "final", ["message": ["content": "new reply"]])
        #expect(replies == ["new reply"])
        #expect(session.activity == .idle)
        #expect(errors.isEmpty)
    }

    @Test func testNewMessageWaitsForTheAbort() async {
        _ = await start("first")
        gateway.held = ["chat.abort"]
        session.abort()
        session.send("second")
        await pause()
        #expect(gateway.count("chat.send") == 1)
        gateway.answer("chat.abort", ["ok": true])
        await settle("second send") { gateway.count("chat.send") == 2 }
        #expect(session.activity.isBusy)
    }

    @Test func testStopDeniesOnlyThisSessionsApprovals() async {
        let run = await start("hi")
        func ask(_ id: String, _ key: String, event: String = "exec.approval.requested") {
            gateway.onEvent?(event, ["id": .string(id), "request": ["command": "ls", "title": "Do it", "sessionKey": .string(key), "runId": .string(run)]])
        }
        gateway.onEvent?("exec.approval.requested", ["id": "other", "request": ["command": "ls", "sessionKey": "agent:main:elsewhere"]])
        ask("mine", "agent:main:main")
        ask("plugin", "agent:main:main", event: "plugin.approval.requested")
        #expect(session.attention == .needsInput)

        session.abort()
        #expect(session.approvals.map(\.id) == ["other"])
        await settle("denials") { gateway.count("exec.approval.resolve") == 1 && gateway.count("plugin.approval.resolve") == 1 }
        #expect(gateway.params("exec.approval.resolve").first == ["id": "mine", "decision": "deny"])

        // A prompt from the stopped run that arrives late is denied without being shown.
        ask("late", "agent:main:main")
        #expect(session.approvals.map(\.id) == ["other"])

        gateway.onEvent?("exec.approval.resolved", ["id": "other"])
        #expect(session.attention == nil)
    }

    // MARK: Startup limit

    @Test func testRunThatNeverStartsEndsWithAnError() async throws {
        let gateway = FakeGateway()
        let session = try Self.makeSession(gateway, limit: .milliseconds(150))
        let run = await start("hi", on: session, gateway)
        // Repeated status events must not push the limit back.
        for _ in 0..<8 {
            gateway.chat(run, "status", ["phase": "starting_model"])
            await pause(30)
        }
        await settle("timeout") { session.activity == .idle }
        #expect(session.items.last?.role == .error)
        #expect(session.items.last?.text == AgentSession.noResponseMessage)
        #expect(session.toast == nil)
        await settle("abort") { gateway.count("chat.abort") == 1 }

        // And the user can go again.
        let next = await start("again", on: session, gateway)
        gateway.chat(next, "final", ["message": ["content": "hello"]])
        #expect(session.items.last?.text == "hello")
    }

    @Test func testStartupLimitFiresOfflineAndItsErrorSurvivesReconnecting() async throws {
        let gateway = FakeGateway()
        let session = try Self.makeSession(gateway, limit: .milliseconds(80))
        let run = await start("hi", on: session, gateway)
        gateway.disconnect()
        await settle("timeout") { session.activity == .idle }
        gateway.history = ["messages": [["role": "user", "content": "hi"]]]
        gateway.reconnect()
        await settle("history") { session.historyLoaded }
        #expect(session.items.map(\.text) == ["hi", AgentSession.noResponseMessage])
        await settle("abort") { gateway.params("chat.abort").contains { $0["runId"]?.string == run } }
    }

    @Test func testOutputTurnsTheLimitOff() async throws {
        let outputs: [(FakeGateway, String) -> Void] = [
            { $0.agent($1, "tool", ["phase": "start", "name": "exec", "toolCallId": "t1"]) },
            { $0.agent($1, "item", ["kind": "preamble", "progressText": "Let me look."]) },
            { $0.agent($1, "plan", ["phase": "update", "steps": [["step": "One", "status": "pending"]]]) },
            { $0.chat($1, "delta", ["deltaText": "Hi"]) },
        ]
        for output in outputs {
            let gateway = FakeGateway()
            let session = try Self.makeSession(gateway, limit: .milliseconds(80))
            let run = await start("hi", on: session, gateway)
            output(gateway, run)
            await pause(200)
            #expect(session.activity.isBusy)
            #expect(gateway.count("chat.abort") == 0)
        }
    }

    @Test func testLimitPausesWhileAnApprovalWaits() async throws {
        let gateway = FakeGateway()
        let session = try Self.makeSession(gateway, limit: .milliseconds(100))
        _ = await start("hi", on: session, gateway)
        gateway.onEvent?("exec.approval.requested", ["id": "a", "request": ["command": "ls", "sessionKey": "agent:main:main"]])
        await pause(250)
        #expect(session.activity.isBusy)
        gateway.onEvent?("exec.approval.resolved", ["id": "a"])
        await settle("timeout") { session.activity == .idle }
        #expect(session.items.last?.text == AgentSession.noResponseMessage)
    }

    @Test func testQueuedMessageDoesNotTimeOutTheReplyAheadOfIt() async throws {
        let gateway = FakeGateway()
        let session = try Self.makeSession(gateway, limit: .milliseconds(100))
        let first = await start("long job", on: session, gateway)
        gateway.agent(first, "tool", ["phase": "start", "name": "exec", "toolCallId": "t1"])
        let second = await start("and then", on: session, gateway)
        await pause(250)
        #expect(session.activity.isBusy)
        #expect(gateway.count("chat.abort") == 0)
        // Its own wait starts once the first reply is done.
        gateway.chat(first, "final", ["message": ["content": "done"]])
        gateway.chat(second, "status", ["phase": "starting_model"])
        await settle("timeout") { session.items.last?.text == AgentSession.noResponseMessage }
    }

    // MARK: Ended and unrelated runs

    @Test func testLateEventsDoNotRestartAFinishedRun() async {
        let run = await start("hi")
        gateway.chat(run, "final", ["message": ["content": "done"]])
        gateway.chat(run, "status", ["phase": "starting_model"])
        gateway.agent(run, "lifecycle", ["phase": "start"])
        gateway.chat(run, "delta", ["deltaText": "more"])
        #expect(session.activity == .idle)
        #expect(replies == ["done"])
        // A repeated final still updates the reply.
        gateway.chat(run, "final", ["message": ["content": "done!"]])
        #expect(replies == ["done!"])
    }

    @Test func testOnlyTheRunOnScreenClearsTheUI() async {
        let run = await start("hi")
        // A heartbeat elsewhere in the session comes and goes.
        gateway.chat("heartbeat", "status", ["phase": "starting_model"])
        gateway.agent("heartbeat", "lifecycle", ["phase": "start"])
        gateway.chat("heartbeat", "final", ["message": ["content": .array([])]])
        #expect(session.activity.isBusy)
        gateway.chat("mirror", "delta", ["deltaText": "x"])
        gateway.chat("mirror", "error", ["errorMessage": "x"])
        #expect(session.activity.isBusy)
        // One that took over the screen and never ended doesn't block the real one.
        gateway.chat("stuck", "delta", ["deltaText": "y"])
        gateway.chat(run, "error", ["errorMessage": "Model unreachable"])
        #expect(session.activity == .idle)
        #expect(errors.last == "Model unreachable")
    }

    @Test func testLateFinalDoesNotClearAMessageStillBeingSent() async {
        let first = await start("one")
        gateway.chat(first, "final", ["message": ["content": "1"]])
        gateway.held = ["chat.send"]
        session.send("two")
        gateway.chat(first, "final", ["message": ["content": "1"]])
        #expect(session.activity.isBusy)
    }

    // MARK: Reconnecting

    @Test func testRunThatFinishedWhileDisconnectedIsCleared() async {
        let run = await start("hi")
        gateway.chat(run, "delta", ["deltaText": "Half a"])
        gateway.disconnect()
        #expect(session.activity.isBusy)
        gateway.history = ["messages": [["role": "user", "content": "hi"], ["role": "assistant", "content": "Half a reply, finished"]]]
        gateway.reconnect()
        await settle("history") { session.historyLoaded }
        #expect(session.activity == .idle)
        #expect(session.progress == RunProgress())
        #expect(session.items.map(\.text) == ["hi", "Half a reply, finished"])
    }

    @Test func testRunStillGoingAfterReconnectContinues() async {
        let run = await start("hi")
        gateway.disconnect()
        gateway.history = ["messages": [["role": "user", "content": "hi"]], "inFlightRun": ["runId": .string(run), "text": "So far"]]
        gateway.reconnect()
        await settle("history") { session.historyLoaded }
        #expect(session.activity == .streaming)
        gateway.chat(run, "final", ["message": ["content": "So far, so good"]])
        #expect(session.items.map(\.text) == ["hi", "So far, so good"])
        #expect(session.activity == .idle)
    }

    @Test func testSlowHistoryDoesNotClearAMessageSentMeanwhile() async {
        gateway.held = ["chat.history"]
        gateway.reconnect()
        await settle("history request") { gateway.count("chat.history") == 1 }
        _ = await start("new question")
        gateway.answer("chat.history", ["messages": [["role": "user", "content": "old"], ["role": "assistant", "content": "reply"]]])
        await settle("history") { session.historyLoaded }
        #expect(session.activity.isBusy)
        #expect(session.items.map(\.text) == ["old", "reply", "new question"])
    }

    @Test func testSwitchingSessionsLeavesTheOldRunAlone() async {
        gateway.held = ["chat.send"]
        session.send("hi")
        await settle("chat.send") { gateway.count("chat.send") == 1 }
        session.sessionChanged()
        #expect(session.activity == .idle)
        #expect(session.progress == RunProgress())
        gateway.answer("chat.send", ["runId": "run-1"])
        await pause()
        #expect(session.activity == .idle)
        #expect(gateway.count("chat.abort") == 0)
        #expect(errors.isEmpty)
    }

    // MARK: Usage in the header

    @Test func testHeaderFollowsTheSessionsModel() {
        session.spend = APISpend(providers: ["anthropic"], entries: [])
        session.usage = UsageInfo(providerName: "Codex", windows: [UsageWindowInfo(label: "5h", usedPercent: 10)])
        session.sessionSettings.model = "claude-sonnet-5-5"
        session.sessionSettings.modelProvider = "anthropic"
        #expect(session.showsSpend)
        session.sessionSettings.model = "openai/gpt-5.1-codex"
        #expect(!session.showsSpend)
        session.usage = nil
        #expect(session.showsSpend)
        session.spend = nil
        #expect(!session.showsSpend)
    }

    @Test func testRecentRunsForgetsTheOldestFirst() {
        var runs = RecentRuns()
        for index in 0...500 { runs.insert("\(index)") }
        #expect(!runs.contains("0"))
        #expect(runs.contains("1"))
        #expect(runs.contains("500"))
    }
}
