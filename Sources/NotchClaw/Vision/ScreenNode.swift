import AppKit
import Foundation
import Observation

/// NotchClaw as an OpenClaw **node**: a second connection (same device, role `node`) that offers
/// `screen.snapshot`, publishes a `notchclaw_screen` agent tool and a `notchclaw-screen` skill,
/// and answers the agent's screen requests. Nothing has to be configured on the gateway:
/// `screen.snapshot` is in OpenClaw's default macOS command policy, and node tools and skills
/// are accepted by default. The gateway still asks for a one-time approval of the node, which
/// NotchClaw grants itself when it has admin access, and otherwise explains.
@MainActor
@Observable
final class ScreenNode {
    enum Status: Equatable {
        /// Visual intelligence is turned off.
        case off
        /// Waits for the operator connection (the node only joins a gateway NotchClaw is signed in to).
        case waitingForGateway
        case connecting
        /// The gateway needs to approve this Mac's node role (`openclaw devices approve`).
        case needsDeviceApproval(requestId: String?)
        /// The node is in, but `screen.snapshot` awaits `openclaw nodes approve`.
        case needsCommandApproval(requestId: String?)
        /// NotchClaw is approving itself with its admin access.
        case approving
        case ready
        case failed(String)
    }

    /// Approval of the node's command surface, as seen through the operator's `node.list`.
    enum Surface: Equatable {
        /// Connected; the first `node.list` hasn't answered yet.
        case checking
        case unknown
        case pending(requestId: String?)
        case approved
    }

    nonisolated static let command = "screen.snapshot"
    nonisolated static let toolName = "notchclaw_screen"
    nonisolated static let skillName = "notchclaw-screen"
    nonisolated static let pluginId = "notchclaw"

    let client: GatewayClient
    private(set) var surface: Surface = .unknown
    private(set) var approving = false
    private(set) var lastAgentRead: Date?
    /// Set when the gateway refused the tool or skill (shown in Settings).
    private(set) var publishError: String?

    /// Called after every screen read the agent asked for (snapshot on success, error otherwise).
    @ObservationIgnored var onAgentRead: ((Result<ScreenSnapshot, ScreenReadError>) -> Void)?

    @ObservationIgnored private let operatorClient: GatewayClient
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let reader: ScreenReader
    @ObservationIgnored private var surfaceTask: Task<Void, Never>?
    @ObservationIgnored private var approvedRequests: Set<String> = []
    @ObservationIgnored private var reconnectedForApproval = false

    init(operatorClient: GatewayClient, settings: AppSettings, reader: ScreenReader) {
        self.operatorClient = operatorClient
        self.settings = settings
        self.reader = reader
        client = GatewayClient(profile: Self.profile(screenRecording: ScreenReader.hasPermission))
        client.onEvent = { [weak self] name, payload in self?.handleEvent(name, payload) }
        client.onConnected = { [weak self] in self?.nodeConnected() }
        observeNodeState()
    }

    nonisolated static func profile(screenRecording: Bool) -> ConnectionProfile {
        let host = Host.current().localizedName?.nonEmpty ?? "Mac"
        return ConnectionProfile(
            role: "node", clientMode: "node", scopes: [], caps: ["screen"], commands: [command],
            permissions: ["screenRecording": screenRecording],
            displayName: "NotchClaw (\(host))", storageKey: "node|")
    }

    var status: Status {
        guard settings.visualIntelligence else { return .off }
        if approving { return .approving }
        switch client.state {
        case .idle:
            return .waitingForGateway
        case .connecting, .offline:
            return operatorClient.state.isConnected ? .connecting : .waitingForGateway
        case .pairingRequired(let requestId):
            return .needsDeviceApproval(requestId: requestId)
        case .authFailed(let message):
            return .failed(message)
        case .connected:
            switch surface {
            case .pending(let requestId): return .needsCommandApproval(requestId: requestId)
            case .checking: return .connecting
            // Older gateways may not report the surface; a connected node is the best signal there.
            case .approved, .unknown: return .ready
            }
        }
    }

    /// Re-evaluates whether the node should be connected. Call when settings or the operator change.
    func apply() {
        guard settings.visualIntelligence,
              GatewayClient.normalizedURL(settings.gatewayURL) != nil,
              operatorClient.state.isConnected
        else {
            if client.state != .idle { client.stop() }
            surfaceTask?.cancel()
            surface = .unknown
            return
        }
        client.updateProfile { $0.permissions = ["screenRecording": ScreenReader.hasPermission] }
        client.configure(urlString: settings.gatewayURL, token: settings.gatewayToken)
        if client.state.isConnected { scheduleSurfaceCheck(after: 0) }
    }

    /// The commands the user runs on the gateway host when NotchClaw can't approve itself.
    var approvalCommands: [String] {
        switch status {
        case .needsDeviceApproval(let requestId):
            return ["openclaw devices list", "openclaw devices approve \(requestId ?? "--latest")"]
        case .needsCommandApproval(let requestId):
            return requestId.map { ["openclaw nodes approve \($0)"] } ?? ["openclaw nodes pending", "openclaw nodes approve <requestId>"]
        default:
            return []
        }
    }

    // MARK: Connection

    private func observeNodeState() {
        withObservationTracking {
            _ = client.state
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if case .pairingRequired(let requestId) = self.client.state {
                    await self.autoApproveDevice(requestId: requestId)
                }
                self.observeNodeState()
            }
        }
    }

    private func nodeConnected() {
        Log.info("Node connected; publishing \(Self.toolName) and \(Self.skillName)")
        if surface != .approved, !isPending { surface = .checking }
        Task { await publish() }
        scheduleSurfaceCheck(after: 0.5)
    }

    /// Publishes the agent tool and skill. Both are replaced wholesale and vanish on disconnect.
    private func publish() async {
        var problems: [String] = []
        do {
            _ = try await client.request("node.pluginTools.update", ["tools": [Self.toolDescriptor]], timeout: 15)
        } catch {
            problems.append("tool: \(error.localizedDescription)")
        }
        do {
            _ = try await client.request("node.skills.update", ["skills": [Self.skillDescriptor]], timeout: 15)
        } catch {
            problems.append("skill: \(error.localizedDescription)")
        }
        publishError = problems.isEmpty ? nil : problems.joined(separator: "; ")
        if let publishError { Log.error("Node publication failed: \(publishError)") }
    }

    // MARK: Approval

    private func scheduleSurfaceCheck(after delay: TimeInterval) {
        surfaceTask?.cancel()
        surfaceTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            while !Task.isCancelled {
                guard let self, self.client.state.isConnected else { return }
                let pending = await self.checkSurface()
                if !pending { return }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var isPending: Bool {
        if case .pending = surface { return true }
        return false
    }

    /// Reads this node's entry from `node.list`. Returns true while approval is still pending.
    private func checkSurface() async -> Bool {
        guard operatorClient.state.isConnected else { return true }
        let list: JSON
        do {
            list = try await operatorClient.request("node.list", .object([:]), timeout: 15)
        } catch {
            surface = .unknown
            return false
        }
        let entry = Self.ownEntry(in: list, nodeId: client.deviceId)
        let next = Self.surface(from: entry)
        switch next {
        case .approved:
            if case .pending = surface {
                Log.info("Node command surface approved")
                await publish()  // Descriptors are filtered to the approved surface; publish again.
            }
            surface = .approved
            reconnectedForApproval = false
            return false
        case .pending(let requestId):
            if requestId == nil, case .pending(.some) = surface, !reconnectedForApproval {
                // The request was resolved but the command hasn't appeared: reconnect to pick it up.
                reconnectedForApproval = true
                client.reconnectNow(reason: "node approval changed")
            }
            surface = next
            await autoApproveSurface(requestId: requestId)
            return true
        case .unknown, .checking:
            surface = .unknown
            return false
        }
    }

    nonisolated static func ownEntry(in list: JSON, nodeId: String) -> JSON? {
        (list["nodes"]?.array ?? []).first { $0["nodeId"]?.string == nodeId }
    }

    nonisolated static func surface(from entry: JSON?) -> Surface {
        guard let entry else { return .unknown }
        let commands = entry["commands"]?.array?.compactMap(\.string) ?? []
        if commands.contains(command) { return .approved }
        if let requestId = entry["pendingRequestId"]?.string { return .pending(requestId: requestId) }
        // Connected without the command and without a visible request: still awaiting approval.
        return entry["connected"]?.bool == true ? .pending(requestId: nil) : .unknown
    }

    /// Approves this Mac's node role with the operator's admin access, if it has it.
    private func autoApproveDevice(requestId: String?) async {
        guard operatorClient.hasAdmin, !approving else { return }
        approving = true
        defer { approving = false }
        do {
            var id = requestId
            if id == nil {
                let list = try await operatorClient.request("device.pair.list", .object([:]), timeout: 15)
                id = Self.pendingRequest(in: list, matching: client.deviceId, keys: ["deviceId"])
            }
            guard let id, !approvedRequests.contains(id) else { return }
            approvedRequests.insert(id)
            _ = try await operatorClient.request("device.pair.approve", ["requestId": .string(id)], timeout: 15)
            Log.info("Approved this Mac's node role (\(id))")
            client.reconnectNow(reason: "node device approved")
        } catch {
            Log.error("Couldn't approve node role automatically: \(error.localizedDescription)")
        }
    }

    /// Approves `screen.snapshot` for this node with the operator's admin access, if it has it.
    private func autoApproveSurface(requestId: String?) async {
        guard operatorClient.hasAdmin, !approving else { return }
        approving = true
        defer { approving = false }
        do {
            var id = requestId
            if id == nil {
                let list = try await operatorClient.request("node.pair.list", .object([:]), timeout: 15)
                id = Self.pendingRequest(in: list, matching: client.deviceId, keys: ["nodeId", "deviceId"])
            }
            guard let id, !approvedRequests.contains(id) else { return }
            approvedRequests.insert(id)
            _ = try await operatorClient.request("node.pair.approve", ["requestId": .string(id)], timeout: 15)
            Log.info("Approved node screen access (\(id))")
            reconnectedForApproval = true
            client.reconnectNow(reason: "node surface approved")
        } catch {
            Log.error("Couldn't approve node screen access automatically: \(error.localizedDescription)")
        }
    }

    /// Finds the pending request for `deviceId` in a `device.pair.list` / `node.pair.list` result.
    nonisolated static func pendingRequest(in list: JSON, matching deviceId: String, keys: [String]) -> String? {
        let pending = list["pending"]?.array ?? list["requests"]?.array ?? []
        return pending.first { entry in keys.contains { entry[$0]?.string == deviceId } }?["requestId"]?.string
    }

    // MARK: Invokes

    private func handleEvent(_ name: String, _ payload: JSON) {
        guard name == "node.invoke.request", let id = payload["id"]?.text else { return }
        let nodeId = payload["nodeId"]?.text ?? client.deviceId
        let command = payload["command"]?.string ?? ""
        let params = payload["paramsJSON"]?.string
        Task { await answer(id: id, nodeId: nodeId, command: command, paramsJSON: params) }
    }

    private func answer(id: String, nodeId: String, command: String, paramsJSON: String?) async {
        var result: [String: JSON] = ["id": .string(id), "nodeId": .string(nodeId)]
        if command != Self.command {
            result["ok"] = false
            result["error"] = ["code": "UNSUPPORTED_COMMAND", "message": .string("NotchClaw only supports \(Self.command).")]
        } else if !settings.visualIntelligence {
            result.merge(Self.failure(.disabled)) { $1 }
            onAgentRead?(.failure(.disabled))
        } else {
            var options = Self.options(fromParamsJSON: paramsJSON)
            options.ocrTimeout = 10  // A tool call can wait a little longer than a reply the user is watching.
            do {
                let snapshot = try await reader.capture(options)
                result["ok"] = true
                result["payload"] = Self.invokePayload(snapshot)
                lastAgentRead = Date()
                surface = .approved
                onAgentRead?(.success(snapshot))
            } catch {
                let readError = error as? ScreenReadError ?? .failed(error.localizedDescription)
                result.merge(Self.failure(readError)) { $1 }
                onAgentRead?(.failure(readError))
                if readError == .permissionDenied {
                    client.updateProfile { $0.permissions = ["screenRecording": false] }
                }
            }
        }
        do {
            _ = try await client.request("node.invoke.result", .object(result), timeout: 30)
        } catch {
            Log.error("Couldn't return screen.snapshot result: \(error.localizedDescription)")
        }
    }

    nonisolated static func failure(_ error: ScreenReadError) -> [String: JSON] {
        ["ok": false, "error": ["code": .string(error.code), "message": .string(error.errorDescription ?? "Screen capture failed")]]
    }

    /// Reads OpenClaw's `screen.snapshot` params (`screenIndex`, `maxWidth`, `quality`, `format`).
    nonisolated static func options(fromParamsJSON paramsJSON: String?) -> ScreenReader.Options {
        var options = ScreenReader.Options()
        guard let paramsJSON, let params = try? JSON.decode(Data(paramsJSON.utf8)) else { return options }
        if let index = params["screenIndex"]?.int, index >= 0 { options.screenIndex = Int(index) }
        if let width = params["maxWidth"]?.int, width > 0 { options.maxWidth = Int(width) }
        if let quality = params["quality"]?.double, quality > 0 {
            options.quality = (quality > 1 ? quality / 100 : quality).clamped(to: 0.3...1)
        }
        if params["format"]?.string == "png" { options.format = "png" }
        return options
    }

    /// One payload that satisfies both contracts: OpenClaw's `screen.snapshot` result
    /// (`format`, `base64`, …) and an agent tool result (`content` with text and the image),
    /// which the gateway hands to the model as-is when the call came through `notchclaw_screen`.
    nonisolated static func invokePayload(_ snapshot: ScreenSnapshot) -> JSON {
        let base64 = snapshot.base64
        return [
            "format": .string(snapshot.format),
            "base64": .string(base64),
            "width": .int(Int64(snapshot.width)),
            "height": .int(Int64(snapshot.height)),
            "screenIndex": .int(Int64(snapshot.displayIndex)),
            "capturedAtMs": .int(Int64(snapshot.capturedAt.timeIntervalSince1970 * 1000)),
            "content": [
                ["type": "text", "text": .string(ScreenContext.toolText(for: snapshot))],
                ["type": "image", "data": .string(base64), "mimeType": .string(snapshot.mimeType)],
            ],
        ]
    }

    // MARK: Published tool and skill

    nonisolated static let toolDescriptor: JSON = [
        "pluginId": .string(pluginId),
        "name": .string(toolName),
        "command": .string(command),
        "description": """
            See what's on the user's Mac screen right now. Returns a fresh screenshot of the display they're \
            working on (NotchClaw's own notch is left out), the frontmost app and window title, and on-device \
            OCR text. Call it whenever the user points at something on their screen ("this", "this page", "what \
            I'm looking at", an error, email, document, chart, or foreign-language text) or asks you to read, \
            summarize, translate, explain, proofread, or pull something out of it. Skip it when the current \
            message already carries a <notchclaw-screen> attachment that answers the question.
            """,
        "parameters": [
            "type": "object",
            "properties": [
                "screenIndex": [
                    "type": "integer", "minimum": 0,
                    "description": "Display to capture: 0 is the main display. Omit to capture the display the user is working on.",
                ],
                "maxWidth": [
                    "type": "integer", "minimum": 320, "maximum": 3840,
                    "description": "Width of the returned image in pixels (default 1600). Use 2400 or more when text is small.",
                ],
            ],
            "additionalProperties": false,
        ],
    ]

    nonisolated static let skillDescriptor: JSON = [
        "name": .string(skillName),
        "description": "Read, summarize, translate, or explain what's on the user's Mac screen through NotchClaw.",
        "content": .string(skillContent),
    ]

    nonisolated static let skillContent = """
        ---
        name: notchclaw-screen
        description: Read, summarize, translate, or explain what's on the user's Mac screen through NotchClaw.
        ---

        # NotchClaw screen

        The user runs NotchClaw, a notch app on their Mac that is paired with you as a node. It can show you \
        their screen: a screenshot plus on-device OCR text, the frontmost app, and the window title.

        ## When to look

        - They point at something visible: "this", "this page", "this error", "what am I looking at", \
        "what does it say", "is this legit?".
        - They ask you to summarize, translate, explain, proofread, fact-check, or answer questions about \
        what's on screen, or to pull out tables, dates, to-dos, links, code, or numbers from it.
        - Don't look when the request doesn't need the screen.

        ## How

        1. If the message starts with a `<notchclaw-screen>` block, the screenshot is already attached (captured \
        when they hit send). Use it and don't capture again unless you need a fresh or sharper look.
        2. Otherwise call the `notchclaw_screen` tool (it can appear with a node-id prefix if names collide). \
        Pass `maxWidth: 2400` or more when text is small. Pass `screenIndex` only when they name another display.
        3. Use the image for layout, visuals, and what's highlighted; use the OCR text for exact wording. \
        OCR can garble small or stylized text, so trust the image when they disagree.
        4. Focus on the main content (the article, email, document, error) and ignore menu bars, docks, and \
        unrelated windows unless asked.

        ## Tasks

        - **Summarize**: lead with a one-sentence gist, then the key points as a short list. Keep names, \
        numbers, and dates exact.
        - **Translate**: detect the source language. Translate into the language the user wrote in unless they \
        name another. Keep the structure (headings, lists, tables), translate all of the main content rather \
        than summarizing it, and keep untranslatable names as they are. For short UI text, show original → \
        translation pairs.
        - **Explain or answer**: answer the question directly, quoting the on-screen text you relied on.
        - **Errors and code**: name the cause, then give the fix.

        ## Privacy

        - Look only when the request needs it. Don't bring up unrelated private content you happen to see \
        (notifications, other chats, passwords, tokens) and never repeat secrets.
        - If the tool says visual intelligence is off or Screen Recording isn't allowed, tell the user to turn it \
        on in NotchClaw Settings › Screen (and System Settings › Privacy & Security › Screen & System Audio \
        Recording).
        """
}
