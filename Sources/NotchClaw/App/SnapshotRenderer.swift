import ScreenCaptureKit
#if DEBUG
import AppKit
import SwiftUI

/// Debug-only: renders notch states onto a mock desktop for the README and visual review.
/// Run: `NOTCHCLAW_SNAPSHOT_DIR=docs/images .build/debug/NotchClaw` (or `scripts/screenshots.sh`).
@MainActor
enum SnapshotRenderer {
    static func runIfRequested() -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["NOTCHCLAW_SNAPSHOT_DIR"] else { return false }
        let url = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        // Minimized, glowing because a reply arrived.
        scene(url, "minimized-glow", height: 120) { app in
            app.session.attention = .reply
        }
        // Fine-tuning the minimized size in Settings (outlined).
        scene(url, "minimized-tuning", height: 120) { app in
            app.notch.isTuningSize = true
            app.notch.sizeAdjust = CGSize(width: 24, height: 4)
        }
        // Default (home) screen.
        scene(url, "home", height: 250) { app in
            app.notch.expand(page: .home)
        }
        // Hold-to-talk: rings + live transcription bubble.
        scene(url, "listening", height: 270) { app in
            app.notch.expand(page: .home)
            app.voice.previewListening("What's on my calendar tomorrow? Summarize it in a table", level: 0.65)
        }
        // Sent, agent thinking.
        scene(url, "thinking", height: 270) { app in
            app.notch.expand(page: .home)
            app.spokenText = "Compare my last three months of cloud spend"
            app.session.activity = .thinking(phase: "Gathering context")
        }
        // Chat with a syntax-highlighted code reply.
        scene(url, "code", height: 470) { app in
            app.notch.expand(page: .chat)
            app.session.items = [
                ChatItem(id: "1", role: .user, text: "Write a quick Python function that inverts a binary tree."),
                ChatItem(id: "2", role: .assistant, text: """
                ### Invert a Binary Tree

                ```python
                from typing import Optional

                @dataclass
                class Node:
                    value: int
                    left: Optional["Node"] = None
                    right: Optional["Node"] = None

                def inverse(root: Optional[Node]) -> Optional[Node]:
                    \"\"\"Swap left/right children at every node.\"\"\"
                    if root is None:
                        return None  # empty subtree
                    root.left, root.right = inverse(root.right), inverse(root.left)
                    return root
                ```
                """),
            ]
        }
        // Chat with LaTeX math, inline and display.
        scene(url, "math", height: 640) { app in
            app.notch.expand(page: .chat)
            app.session.items = [
                ChatItem(id: "1", role: .user, text: "Why divide by 2 in the clustering coefficient?"),
                ChatItem(id: "2", role: .assistant, text: #"""
                ### 4. 왜 \(T_u\)에 역수를 곱할까?

                두 노드를 고르는 경우의 수는 \(d_u(d_u-1)\)인데, 모든 edge를 두 번 세게 돼. **\(d_u/2\)가 아닌 이유**는 순서 때문이야.

                \[
                \boxed{\text{가능한 이웃 간 edge 수} = \frac{d_u(d_u-1)}{2}}
                \]

                $$C_u = \frac{2T_u}{d_u(d_u-1)}, \qquad \sum_{i=1}^{n} i^2 = \frac{n(n+1)(2n+1)}{6}$$

                Euler: $e^{i\pi} + 1 = 0$, and the Gaussian $\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}$. Prices like $5 and $10 stay text.

                \[
                \begin{aligned}
                f(x) &= \left( \frac{a+b}{c} \right)^2 + \sqrt[3]{x_1^2 + \hat{y}} \\
                A &= \begin{pmatrix} 1 & 0 \\ 0 & \lambda \end{pmatrix}, \quad |x| = \begin{cases} x & x \ge 0 \\ -x & x < 0 \end{cases}
                \end{aligned}
                \]
                """#),
            ]
        }
        // Visual intelligence, 1: is the graphics card on this store page a good deal?
        scene(url, "visual-deal", height: 700, backdrop: .screen(page: .productListing)) { app in
            app.notch.expand(page: .chat)
            var question = ChatItem(id: "1", role: .user, text: "Is this a good deal?")
            question.screen = ScreenShare(state: .attached, app: "Safari — PC Parts Depot")
            app.session.items = [question, ChatItem(id: "2", role: .assistant, text: """
            ### Yes, it's a good deal

            **$649** is **$100 under** its usual price and within $20 of its lowest this year.

            - Other stores: **$699–$749** for the same card
            - 16 GB is plenty for 1440p gaming and local AI models
            - Check first: it wants a **750 W** power supply
            """)]
        }
        // Visual intelligence, 2: translating a Japanese page.
        scene(url, "visual-translate", height: 700, backdrop: .screen(page: .japaneseNews)) { app in
            app.notch.expand(page: .chat)
            var question = ChatItem(id: "1", role: .user, text: "Translate this page and give me the gist")
            question.screen = ScreenShare(state: .attached, app: "Safari — 東京ニュース")
            app.session.items = [question, ChatItem(id: "2", role: .assistant, text: """
            ### Tokyo's cherry blossoms open early

            **Gist:** blossoms opened **9 days earlier** than average, the second-earliest on record.

            - Full bloom expected around **March 24**
            - Cause: an unusually warm February (+2.1 °C)
            - Ueno Park extends evening lighting to April 2
            """)]
        }
        // Chat with a rich Markdown reply and a native chart.
        scene(url, "chat", height: 580) { app in
            app.notch.expand(page: .chat)
            app.session.loadPreviewConversation()
        }
        return true
    }

    enum Backdrop {
        case menuBar
        /// A browser window and the Dock, with the edge glow NotchClaw shows while reading the screen.
        case screen(page: MockPage)
    }

    private static func scene(
        _ dir: URL, _ name: String, height: CGFloat, backdrop: Backdrop = .menuBar, configure: (AppModel) -> Void
    ) {
        let app = AppModel()
        app.gateway.simulateConnected(version: "2026.10.2")
        app.notch.geometry = NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), notchWidth: 185, notchHeight: 32, hasNotch: true)
        app.session.loadPreviewDefaults()
        configure(app)
        let view = MockDesktop(height: height, backdrop: backdrop) { NotchRootView(app: app) }
            .environment(\.notchSnapshot, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let data = ImageExport.pngData(image) else { return }
        try? data.write(to: dir.appendingPathComponent("\(name).png"))
    }
}

/// A slice of a macOS desktop: wallpaper, menu bar, and the hardware notch.
private struct MockDesktop<Content: View>: View {
    let height: CGFloat
    var backdrop: SnapshotRenderer.Backdrop = .menuBar
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [Color(red: 0.11, green: 0.13, blue: 0.32), Color(red: 0.36, green: 0.2, blue: 0.48),
                         Color(red: 0.86, green: 0.45, blue: 0.4)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(red: 0.4, green: 0.6, blue: 1).opacity(0.45), .clear],
                           center: .init(x: 0.2, y: 0.9), startRadius: 10, endRadius: 600)
            HStack(spacing: 18) {
                Image(systemName: "apple.logo").font(.system(size: 14, weight: .semibold))
                Text("Finder").font(.system(size: 13, weight: .bold))
                ForEach(["File", "Edit", "View", "Go", "Window", "Help"], id: \.self) {
                    Text($0).font(.system(size: 13))
                }
                Spacer()
                Image(systemName: "wifi").font(.system(size: 13))
                Image(systemName: "battery.75percent").font(.system(size: 15))
                Text("Mon 9:41 AM").font(.system(size: 13))
            }
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 18)
            .frame(height: 32)
            .background(.black.opacity(0.12))
            if case .screen(let page) = backdrop {
                MockWorkArea(page: page)
            }
            content
        }
        .frame(width: 1100, height: height)
        .clipped()
        .environment(\.colorScheme, .dark)
    }
}

enum MockPage { case productListing, japaneseNews }

/// A browser window and the Dock under the menu bar, with the edge glow NotchClaw shows while it
/// reads the screen.
private struct MockWorkArea: View {
    let page: MockPage

    private static let menuBarHeight: CGFloat = 32
    private static let dockHeight: CGFloat = 86

    var body: some View {
        // Everything is placed against the full frame, so the scenes line up exactly.
        ZStack(alignment: .top) {
            browser
                .frame(width: 780, height: 252)
                .padding(.top, Self.menuBarHeight + 294)
            MockDock()
                .frame(height: Self.dockHeight)
                .frame(maxHeight: .infinity, alignment: .bottom)
            EdgeGlowView(state: Self.visibleGlow)
                .padding(.top, Self.menuBarHeight)
                .padding(.bottom, Self.dockHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private static let visibleGlow: EdgeGlowState = {
        let state = EdgeGlowState()
        state.visible = true
        return state
    }()

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 11, height: 11) }
                Spacer()
                Text(page == .productListing ? "pcpartsdepot.example/rtx-5070-ti" : "tokyo-news.example/sakura")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 60)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(.white.opacity(0.08)))
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Color(white: 0.17))
            Group {
                switch page {
                case .productListing: productListing
                case .japaneseNews: japaneseNews
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            Spacer(minLength: 0)
        }
        .background(Color(white: 0.11))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
    }

    private var productListing: some View {
        HStack(alignment: .top, spacing: 22) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(white: 0.93))
                .frame(width: 170, height: 170)
                .overlay(MockGraphicsCard().frame(width: 150))
            VStack(alignment: .leading, spacing: 9) {
                Text("PC PARTS DEPOT").font(.system(size: 12, weight: .bold)).foregroundStyle(.orange)
                Text("RTX 5070 Ti 16 GB Graphics Card").font(.system(size: 24, weight: .bold))
                HStack(spacing: 4) {
                    ForEach(0..<5) { Image(systemName: $0 < 4 ? "star.fill" : "star.leadinghalf.filled") }
                    Text("4.6 · 2,184 reviews").foregroundStyle(.secondary).padding(.leading, 4)
                }
                .font(.system(size: 12))
                .foregroundStyle(.yellow)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("$649").font(.system(size: 30, weight: .bold))
                    Text("$749").font(.system(size: 16)).strikethrough().foregroundStyle(.secondary)
                    Text("Save $100").font(.system(size: 12, weight: .semibold)).foregroundStyle(.green)
                }
                HStack(spacing: 10) {
                    Text("Add to Cart")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.orange))
                    Text("In stock · Ships tomorrow").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var japaneseNews: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("東京ニュース").font(.system(size: 12, weight: .bold)).foregroundStyle(.pink)
            Text("東京で桜が開花、平年より9日早く").font(.system(size: 26, weight: .bold))
            Text("観測史上2番目の早さ。満開は3月24日ごろの見込み").font(.system(size: 15)).foregroundStyle(.secondary)
            Text("気象庁は本日、東京都心で桜が開花したと発表しました。平年より9日早く、統計開始以来2番目に早い記録です。\n2月の平均気温が平年を2.1度上回った影響とみられます。上野公園では夜間のライトアップを4月2日まで延長します。")
                .font(.system(size: 14))
                .lineSpacing(5)
                .foregroundStyle(.primary.opacity(0.85))
        }
    }
}

/// A cute three-fan graphics card for the mock store page.
private struct MockGraphicsCard: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // Shroud with three fans and an accent stripe.
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.1)], startPoint: .top, endPoint: .bottom))
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color(white: 0.35), lineWidth: 1)
                    VStack {
                        Capsule()
                            .fill(LinearGradient(colors: [Color(red: 0.45, green: 0.9, blue: 0.4), Color(red: 0.2, green: 0.75, blue: 0.95)],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(height: 3)
                            .padding(.horizontal, 10)
                            .padding(.top, 5)
                        Spacer()
                    }
                    HStack(spacing: 4) {
                        ForEach(0..<3) { _ in fan }
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 6)
                }
                .frame(height: 58)
                // Metal I/O bracket.
                RoundedRectangle(cornerRadius: 2)
                    .fill(LinearGradient(colors: [Color(white: 0.85), Color(white: 0.6)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 7, height: 66)
                    .offset(y: 4)
            }
            // Gold PCIe connector.
            HStack(spacing: 1.2) {
                ForEach(0..<18) { _ in
                    Rectangle().fill(Color(red: 0.92, green: 0.72, blue: 0.25)).frame(width: 2.6, height: 6)
                }
            }
            .padding(.horizontal, 3)
            .background(Color(red: 0.12, green: 0.4, blue: 0.22))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 26)
        }
        .shadow(color: .black.opacity(0.3), radius: 5, y: 3)
    }

    private var fan: some View {
        ZStack {
            Circle().fill(Color(white: 0.06))
            Circle().strokeBorder(Color(white: 0.4), lineWidth: 1.2)
            Image(systemName: "fanblades.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(7)
                .foregroundStyle(Color(white: 0.6))
            Circle().fill(Color(white: 0.25)).frame(width: 9, height: 9)
        }
        .frame(width: 40, height: 40)
    }
}

/// A frosted Dock with Finder, Mail, Safari, VS Code, and Terminal. Uses the apps' real icons when
/// they're installed on the Mac rendering the screenshots, and SF Symbols otherwise.
private struct MockDock: View {
    private struct Item: Identifiable {
        let id: String
        let paths: [String]
        let fallback: String
        let running: Bool
    }

    private static let items = [
        Item(id: "Finder", paths: ["/System/Library/CoreServices/Finder.app"], fallback: "face.smiling", running: true),
        Item(id: "Mail", paths: ["/System/Applications/Mail.app"], fallback: "envelope.fill", running: true),
        Item(id: "Safari", paths: ["/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app", "/Applications/Safari.app"],
             fallback: "safari.fill", running: true),
        Item(id: "Visual Studio Code", paths: ["/Applications/Visual Studio Code.app"], fallback: "chevron.left.forwardslash.chevron.right", running: true),
        Item(id: "Terminal", paths: ["/System/Applications/Utilities/Terminal.app"], fallback: "terminal.fill", running: false),
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Self.items) { item in
                VStack(spacing: 3) {
                    icon(item)
                        .frame(width: 56, height: 56)
                    Circle()
                        .fill(.white.opacity(item.running ? 0.75 : 0))
                        .frame(width: 4, height: 4)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 3)
        // Frosted glass, drawn by hand: ImageRenderer can't render materials.
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(
                    colors: [.white.opacity(0.26), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .padding(.bottom, 6)
    }

    /// The app's icon as a plain 256 px bitmap. (Handing ImageRenderer the multi-representation
    /// NSImage washes out the whole scene.) Symlinks are resolved so aliases get no arrow badge.
    private static func bitmapIcon(_ item: Item) -> CGImage? {
        guard let path = item.paths.first(where: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        let side = 256
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    @ViewBuilder
    private func icon(_ item: Item) -> some View {
        if let icon = Self.bitmapIcon(item) {
            Image(decorative: icon, scale: 1)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.white.opacity(0.18))
                .padding(4)
                .overlay(Image(systemName: item.fallback).font(.system(size: 24)).foregroundStyle(.white))
        }
    }
}

extension AgentSession {
    func loadPreviewDefaults() {
        usage = UsageInfo(providerName: "Codex", plan: "plus", windows: [
            UsageWindowInfo(label: "5h", usedPercent: 42, resetAt: Date().addingTimeInterval(7200)),
            UsageWindowInfo(label: "Week", usedPercent: 71, resetAt: nil),
        ])
        sessionSettings = SessionSettings(model: "openai-codex/gpt-5.1-codex", thinkingLevel: "high",
                                          totalTokens: 52_000, contextTokens: 200_000)
        items = [ChatItem(id: "0", role: .assistant, text: "Ready.")]
    }

    func loadPreviewConversation() {
        items = [
            ChatItem(id: "1", role: .user, text: "How did our API latency change this week? Keep it short."),
            ChatItem(id: "2", role: .assistant, text: """
            ## API latency this week

            p95 dropped **38%** after Tuesday's cache rollout.

            ```chart
            {"type":"line","title":"p95 latency (ms)","x":"Day","y":"ms","data":[
              {"x":"Mon","y":412,"series":"p95"},{"x":"Tue","y":398,"series":"p95"},{"x":"Wed","y":281,"series":"p95"},
              {"x":"Thu","y":262,"series":"p95"},{"x":"Fri","y":255,"series":"p95"},
              {"x":"Mon","y":180,"series":"p50"},{"x":"Tue","y":176,"series":"p50"},{"x":"Wed","y":121,"series":"p50"},
              {"x":"Thu","y":118,"series":"p50"},{"x":"Fri","y":115,"series":"p50"}]}
            ```

            | Endpoint | Before | After |
            |:--|--:|--:|
            | `GET /feed` | 520 ms | **240 ms** |
            | `POST /search` | 610 ms | **455 ms** |

            > Next: warm the cache on deploy so Monday mornings stay fast.
            """),
        ]
    }
}

extension VoiceController {
    func previewListening(_ text: String?, level: Float = 0.6) {
        if let text {
            phase = .listening
            transcript = text
            self.level = level
        } else {
            phase = .idle
            transcript = ""
        }
    }
}

/// Debug-only: `NOTCHCLAW_AUTOSEND="text"` sends a message after connecting and prints state.
@MainActor
enum DebugHooks {
    static func install(_ model: AppModel) {
        if ProcessInfo.processInfo.environment["NOTCHCLAW_UPDATE_TEST"] != nil {
            // Runs a real self-update (bundle this debug build with an older version to exercise it).
            model.checkForUpdates()
            return
        }
        if let log = ProcessInfo.processInfo.environment["NOTCHCLAW_RESTART_TEST"] {
            // Restarts once, writing each launch's process id to the file, then quits.
            let launches = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
            try? (launches + "\(ProcessInfo.processInfo.processIdentifier)\n").write(toFile: log, atomically: true, encoding: .utf8)
            Task {
                try? await Task.sleep(for: .seconds(1))
                if launches.isEmpty { try? AppRelaunch.now() } else { NSApp.terminate(nil) }
            }
            return
        }
        if let png = ProcessInfo.processInfo.environment["NOTCHCLAW_HOME_PNG"] {
            // Renders the home screen with live gateway data (usage or API spend in the header).
            Task {
                for _ in 0..<100 where model.session.spend == nil { try? await Task.sleep(for: .milliseconds(100)) }
                let s = model.session
                print("SPEND shows=\(s.showsSpend) \(SpendPeriod.allCases.map { period in "\(period)=" + (s.spend.map { APISpend.format($0.total(period)) } ?? "-") }) providers=\(s.spend?.providers.sorted() ?? [])")
                model.notch.expand(page: .home)
                let renderer = ImageRenderer(content: NotchRootView(app: model).frame(width: 760, height: 330)
                    .background(Color(white: 0.3)).environment(\.notchSnapshot, true))
                renderer.scale = 2
                if let image = renderer.nsImage, let data = ImageExport.pngData(image) { try? data.write(to: URL(fileURLWithPath: png)) }
                exit(0)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCHCLAW_STOP_TEST"] != nil {
            // Stops runs in every state against the mock gateway. Set NOTCHCLAW_STARTUP_LIMIT to a few
            // seconds; at "KILL THE GATEWAY" and "START THE GATEWAY", do that.
            Task {
                let s = model.session
                @MainActor func report(_ tag: String) {
                    print("\(tag): activity=\(s.activity) toast=\(s.toast ?? "-") items=\(s.items.suffix(3).map { "\($0.role):\($0.text.prefix(24))" })")
                    fflush(stdout)
                }
                @MainActor func waitUntil(_ what: String, _ done: () -> Bool) async {
                    for _ in 0..<150 where !done() { try? await Task.sleep(for: .milliseconds(100)) }
                    if !done() { print("TIMEOUT \(what)"); fflush(stdout); exit(1) }
                }
                await waitUntil("connected") { model.gateway.state.isConnected && s.historyLoaded }

                s.send("never-start")
                await waitUntil("waking") { s.activity == .thinking(phase: "Waking the model") }
                s.abort()
                report("STOP WAKING")

                s.send("hello")
                await waitUntil("streaming") { s.activity == .streaming }
                s.abort()
                report("STOP STREAMING")
                try? await Task.sleep(for: .seconds(1.5))
                report("1.5s LATER")

                s.send("hello again")
                await waitUntil("reply") { s.activity == .idle }
                report("NEXT MESSAGE")

                s.send("never-start")
                await waitUntil("startup limit") { s.activity == .idle }
                report("STARTUP LIMIT")

                s.send("never-start")
                await waitUntil("waking") { s.activity == .thinking(phase: "Waking the model") }
                print("KILL THE GATEWAY"); fflush(stdout)
                await waitUntil("offline") { !model.gateway.state.isConnected }
                s.abort()
                report("STOP OFFLINE")
                print("START THE GATEWAY"); fflush(stdout)
                await waitUntil("reconnected") { model.gateway.state.isConnected }
                try? await Task.sleep(for: .seconds(1.5))
                report("RECONNECTED")
                exit(0)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCHCLAW_HISTORY_TEST"] != nil {
            // Pages back through a long transcript, first via the model, then via the real UI.
            Task {
                while !model.session.historyLoaded { try? await Task.sleep(for: .milliseconds(200)) }
                let s = model.session
                print("FIRST PAGE items=\(s.items.count) first=\(s.items.first?.text ?? "-") hasOlder=\(s.hasOlderHistory)")
                // UI path: host the chat, scroll to the top, let it auto-load.
                let panel = NotchPanel()
                panel.setFrame(NSRect(x: 0, y: 0, width: 560, height: 360), display: false)
                panel.alphaValue = 0
                panel.contentView = NSHostingView(rootView: ConversationView(app: model, maxHeight: 320)
                    .frame(width: 540).background(.black).environment(\.colorScheme, .dark))
                panel.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1))
                @MainActor func find(_ view: NSView) -> NSScrollView? {
                    if let s = view as? NSScrollView { return s }
                    for sub in view.subviews { if let s = find(sub) { return s } }
                    return nil
                }
                guard let scroll = find(panel.contentView!) else { print("NO SCROLLVIEW"); exit(1) }
                for round in 1...4 {
                    let firstBefore = s.items.first?.text ?? "-"
                    scroll.contentView.scroll(to: .zero)
                    scroll.reflectScrolledClipView(scroll.contentView)
                    try? await Task.sleep(for: .seconds(1.5))
                    print("SCROLL-TOP \(round): items=\(s.items.count) first=\(s.items.first?.text ?? "-") hasOlder=\(s.hasOlderHistory) offsetY=\(Int(scroll.contentView.bounds.origin.y)) (was first=\(firstBefore))")
                    if !s.hasOlderHistory { break }
                }
                fflush(stdout)
                exit(0)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCHCLAW_SCROLL_TEST"] != nil {
            // Hosts the chat in a real window and drives it with scroll-wheel events.
            Task {
                model.session.items = (0..<30).map { i in
                    ChatItem(id: "\(i)", role: i.isMultiple(of: 2) ? .user : .assistant,
                             text: "Message \(i): " + String(repeating: "lorem ipsum ", count: 12))
                }
                // At the screen origin so event coordinates equal window coordinates; invisible.
                let window: NSWindow
                if ProcessInfo.processInfo.environment["NOTCHCLAW_SCROLL_PANEL"] != nil {
                    let panel = NotchPanel()
                    panel.setFrame(NSRect(x: 0, y: 0, width: 560, height: 360), display: false)
                    panel.ignoresMouseEvents = false
                    window = panel
                } else {
                    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                }
                window.alphaValue = 0
                if ProcessInfo.processInfo.environment["NOTCHCLAW_SCROLL_PLAIN"] != nil {
                    window.contentView = NSHostingView(rootView: ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(model.session.items) { Text($0.text).frame(maxWidth: .infinity, alignment: .leading) }
                        }
                    }.frame(width: 540, height: 320).background(.black))
                } else {
                    window.contentView = NSHostingView(rootView: ConversationView(app: model, maxHeight: 320)
                        .frame(width: 540).background(.black).environment(\.colorScheme, .dark))
                }
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1))
                @MainActor func find(_ view: NSView) -> NSScrollView? {
                    if let s = view as? NSScrollView { return s }
                    for sub in view.subviews { if let s = find(sub) { return s } }
                    return nil
                }
                guard let scroll = find(window.contentView!) else { print("NO SCROLLVIEW"); exit(1) }
                print("SCROLLER style=\(scroll.scrollerStyle == .overlay ? "overlay" : "legacy") vertical=\(scroll.verticalScroller.map { String(describing: type(of: $0)) } ?? "none") hasVertical=\(scroll.hasVerticalScroller)")
                let before = scroll.contentView.bounds.origin.y
                // Trackpad-like gesture: continuous pixel deltas with began/changed/ended phases.
                let phases: [Int64] = [1, 2, 2, 2, 2, 2, 4]
                for phase in phases {
                    let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                     wheel1: phase == 4 ? 0 : (before < 1 ? -40 : 40), wheel2: 0, wheel3: 0)!
                    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                    let screenHeight = NSScreen.screens.first?.frame.height ?? 1000
                    cg.location = CGPoint(x: 280, y: screenHeight - 180)  // window centre, CG coordinates
                    if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
                    try? await Task.sleep(for: .milliseconds(30))
                }
                if ProcessInfo.processInfo.environment["NOTCHCLAW_SCROLL_WHEEL_ONLY"] == nil {
                    // Programmatic scroll to the top (like a user reading history).
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                if ProcessInfo.processInfo.environment["NOTCHCLAW_SCROLL_NOWAIT"] == nil {
                    try? await Task.sleep(for: .milliseconds(800))
                } else {
                    scroll.flashScrollers()
                    try? await Task.sleep(for: .milliseconds(60))
                }
                let after = scroll.contentView.bounds.origin.y
                print("SCROLL offset before=\(Int(before)) after=\(Int(after)) moved=\(abs(after - before) > 1)")
                if let dir = ProcessInfo.processInfo.environment["NOTCHCLAW_SCROLL_PNG"],
                   let rep = window.contentView!.bitmapImageRepForCachingDisplay(in: window.contentView!.bounds) {
                    window.contentView!.cacheDisplay(in: window.contentView!.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir))
                }
                fflush(stdout)
                exit(0)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCHCLAW_PROGRESS_TEST"] != nil {
            // Samples the live progress while the mock gateway narrates a run.
            Task {
                while !model.gateway.state.isConnected { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .seconds(1))
                model.notch.expand(page: .chat)
                model.session.send("what's my day tomorrow?")
                for at in [0.3, 0.7, 1.2, 2.4, 3.8, 5.0, 6.0] {
                    try? await Task.sleep(until: .now + .seconds(at == 0.3 ? 0.3 : 0), clock: .continuous)
                    try? await Task.sleep(for: .seconds(at == 0.3 ? 0 : 0.6))
                    let p = model.session.progress
                    print("t+\(at)s activity=\(model.session.activity) headline=\(p.headline ?? "-") steps=\(p.steps.map { ($0.isActive ? "▶︎" : "✓") + $0.title }) plan=\(p.plan.map { "\($0.status):\($0.text)" })")
                    if at == 2.4, let dir = ProcessInfo.processInfo.environment["NOTCHCLAW_PROGRESS_PNG"] {
                        for (name, page) in [("progress-chat", NotchViewModel.Page.chat), ("progress-home", .home)] {
                            model.notch.page = page
                            let view = NotchRootView(app: model).frame(width: 760, height: page == .chat ? 520 : 330)
                                .background(Color(white: 0.3)).environment(\.notchSnapshot, true)
                            let renderer = ImageRenderer(content: view)
                            renderer.scale = 2
                            if let image = renderer.nsImage, let data = ImageExport.pngData(image) {
                                try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
                            }
                        }
                        model.notch.page = .chat
                    }
                }
                fflush(stdout)
                exit(0)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCHCLAW_GLOW_TEST"] != nil {
            // Reply while minimized must glow; replays after the user has looked must not.
            Task {
                while !model.gateway.state.isConnected { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .seconds(1))
                model.session.send("hello")
                try? await Task.sleep(for: .seconds(2))
                print("AFTER-REPLY attention=\(String(describing: model.session.attention)) items=\(model.session.items.count)")
                // The user opens the notch, reads the chat, and minimizes it again.
                model.notch.expand(page: .chat)
                model.session.clearAttention()
                try? await Task.sleep(for: .milliseconds(300))
                model.notch.collapse()
                try? await Task.sleep(for: .seconds(3.5))
                print("AFTER-REPLAYS attention=\(String(describing: model.session.attention)) items=\(model.session.items.count) assistants=\(model.session.items.filter { $0.role == .assistant }.map { $0.text.prefix(12) })")
                fflush(stdout)
                exit(0)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCHCLAW_SESSIONS_TEST"] != nil {
            // Exercises list → create → switch back against the mock gateway.
            Task {
                while !model.gateway.state.isConnected { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .seconds(1))
                print("START key=\(model.settings.resolvedSessionKey) title=\(model.session.currentSessionTitle) list=\(model.session.sessions.map(\.title))")
                model.session.createSession()
                try? await Task.sleep(for: .seconds(2))
                print("CREATED key=\(model.settings.resolvedSessionKey) title=\(model.session.currentSessionTitle) list=\(model.session.sessions.map(\.title)) toast=\(model.session.toast ?? "-")")
                model.session.switchSession(to: "agent:main:main")
                try? await Task.sleep(for: .seconds(1.5))
                print("SWITCHED key=\(model.settings.resolvedSessionKey) title=\(model.session.currentSessionTitle) items=\(model.session.items.count)")
                model.settings.sessionKey = "main"
                fflush(stdout)
                exit(0)
            }
            return
        }
        if let method = ProcessInfo.processInfo.environment["NOTCHCLAW_DEBUG_RPC"] {
            // Calls one RPC and writes the raw result (for checking payload shapes).
            Task {
                while !model.gateway.state.isConnected { try? await Task.sleep(for: .milliseconds(200)) }
                let params = ProcessInfo.processInfo.environment["NOTCHCLAW_DEBUG_PARAMS"]
                    .flatMap { try? JSON.decode(Data($0.utf8)) } ?? .object([:])
                let out = ProcessInfo.processInfo.environment["NOTCHCLAW_DEBUG_OUT"] ?? "/dev/stdout"
                do {
                    let result = try await model.gateway.request(method, params, timeout: 30)
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try encoder.encode(result).write(to: URL(fileURLWithPath: out))
                    print("RPC OK \(out)")
                } catch {
                    print("RPC ERROR \(error)")
                }
                fflush(stdout)
                exit(0)
            }
            return
        }
        if let png = ProcessInfo.processInfo.environment["NOTCHCLAW_SETTINGS_PNG"] {
            // Renders Settings › Screen offscreen (no window on screen) to a PNG.
            Task {
                model.settingsTab = ProcessInfo.processInfo.environment["NOTCHCLAW_SETTINGS_TAB"] == "updates" ? .updates
                    : ProcessInfo.processInfo.environment["NOTCHCLAW_SETTINGS_TAB"] == "gateway" ? .gateway
                    : ProcessInfo.processInfo.environment["NOTCHCLAW_SETTINGS_TAB"] == "notch" ? .notch : .screen
                try? await Task.sleep(for: .seconds(3))
                let view = NSHostingView(rootView: SettingsView(app: model))
                view.frame = NSRect(x: 0, y: 0, width: 520, height: 820)
                let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = view
                window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1.5))
                if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: png))
                }
                exit(0)
            }
            return
        }
        if let png = ProcessInfo.processInfo.environment["NOTCHCLAW_GLOW_DEMO"] {
            // Shows the edge glow and screenshots it (the demo build lets the glow into captures).
            Task {
                guard let screen = NSScreen.main else { exit(1) }
                model.edgeGlow.begin(on: screen)
                try? await Task.sleep(for: .seconds(1.2))
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", png]
                try? task.run(); task.waitUntilExit()
                model.edgeGlow.end()
                try? await Task.sleep(for: .seconds(2.2))
                print("after end visible=\(model.edgeGlow.isVisible)")
                exit(0)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCHCLAW_CAPTURE_TEST"] != nil {
            Task {
                if let wait = ProcessInfo.processInfo.environment["NOTCHCLAW_CAPTURE_WAIT"].flatMap(Double.init) {
                    try? await Task.sleep(for: .seconds(wait))
                }
                let start = Date()
                print("preflight \(ScreenReader.hasPermission)"); fflush(stdout)
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    print("shareable \(content.displays.count) displays in \(Date().timeIntervalSince(start))s"); fflush(stdout)
                    let snap = try await model.screenReader.capture()
                    print("glow visible during? end-state now=\(model.edgeGlow.isVisible)")
                    print("capture \(snap.width)x\(snap.height) \(snap.imageData.count)B app=\(snap.appDescription ?? "-") words=\(snap.text.split(separator: " ").count) in \(Date().timeIntervalSince(start))s")
                    print(String(snap.text.prefix(400)))
                    if let linger = ProcessInfo.processInfo.environment["NOTCHCLAW_CAPTURE_LINGER"].flatMap(Double.init) {
                        try? await Task.sleep(for: .seconds(linger))
                        let again = try await model.screenReader.capture()
                        print("second capture words=\(again.text.split(separator: " ").count)")
                    }
                } catch { print("error \(error)") }
                fflush(stdout)
                exit(0)
            }
            return
        }
        if let outDir = ProcessInfo.processInfo.environment["NOTCHCLAW_VISION_TEST"] {
            // Walks visual intelligence against the mock gateway (run it with MOCK_OUT=<outDir>):
            // node pairing and approval, a screen question from the composer, an agent-initiated
            // look, and turning the feature off.
            Task {
                var last = ""
                @MainActor func report(_ tag: String) {
                    let line = "op=\(model.gateway.state) admin=\(model.gateway.hasAdmin) node=\(model.screenNode.status) surface=\(model.screenNode.surface)"
                    if line != last { print("\(tag) \(line)"); last = line; fflush(stdout) }
                }
                @MainActor func waitFor(_ what: String, seconds: Double, _ done: () -> Bool) async -> Bool {
                    for tick in 0..<Int(seconds * 4) {
                        if done() { print("OK \(what)"); return true }
                        report("T\(tick)")
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    print("TIMEOUT \(what)")
                    return false
                }
                let manual = ProcessInfo.processInfo.environment["NOTCHCLAW_VISION_MANUAL"] != nil
                _ = await waitFor("operator connected", seconds: 15) { model.gateway.state.isConnected }
                if manual {
                    _ = await waitFor("device approval requested", seconds: 15) {
                        if case .needsDeviceApproval = model.screenNode.status { return true } else { return false }
                    }
                    print("COMMANDS \(model.screenNode.approvalCommands)")
                    FileManager.default.createFile(atPath: outDir + "/approve-device", contents: Data())
                    _ = await waitFor("surface approval requested", seconds: 20) {
                        if case .needsCommandApproval = model.screenNode.status { return true } else { return false }
                    }
                    print("COMMANDS \(model.screenNode.approvalCommands)")
                    FileManager.default.createFile(atPath: outDir + "/approve-surface", contents: Data())
                }
                guard await waitFor("node ready", seconds: 30, { model.screenNode.status == .ready && model.screenNode.surface == .approved }) else { exit(1) }

                let question = "what's this error on my screen?"
                print("INTENT \(question) -> \(model.shouldShareScreen(for: question))")
                model.session.send(question, shareScreen: model.shouldShareScreen(for: question))
                _ = await waitFor("screen attached", seconds: 15) { model.session.items.contains { $0.screen?.state == .attached } }
                print("CHIP \(model.session.items.last { $0.role == .user }?.screen.map { "\($0)" } ?? "-")")

                try? await Task.sleep(for: .seconds(2))
                model.session.send("agent-look please", shareScreen: model.shouldShareScreen(for: "agent-look please"))
                _ = await waitFor("agent read the screen", seconds: 15) { model.screenNode.lastAgentRead != nil }
                print("TOAST \(model.session.toast ?? "-") FLASH \(model.notch.isScreenReadFlashing)")

                try? await Task.sleep(for: .seconds(2))
                model.settings.visualIntelligence = false
                _ = await waitFor("node off", seconds: 10) { model.screenNode.status == .off && model.screenNode.client.state == .idle }
                let off = "summarize this page"
                print("INTENT-OFF \(off) -> \(model.shouldShareScreen(for: off)) override=\(model.shouldShareScreen(for: off, override: true))")
                model.session.send(off, shareScreen: model.shouldShareScreen(for: off))
                try? await Task.sleep(for: .seconds(2))
                model.settings.visualIntelligence = true
                _ = await waitFor("node back", seconds: 20) { model.screenNode.status == .ready }
                print("DONE")
                fflush(stdout)
                exit(0)
            }
            return
        }
        if let approvalFile = ProcessInfo.processInfo.environment["NOTCHCLAW_ADMIN_TEST"] {
            // Walks the admin-upgrade flow against the mock gateway and prints each state.
            Task {
                var last = ""
                @MainActor func report(_ tag: String) {
                    let line = "\(model.gateway.state) admin=\(model.gateway.adminAccess) hasAdmin=\(model.gateway.hasAdmin)"
                    if line != last { print("\(tag) \(line)"); last = line }
                }
                model.session.resetSession()  // before approval: should be refused politely
                for tick in 0..<80 {
                    try? await Task.sleep(for: .milliseconds(500))
                    report("T\(tick)")
                    if tick == 6 {
                        model.session.resetSession()
                        print("TOAST \(model.session.toast ?? "-")")
                    }
                    if tick == 10 { FileManager.default.createFile(atPath: approvalFile, contents: Data()); print("APPROVED") }
                    if model.gateway.hasAdmin, model.gateway.state.isConnected {
                        model.session.resetSession()
                        try? await Task.sleep(for: .seconds(1.5))
                        print("TOAST \(model.session.toast ?? "-")")
                        break
                    }
                }
                fflush(stdout)
                exit(0)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCHCLAW_CHECK_IMAGES"] != nil {
            // Loads history the normal way and reports which agent images actually decode.
            Task {
                while !model.session.historyLoaded { try? await Task.sleep(for: .milliseconds(200)) }
                let attachments = model.session.items.flatMap(\.images)
                print("ATTACHMENTS \(attachments.count)")
                attachments.forEach(model.session.loadImage)
                for _ in 0..<60 where model.session.images.count < attachments.count {
                    try? await Task.sleep(for: .milliseconds(500))
                }
                for attachment in attachments {
                    let size = model.session.images[attachment.id]?.size
                    print("IMAGE \(attachment.id.prefix(48)) -> \(size.map { "\(Int($0.width))x\(Int($0.height))" } ?? "NOT LOADED")")
                }
                if let out = ProcessInfo.processInfo.environment["NOTCHCLAW_CHECK_IMAGES_PNG"] {
                    model.notch.expand(page: .chat)
                    model.session.items = Array(model.session.items.suffix(2))
                    let view = NotchRootView(app: model).frame(width: 760, height: 640)
                        .background(Color(white: 0.3)).environment(\.notchSnapshot, true)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    if let image = renderer.nsImage, let data = ImageExport.pngData(image) {
                        try? data.write(to: URL(fileURLWithPath: out))
                    }
                }
                fflush(stdout)
                exit(0)
            }
            return
        }
        if let path = ProcessInfo.processInfo.environment["NOTCHCLAW_DUMP_HISTORY"] {
            // Writes the raw chat.history payload for inspecting message/attachment shapes.
            Task {
                while !model.gateway.state.isConnected { try? await Task.sleep(for: .milliseconds(200)) }
                let result = try? await model.gateway.request(
                    "chat.history", ["sessionKey": .string(model.session.sessionKey), "limit": 8], timeout: 30)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try? encoder.encode(result ?? .null).write(to: URL(fileURLWithPath: path))
                print("DUMPED \(path)")
                fflush(stdout)
                exit(0)
            }
            return
        }
        guard let text = ProcessInfo.processInfo.environment["NOTCHCLAW_AUTOSEND"] else { return }
        Task {
            while !model.gateway.state.isConnected { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .seconds(1))
            model.session.send(text)
            let waitSeconds = Double(ProcessInfo.processInfo.environment["NOTCHCLAW_AUTOSEND_WAIT"] ?? "") ?? 2.5
            try? await Task.sleep(for: .seconds(waitSeconds))
            for item in model.session.items { item.images.forEach(model.session.loadImage) }
            try? await Task.sleep(for: .seconds(1))
            let s = model.session
            print("STATE \(model.gateway.state) page=\(model.notch.page) expanded=\(model.notch.isExpanded) pending=\(model.notch.chatPending)")
            print("ITEMS \(s.items.map { "\($0.role):\($0.text.prefix(40)) images=\($0.images.count)" })")
            print("USAGE \(String(describing: s.usage?.windows.map { "\($0.label)=\($0.usedPercent)" }))")
            print("MODELS \(s.models.map(\.id)) SETTINGS \(s.sessionSettings.modelRef ?? "-") \(s.sessionSettings.thinkingLevel ?? "-")")
            print("IMAGES loaded=\(s.images.count)")
            print("ATTENTION \(String(describing: s.attention)) ACTIVITY \(s.activity)")
            fflush(stdout)
            exit(0)
        }
    }
}
#endif
