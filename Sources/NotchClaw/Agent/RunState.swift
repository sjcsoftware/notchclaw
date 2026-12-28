import Foundation

/// The parts of the gateway connection a session needs (a stand-in replaces it in tests).
@MainActor
protocol AgentGateway: AnyObject {
    var state: ConnectionState { get }
    var hasAdmin: Bool { get }
    var adminAccess: GatewayClient.AdminAccess { get }
    var maxImageBytes: Int? { get }
    var onEvent: ((String, JSON) -> Void)? { get set }
    var onConnected: (() -> Void)? { get set }
    func request(_ method: String, _ params: JSON, timeout: TimeInterval) async throws -> JSON
    func httpURL(forPath path: String) -> URL?
}

extension GatewayClient: AgentGateway {}

/// Run ids seen recently; the oldest are forgotten first.
struct RecentRuns {
    private static let limit = 500
    private var order: [String] = []
    private var ids: Set<String> = []

    mutating func insert(_ id: String) {
        guard ids.insert(id).inserted else { return }
        order.append(id)
        if order.count > Self.limit { ids.remove(order.removeFirst()) }
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }
}

/// A message on its way out, until the gateway answers `chat.send` with its run id.
@MainActor
final class OutgoingMessage {
    enum Fate {
        case wanted
        /// The user pressed Stop (or the startup limit passed): abort its run if one was created.
        case stopped
        /// The app moved to another session: leave its run alone, but don't show it here.
        case abandoned
    }

    let itemId: String
    let idempotencyKey: String
    let sessionKey: String
    var fate: Fate = .wanted
    /// Whether `chat.send` went out. Before that, stopping means the message is never sent.
    var isRequested = false
    var task: Task<Void, Never>?

    init(itemId: String, idempotencyKey: String, sessionKey: String) {
        self.itemId = itemId
        self.idempotencyKey = idempotencyKey
        self.sessionKey = sessionKey
    }
}

/// Counts down while a run has produced nothing. Uses the continuous clock, so time asleep counts.
@MainActor
final class StartupWait {
    /// After the Mac slept past the deadline, give the connection a moment to report what happened.
    static let wakeGrace: Duration = .seconds(10)

    var runId: String
    private var remaining: Duration
    private var deadline: ContinuousClock.Instant?
    private var task: Task<Void, Never>?
    private let onTimeout: @MainActor () -> Void

    init(runId: String, limit: Duration, onTimeout: @escaping @MainActor () -> Void) {
        self.runId = runId
        self.remaining = limit
        self.onTimeout = onTimeout
    }

    func resume() {
        guard task == nil else { return }
        let deadline = ContinuousClock.now + remaining
        self.deadline = deadline
        task = Task { [onTimeout] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            if ContinuousClock.now - deadline > .seconds(5) { try? await Task.sleep(for: Self.wakeGrace) }
            guard !Task.isCancelled else { return }
            onTimeout()
        }
    }

    func pause() {
        guard let deadline, task != nil else { return }
        remaining = max(.zero, deadline - ContinuousClock.now)
        cancel()
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
