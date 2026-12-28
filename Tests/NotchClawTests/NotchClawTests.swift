import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import NotchClaw

struct MarkdownParserTests {
    @Test func testHeadingsParagraphsAndRules() {
        let blocks = MarkdownParser.parse("# Title\n\nSome **bold** text\nwraps here.\n\n---\n## Next")
        #expect(blocks == [
            .heading(level: 1, text: "Title"),
            .paragraph("Some **bold** text\nwraps here."),
            .rule,
            .heading(level: 2, text: "Next"),
        ])
    }

    @Test func testFencedCodeKeepsContentAndToleratesMissingClose() {
        #expect(MarkdownParser.parse("```swift\nlet x = 1\n\nprint(x)\n```") == [.code(language: "swift", code: "let x = 1\n\nprint(x)")])
        // Streaming: fence not closed yet.
        #expect(MarkdownParser.parse("```\npartial") == [.code(language: nil, code: "partial")])
    }

    @Test func testListsWithNestingAndTasks() {
        let blocks = MarkdownParser.parse("- one\n- [x] done\n  - nested\n1. first\n2. second")
        guard case .list(false, _, let items) = blocks.first else { Issue.record("expected bullet list"); return }
        #expect(items.count == 2)
        #expect(items[1].checked == true)
        #expect(items[1].blocks.count == 2)
        guard case .list(true, 1, let ordered) = blocks.last else { Issue.record("expected ordered list"); return }
        #expect(ordered.count == 2)
    }

    @Test func testTablesAndAlignment() {
        let blocks = MarkdownParser.parse("| A | B |\n|:--|--:|\n| 1 | `a|b` |\n| 2 |")
        #expect(blocks == [.table(header: ["A", "B"], alignments: [.leading, .trailing], rows: [["1", "`a|b`"], ["2", ""]])])
    }

    @Test func testQuote() {
        #expect(MarkdownParser.parse("> quoted\n> more") == [.quote([.paragraph("quoted\nmore")])])
    }

    @Test func testDisplayMathBlocks() {
        #expect(MarkdownParser.parse("So:\n\\[\n\\frac{a}{b}\n\\]\nDone") == [
            .paragraph("So:"), .math("\\frac{a}{b}"), .paragraph("Done"),
        ])
        #expect(MarkdownParser.parse("$$x^2$$") == [.math("x^2")])
        #expect(MarkdownParser.parse("\\begin{align*}\na &= b\n\\end{align*}") == [.math("\\begin{align*}\na &= b\n\\end{align*}")])
        // Display math with text after it on the same line stays in the paragraph.
        #expect(MarkdownParser.parse("$$x$$ and more") == [.paragraph("$$x$$ and more")])
        // Streaming: not closed yet.
        #expect(MarkdownParser.parse("\\[\n\\sum_i") == [.math("\\sum_i")])
    }
}

struct MathTests {
    @Test func testSplitsInlineAndDisplayMath() {
        #expect(MathSyntax.split("**\\(d_u/2\\)가 아닌 이유**") == [.text("**"), .math("d_u/2", display: false), .text("가 아닌 이유**")])
        #expect(MathSyntax.split("Euler $e^{i\\pi}$ and \\[x\\]") == [
            .text("Euler "), .math("e^{i\\pi}", display: false), .text(" and "), .math("x", display: true),
        ])
        #expect(MathSyntax.split("a $$b$$ c") == [.text("a "), .math("b", display: true), .text(" c")])
    }

    @Test func testLeavesPricesCodeAndEscapesAlone() {
        #expect(MathSyntax.split("Costs $5 and $10 today") == [.text("Costs $5 and $10 today")])
        #expect(MathSyntax.split("Run `echo $HOME $PATH` now") == [.text("Run `echo $HOME $PATH` now")])
        #expect(MathSyntax.split("Literal \\$x\\$ and \\*") == [.text("Literal \\$x\\$ and \\*")])
        #expect(MathSyntax.split("no close \\( here") == [.text("no close \\( here")])
    }

    @Test func testParsesCommonConstructs() {
        #expect(MathParser.parse("\\frac{1}{2}") == [.fraction([.symbol("1", .ord)], [.symbol("2", .ord)], rule: true, style: nil)])
        #expect(MathParser.parse("x_i^2") == [.scripts(.symbol("𝑥", .ord), sub: [.symbol("𝑖", .ord)], sup: [.symbol("2", .ord)])])
        #expect(MathParser.parse("\\mathbb{R} \\le \\alpha") == [.symbol("ℝ", .ord), .symbol("≤", .rel), .symbol("𝛼", .ord)])
        #expect(MathParser.parse("\\sin x") == [.function("sin", limits: false), .symbol("𝑥", .ord)])
        #expect(MathParser.parse("\\text{a b}") == [.text("a b", bold: false, italic: false)])
        #expect(MathParser.parse("a \\\\ b").count == 1)  // rows become an array
    }

    @Test func testParserToleratesBrokenInput() {
        for latex in ["\\frac{a", "}}x{", "\\left( x", "x \\right)", "\\begin{pmatrix} 1 & 2", "^_", "\\", "\\unknown{x}", "\\sqrt["] {
            _ = MathParser.parse(latex)
        }
    }

    @MainActor @Test func testRendersWithBaseline() {
        let inline = MathRenderer.render("\\frac{a}{b}", size: 13, display: false)
        #expect(inline.image.size.width > 0)
        #expect(inline.descent > 0 && inline.ascent > inline.descent)
        let display = MathRenderer.render("\\sum_{i=1}^n i", size: 13, display: true)
        #expect(display.image.size.height > inline.image.size.height)
    }
}

struct VoiceCommandTests {
    @Test func testParsesControlPhrases() {
        #expect(VoiceCommand.parse("Set effort to high.") == .setEffort(level: "high"))
        #expect(VoiceCommand.parse("thinking max") == .setEffort(level: "xhigh"))
        #expect(VoiceCommand.parse("Compact the context") == .compact)
        #expect(VoiceCommand.parse("start a new session") == .newSession)
        #expect(VoiceCommand.parse("Stop") == .stop)
        #expect(VoiceCommand.parse("switch model to sonnet") == .setModel(query: "sonnet"))
    }

    @Test func testOrdinarySentencesAreMessages() {
        #expect(VoiceCommand.parse("What's the weather like in Seoul tomorrow?") == nil)
        #expect(VoiceCommand.parse("Can you compact this paragraph for my essay please and thanks") == nil)
    }

    @Test func testModelMatching() {
        let models = [
            ModelOption(id: "openai-codex/gpt-5.1-codex", name: "GPT-5.1 Codex", provider: "openai-codex"),
            ModelOption(id: "anthropic/claude-sonnet-5-5", name: "Claude Sonnet 5.5", provider: "anthropic"),
        ]
        #expect(VoiceCommand.matchModel("sonnet", in: models)?.provider == "anthropic")
        #expect(VoiceCommand.matchModel("gpt five point one codex", in: models)?.provider == "openai-codex")
        let sol = [ModelOption(id: "openai/gpt-6.1-sol", name: "GPT-6.1 Sol", provider: "openai"),
                   ModelOption(id: "openai/gpt-6.2-sol", name: "GPT-6.2 Sol", provider: "openai")]
        #expect(VoiceCommand.matchModel("sol six point two", in: sol)?.id == "openai/gpt-6.2-sol")
        #expect(VoiceCommand.matchModel("gpt 6.2 sol", in: sol)?.id == "openai/gpt-6.2-sol")
    }

    @Test(arguments: [
        ("anthropic/claude-sonnet-5-6", "sonnet-5-6"), ("claude-opus-5-6", "opus-5-6"), ("anthropic/claude-opus-5", "opus-5"),
        ("anthropic/claude-haiku-4-5-20251001", "haiku-4-5"), ("openrouter/anthropic/claude-sonnet-5-6", "sonnet-5-6"),
        ("openai/gpt-6.2-sol", "sol-6-2"), ("openai/gpt-6-luna", "luna-6"), ("gpt-5.3-codex-spark", "codex-spark-5-3"),
        ("openai/gpt-5.5", "gpt-5-5"), ("openai/gpt-daybreak-blue-latest", "gpt-daybreak-blue-latest"),
        ("google/gemini-3-pro", "gemini-3-pro"), ("o3", "o3"),
    ])
    func testShortModelNames(ref: String, short: String) {
        #expect(AgentSession.shortModelName(ref) == short)
    }
}

struct GatewayTests {
    @Test func testURLNormalization() {
        #expect(GatewayClient.normalizedURL("127.0.0.1:18789")?.absoluteString == "ws://127.0.0.1:18789")
        #expect(GatewayClient.normalizedURL("https://claw.example.com")?.absoluteString == "wss://claw.example.com")
        #expect(GatewayClient.normalizedURL(" ws://host:1/ ")?.absoluteString == "ws://host:1/")
        #expect(GatewayClient.normalizedURL("   ") == nil)
    }

    @Test func testDeviceSignatureVerifies() throws {
        let identity = DeviceIdentity.generate()
        let payload = DeviceAuthPayload.v2(
            deviceId: identity.deviceId, clientId: "openclaw-macos", clientMode: "ui", role: "operator",
            scopes: ["operator.read", "operator.write"], signedAtMs: 1_737_264_000_000, token: "t", nonce: "n")
        #expect(payload == "v2|\(identity.deviceId)|openclaw-macos|ui|operator|operator.read,operator.write|1737264000000|t|n")
        let signature = try #require(identity.sign(payload))
        var b64 = signature.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        let publicKey = try #require(Data(base64Encoded: identity.publicKey))
        let signatureData = try #require(Data(base64Encoded: b64))
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        #expect(key.isValidSignature(signatureData, for: Data(payload.utf8)))
        #expect(identity.deviceId == DeviceIdentity.fingerprint(publicKey))
    }

    @Test func testJSONRoundTripKeepsIntegers() throws {
        let value: JSON = ["ts": .int(1_737_264_000_000), "ok": true, "list": ["a", 1.5]]
        let text = String(decoding: try value.encoded(), as: UTF8.self)
        #expect(text.contains("1737264000000"))
        #expect(try JSON.decode(Data(text.utf8)) == value)
    }
}

@MainActor
struct AgentSessionTests {
    @Test func testSessionKeyAliases() {
        #expect(AgentSession.matches("agent:main:main", "main"))
        #expect(AgentSession.matches("main", "agent:main:main"))
        #expect(AgentSession.matches("MAIN", "main"))
        #expect(!AgentSession.matches("agent:main:work", "main"))
    }

    @Test func testUsageParsingPicksCodexWindows() {
        let result: JSON = [
            "updatedAt": 1,
            "providers": [
                ["provider": "anthropic", "displayName": "Claude", "windows": [["label": "5h", "usedPercent": 10]]],
                ["provider": "openai", "displayName": "Codex", "plan": "plus", "windows": [
                    ["label": "5h", "usedPercent": 42.5, "resetAt": 1_700_000_000_000],
                    ["label": "Week", "usedPercent": 12],
                ]],
            ],
        ]
        let usage = AgentSession.parseUsage(result)
        #expect(usage?.providerName == "Codex")
        #expect(usage?.window(for: .fiveHour)?.usedPercent == 42.5)
        #expect(usage?.window(for: .weekly)?.usedPercent == 12)
        #expect(UsageWindowChoice.allCases == [.fiveHour, .weekly])
        #expect(UsageWindowInfo(label: "Day", usedPercent: 1).choice == nil)
        let weekOnly = UsageInfo(providerName: "Codex", windows: [UsageWindowInfo(label: "Week", usedPercent: 5)])
        #expect(weekOnly.bestWindow(for: .fiveHour)?.label == "Week")
    }

    @MainActor @Test func testSavedDailyWindowFallsBackToFiveHours() throws {
        let defaults = try #require(UserDefaults(suiteName: "notchclaw-tests-\(UUID().uuidString)"))
        defaults.set("daily", forKey: "usageWindow")
        #expect(AppSettings(defaults: defaults).usageWindow == .fiveHour)
        defaults.set("weekly", forKey: "usageWindow")
        #expect(AppSettings(defaults: defaults).usageWindow == .weekly)
    }

    @Test func testMessageTextExtraction() {
        let message: JSON = ["role": "assistant", "content": [["type": "text", "text": "Hello"], ["type": "image"], ["type": "text", "text": "World"]]]
        #expect(MessageText.extract(message) == "Hello\n\nWorld")
        #expect(MessageText.stripInstruction(AgentSession.markdownInstruction + "\n\nhi there") == "hi there")
    }
}

struct RichContentTests {
    @Test func testChartSpecParsesSeriesAndNumbers() throws {
        let spec = try #require(ChartSpec.parse("""
        {"type":"line","title":"Latency","x":"Day","y":"ms","data":[
          {"x":"Mon","y":412,"series":"p95"},{"x":"Tue","y":"398","series":"p95"},{"x":"Mon","y":180,"series":"p50"}]}
        """))
        #expect(spec.kind == .line)
        #expect(spec.title == "Latency")
        #expect(spec.points.count == 3)
        #expect(spec.points[1].y == 398)
        #expect(spec.hasSeries)
        #expect(!spec.numericX)
    }

    @Test func testChartSpecAcceptsAliasesAndRejectsGarbage() {
        let spec = ChartSpec.parse(#"{"kind":"pie","points":[{"label":"A","value":2},{"label":"B","value":3}]}"#)
        #expect(spec?.kind == .pie)
        #expect(spec?.points.map(\.x) == ["A", "B"])
        #expect(ChartSpec.parse("{\"type\":\"bar\",\"data\":[") == nil)
        #expect(ChartSpec.parse("not json") == nil)
    }

    @Test func testImageBlocksFromArtifactsAndInlineData() {
        let message: JSON = ["role": "assistant", "content": [
            ["type": "text", "text": "Here you go"],
            ["type": "image", "artifactId": "art_1", "mimeType": "image/png", "alt": "A robot", "width": 1024, "height": 768],
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw0KGgo="]],
            ["type": "image"],
        ]]
        let images = MessageText.images(message)
        #expect(images.count == 2)
        #expect(images[0].artifactId == "art_1")
        #expect(images[0].alt == "A robot")
        #expect(images[0].aspectRatio == 1024.0 / 768.0)
        #expect(images[1].inlineBase64 == "iVBORw0KGgo=")
        #expect(MessageText.extract(message) == "Here you go")
    }
}

struct MediaURLTests {
    @Test func testMediaTicketResolvesAgainstGatewayOrigin() {
        let gateway = URL(string: "wss://pi5.example.ts.net/control")!
        let resolved = GatewayClient.httpURL(gateway: gateway, path: "/api/chat/media/outgoing/agent%3Amain%3Amain/abc/full?mediaTicket=v1.x")
        #expect(resolved?.absoluteString == "https://pi5.example.ts.net/api/chat/media/outgoing/agent%3Amain%3Amain/abc/full?mediaTicket=v1.x")
        let local = GatewayClient.httpURL(gateway: URL(string: "ws://127.0.0.1:18789")!, path: "/api/x?t=1")
        #expect(local?.absoluteString == "http://127.0.0.1:18789/api/x?t=1")
        #expect(GatewayClient.httpURL(gateway: gateway, path: "https://cdn.example.com/a.png")?.host == "cdn.example.com")
    }
}

@MainActor
struct NotchSizeTests {
    @Test func testMinimizedSizeMatchesHardwareAndAppliesFineTuning() {
        let notch = NotchViewModel()
        notch.geometry = NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), notchWidth: 185, notchHeight: 32, hasNotch: true)
        // Visible body = hardware notch; the concave top ears add the corner radius on each side.
        #expect(notch.closedSize == CGSize(width: 185 + NotchLayout.closedCorners.top * 2, height: 32))
        notch.sizeAdjust = CGSize(width: 10, height: -4)
        #expect(notch.closedSize == CGSize(width: 195 + NotchLayout.closedCorners.top * 2, height: 28))
        notch.sizeAdjust = CGSize(width: -1000, height: -1000)
        #expect(notch.closedSize.width >= 40 && notch.closedSize.height >= 8)
    }
}

struct SyntaxHighlighterTests {
    private func kinds(_ code: String, _ lang: String) -> [(String, SyntaxHighlighter.Kind)] {
        SyntaxHighlighter.tokenize(code, language: SyntaxHighlighter.language(for: lang)!)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { ($0.text.trimmingCharacters(in: .whitespaces), $0.kind) }
    }

    @Test func testPythonFunction() {
        let tokens = kinds("def inverse(root):\n    if root is None:\n        return None  # done\n    s = \"x\"\n", "python")
        func kind(of word: String) -> SyntaxHighlighter.Kind? { tokens.first { $0.0 == word }?.1 }
        #expect(kind(of: "def") == .keyword)
        #expect(kind(of: "inverse") == .function)
        #expect(kind(of: "None") == .literal)
        #expect(tokens.contains { $0.0 == "# done" && $0.1 == .comment })
        #expect(tokens.contains { $0.0 == "\"x\"" && $0.1 == .string })
    }

    @Test func testTripleQuotesSwiftTypesAndNumbers() {
        let py = kinds("x = \"\"\"multi\nline\"\"\"\n", "py")
        #expect(py.contains { $0.0.hasPrefix("\"\"\"multi") && $0.1 == .string })
        let swift = kinds("let n: Int = 42 // answer\n@MainActor func go() {}", "swift")
        #expect(swift.contains { $0.0 == "Int" && $0.1 == .type })
        #expect(swift.contains { $0.0 == "42" && $0.1 == .number })
        #expect(swift.contains { $0.0 == "@MainActor" && $0.1 == .decorator })
        #expect(swift.contains { $0.0 == "go" && $0.1 == .function })
    }

    @Test func testJSONKeysShellVariablesAndUnknownLanguages() {
        let json = kinds("{\"name\": \"claw\", \"n\": 1}", "json")
        #expect(json.contains { $0.0 == "\"name\"" && $0.1 == .key })
        #expect(json.contains { $0.0 == "\"claw\"" && $0.1 == .string })
        let sh = kinds("echo $HOME # where", "bash")
        #expect(sh.contains { $0.0 == "$HOME" && $0.1 == .variable })
        #expect(sh.contains { $0.0 == "# where" && $0.1 == .comment })
        #expect(SyntaxHighlighter.language(for: "brainfuck") == nil)
        #expect(SyntaxHighlighter.language(for: nil) == nil)
    }
}

struct AdminScopeTests {
    @Test func testDetectsMissingAdminScopeErrors() {
        let structured = GatewayError(frame: ["code": "FORBIDDEN", "message": "missing scope: operator.admin",
                                              "details": ["code": "MISSING_SCOPE", "missingScope": "operator.admin"]])
        #expect(AgentSession.isMissingAdmin(structured))
        let legacy = GatewayError(code: "INVALID_REQUEST", message: "Reset failed: missing scope: operator.admin")
        #expect(AgentSession.isMissingAdmin(legacy))
        #expect(!AgentSession.isMissingAdmin(GatewayError(code: "FORBIDDEN", message: "missing scope: operator.pairing")))
        #expect(!AgentSession.isMissingAdmin(GatewayError.notConnected))
    }
}

struct SessionPickerTests {
    @Test func testSessionTitlesAndBackgroundFiltering() {
        #expect(SessionSummary.title(forKey: "agent:main:main") == "Main")
        #expect(SessionSummary.title(forKey: "main") == "Main")
        #expect(SessionSummary.title(forKey: "agent:main:s-abc") == "s-abc")
        #expect(SessionSummary.title(for: ["key": "agent:main:x", "derivedTitle": "Trip planning"]) == "Trip planning")
        #expect(SessionSummary.title(for: ["key": "agent:main:x", "label": "Work", "derivedTitle": "Ignored"]) == "Work")
        #expect(AgentSession.isBackgroundSession(["key": "agent:main:subagent:123"]))
        #expect(AgentSession.isBackgroundSession(["key": "agent:main:x", "spawnedBy": "agent:main:main"]))
        #expect(!AgentSession.isBackgroundSession(["key": "agent:main:main"]))
    }
}

struct UpdaterTests {
    @Test func testVersionOrdering() throws {
        let v = { (s: String) in try #require(AppVersion(s)) }
        #expect(try v("0.7.0") < v("0.8.0"))
        #expect(try v("0.7.9") < v("0.7.10"))
        #expect(try v("v1.0") == v("1.0.0"))
        #expect(try v("1.0.0-beta.2") == v("1.0.0"))
        #expect(try !(v("0.8.0") < v("0.8.0")))
        #expect(try v("0.10.0") > v("0.9.9"))
        #expect(AppVersion("dev") == nil)
        #expect(AppVersion("1..2") == nil)
        #expect(AppVersion("") == nil)
    }

    @Test func testParsesLatestReleaseAndPicksTheZip() throws {
        let hex = String(repeating: "ab", count: 32)
        let json = """
        {"tag_name":"v0.8.0","body":"notes","html_url":"https://github.com/sjcsoftware/notchclaw/releases/tag/v0.8.0",
         "draft":false,"prerelease":false,"assets":[
          {"name":"NotchClaw-0.8.0.dmg","browser_download_url":"https://example.com/NotchClaw-0.8.0.dmg","digest":null},
          {"name":"NotchClaw-0.8.0.zip.sha256","browser_download_url":"https://example.com/NotchClaw-0.8.0.zip.sha256","digest":null},
          {"name":"NotchClaw-0.8.0.zip","browser_download_url":"https://example.com/NotchClaw-0.8.0.zip","digest":"sha256:\(hex)"}
        ]}
        """
        let release = try UpdateRelease.parse(Data(json.utf8))
        #expect(release.version == AppVersion("0.8.0"))
        #expect(release.archiveName == "NotchClaw-0.8.0.zip")
        #expect(release.archiveURL?.absoluteString == "https://example.com/NotchClaw-0.8.0.zip")
        #expect(release.sha256 == hex)
        #expect(release.checksumURL?.absoluteString == "https://example.com/NotchClaw-0.8.0.zip.sha256")
    }

    @Test func testOlderReleaseWithOnlyADMGStillParses() throws {
        // Releases before in-app updates have no zip; a version check against them must still work.
        let json = #"{"tag_name":"v0.7.0","html_url":"https://github.com/x","assets":[{"name":"NotchClaw-0.7.0.dmg","browser_download_url":"https://example.com/a.dmg"}]}"#
        let release = try UpdateRelease.parse(Data(json.utf8))
        #expect(release.version == AppVersion("0.7.0"))
        #expect(release.archiveURL == nil)
        #expect(release.checksumURL == nil)
    }

    @Test func testChecksumParsing() {
        let hex = "7dfedd5bab758314d64a6c6b978d21b24e80d20a684f74b8edfcb9283673a535"
        #expect(UpdateRelease.parseDigest("\(hex)  NotchClaw-0.7.0.dmg\n") == hex)
        #expect(UpdateRelease.parseDigest("sha256:\(hex.uppercased())") == hex)
        #expect(UpdateRelease.parseDigest("not-a-hash  file.dmg") == nil)
        #expect(UpdateRelease.parseDigest("") == nil)
    }
}

struct VisualIntelligenceTests {
    private func snapshot(text: String = "Hello world", app: String? = "Safari", title: String? = "Docs") -> ScreenSnapshot {
        ScreenSnapshot(
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]), format: "jpeg", width: 1600, height: 1000,
            displayIndex: 0, displayCount: 2, displayName: "Built-in Retina Display",
            appName: app, windowTitle: title, text: text, capturedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func testScreenIntentRecognizesScreenQuestions() {
        let yes = [
            "what's this error?", "What is this", "summarize this page", "can you translate this for me",
            "translate", "Translate to English", "summarize please", "tl;dr", "what am I looking at",
            "explain this chart", "is there a typo on my screen", "read this email and draft a reply",
            "what does this mean", "fix this code", "who is in this photo", "how do I fix this",
            "이거 번역해줘", "화면에 뭐가 있어?", "이 페이지 요약해줘", "번역", "이게 뭐야", "요약해줘",
            "これを翻訳して", "画面を説明して", "这个是什么意思", "翻译一下",
        ]
        for text in yes { #expect(ScreenIntent.refersToScreen(text), "should share for: \(text)") }
    }

    @Test func testScreenIntentLeavesOrdinaryMessagesAlone() {
        let no = [
            "hello", "what's the weather tomorrow?", "set a reminder for 5pm", "write me a poem about cats",
            "summarize our conversation so far", "translate what you just said into Korean",
            "explain that again more simply", "explain it", "is this apple ripe if it's soft",
            "/new", "/compact", "translate \"good morning\" into French and Spanish please",
            "summarize this: The quarterly report shows revenue grew 12 percent while costs fell.",
            "what is the capital of France", "who is the CEO of Apple", "this app idea sounds fun, right?",
            "오늘 날씨 어때?", "우리 대화 요약해줘", "안녕",
            "what's this week's schedule look like", "read me a story",
        ]
        for text in no { #expect(!ScreenIntent.refersToScreen(text), "should not share for: \(text)") }
    }

    @Test func testScreenContextRoundTripsThroughHistory() throws {
        let block = ScreenContext.block(for: snapshot(text: "Line one\nLine two", title: "A \"quoted\" title"))
        #expect(block.hasPrefix("<notchclaw-screen app=\"Safari — A &quot;quoted&quot; title\">"))
        #expect(block.contains("<ocr>\nLine one\nLine two\n</ocr>"))
        #expect(block.hasSuffix("</notchclaw-screen>"))
        let sent = block + "\n\n" + AgentSession.markdownInstruction + "\n\nwhat's this?"
        let stripped = try #require(ScreenContext.strip(sent))
        #expect(stripped.sharedApp == "Safari — A \"quoted\" title")
        #expect(MessageText.stripInstruction(stripped.text) == "what's this?")

        let history: JSON = ["messages": [["role": "user", "content": [["type": "text", "text": .string(sent)]]]]]
        let items = AgentSession.historyItems(from: history, page: 0)
        #expect(items.count == 1)
        #expect(items[0].text == "what's this?")
        #expect(items[0].screen == ScreenShare(state: .attached, app: "Safari — A \"quoted\" title"))
    }

    @Test func testScreenContextOmitsEmptyOCRAndTruncatesLongText() {
        #expect(!ScreenContext.block(for: snapshot(text: "")).contains("<ocr>"))
        let long = String(repeating: "word ", count: 2000)
        let block = ScreenContext.block(for: snapshot(text: long), ocrLimit: 100)
        #expect(block.contains("[…truncated]"))
        #expect(block.count < 1200)
        #expect(ScreenContext.strip("plain message") == nil)
    }

    @Test func testUnknownAppIsNotReportedAsShared() throws {
        let block = ScreenContext.block(for: snapshot(app: nil, title: nil))
        #expect(try #require(ScreenContext.strip(block + "\n\nhi")).sharedApp == nil)
    }

    @Test func testAttachmentMatchesChatSendShape() {
        let attachment = AgentSession.attachment(for: snapshot())
        #expect(attachment["type"]?.string == "image")
        #expect(attachment["mimeType"]?.string == "image/jpeg")
        #expect(attachment["fileName"]?.string == "screen.jpg")
        #expect(attachment["content"]?.string == Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString())
        #expect(attachment["width"]?.int == 1600)
    }

    @Test func testInvokePayloadSatisfiesSnapshotAndToolResultContracts() throws {
        let payload = ScreenNode.invokePayload(snapshot(text: "Bonjour le monde"))
        // OpenClaw's ScreenSnapshotResult
        #expect(payload["format"]?.string == "jpeg")
        let base64 = try #require(payload["base64"]?.string)
        #expect(!base64.isEmpty)
        #expect(payload["width"]?.int == 1600)
        #expect(payload["capturedAtMs"]?.int == 1_700_000_000_000)
        // Agent tool result: { content: [text, image] }
        let content = try #require(payload["content"]?.array)
        #expect(content.count == 2)
        #expect(content[0]["type"]?.string == "text")
        let text = try #require(content[0]["text"]?.string)
        #expect(text.contains("Bonjour le monde"))
        #expect(text.contains("Safari — Docs"))
        #expect(text.contains("Display 1 of 2"))
        #expect(content[1]["type"]?.string == "image")
        #expect(content[1]["data"]?.string == base64)
        #expect(content[1]["mimeType"]?.string == "image/jpeg")
    }

    @Test func testToolAndSkillDescriptorsFollowTheProtocol() throws {
        let tool = ScreenNode.toolDescriptor
        let name = try #require(tool["name"]?.string)
        #expect(name.range(of: "^[A-Za-z][A-Za-z0-9_-]{0,63}$", options: .regularExpression) != nil)
        #expect(tool["command"]?.string == ScreenNode.command)
        #expect(tool["pluginId"]?.string?.isEmpty == false)
        #expect(tool["parameters"]?["type"]?.string == "object")
        // Only fields OpenClaw's screen.snapshot params accept.
        let properties = Set(tool["parameters"]?["properties"]?.object?.keys.map { $0 } ?? [])
        #expect(properties.isSubset(of: ["executionId", "screenIndex", "maxWidth", "quality", "format"]))

        let skill = ScreenNode.skillDescriptor
        let skillName = try #require(skill["name"]?.string)
        #expect(skillName.range(of: "^(?!.*--)[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?$", options: .regularExpression) != nil)
        let content = try #require(skill["content"]?.string)
        #expect(content.hasPrefix("---\nname: \(skillName)\n"))
        #expect(content.count < 65_536)
        #expect((skill["description"]?.string?.count ?? 0) <= 1024)
        #expect(content.contains(ScreenNode.toolName))
    }

    @Test func testNodeProfileDeclaresOnlyTheDefaultAllowedScreenCommand() {
        let profile = ScreenNode.profile(screenRecording: true)
        #expect(profile.role == "node")
        #expect(profile.clientMode == "node")
        #expect(profile.scopes.isEmpty)
        #expect(profile.commands == ["screen.snapshot"])
        #expect(profile.caps == ["screen"])
        #expect(profile.permissions == ["screenRecording": true])
        #expect(profile.storageKey != ConnectionProfile.operatorProfile.storageKey)
    }

    @Test func testSnapshotParamsParsing() {
        let defaults = ScreenNode.options(fromParamsJSON: nil)
        #expect(defaults.screenIndex == nil)
        #expect(defaults.maxWidth == 1600)
        let parsed = ScreenNode.options(fromParamsJSON: #"{"screenIndex":1,"maxWidth":2400,"quality":80,"format":"png"}"#)
        #expect(parsed.screenIndex == 1)
        #expect(parsed.maxWidth == 2400)
        #expect(abs(parsed.quality - 0.8) < 0.001)
        #expect(parsed.format == "png")
        #expect(ScreenNode.options(fromParamsJSON: "not json").maxWidth == 1600)
        #expect(ScreenNode.options(fromParamsJSON: #"{"screenIndex":-1}"#).screenIndex == nil)
    }

    @Test func testSurfaceAndPendingRequestParsing() {
        let me = "dev-1"
        let approved: JSON = ["nodes": [["nodeId": "other", "commands": ["screen.snapshot"]], ["nodeId": "dev-1", "connected": true, "commands": ["screen.snapshot"]]]]
        #expect(ScreenNode.surface(from: ScreenNode.ownEntry(in: approved, nodeId: me)) == .approved)
        let pending: JSON = ["nodes": [["nodeId": "dev-1", "connected": true, "commands": [], "pendingRequestId": "req-9"]]]
        #expect(ScreenNode.surface(from: ScreenNode.ownEntry(in: pending, nodeId: me)) == .pending(requestId: "req-9"))
        let hidden: JSON = ["nodes": [["nodeId": "dev-1", "connected": true, "commands": []]]]
        #expect(ScreenNode.surface(from: ScreenNode.ownEntry(in: hidden, nodeId: me)) == .pending(requestId: nil))
        #expect(ScreenNode.surface(from: ScreenNode.ownEntry(in: ["nodes": []], nodeId: me)) == .unknown)

        let devices: JSON = ["pending": [["requestId": "a", "deviceId": "x"], ["requestId": "b", "deviceId": "dev-1"]]]
        #expect(ScreenNode.pendingRequest(in: devices, matching: me, keys: ["deviceId"]) == "b")
        let nodes: JSON = ["pending": [["requestId": "c", "nodeId": "dev-1"]]]
        #expect(ScreenNode.pendingRequest(in: nodes, matching: me, keys: ["nodeId", "deviceId"]) == "c")
        #expect(ScreenNode.pendingRequest(in: ["pending": []], matching: me, keys: ["deviceId"]) == nil)
    }

    @Test func testOCRLinesReadTopToBottomLeftToRight() {
        let lines = [
            OCRLine(text: "right", box: CGRect(x: 0.6, y: 0.80, width: 0.2, height: 0.04)),
            OCRLine(text: "Title", box: CGRect(x: 0.1, y: 0.90, width: 0.3, height: 0.05)),
            OCRLine(text: "left", box: CGRect(x: 0.1, y: 0.81, width: 0.2, height: 0.04)),
            OCRLine(text: "footer", box: CGRect(x: 0.1, y: 0.05, width: 0.2, height: 0.03)),
        ]
        #expect(OCRLine.join(lines, limit: 1000) == "Title\nleft   right\nfooter")
        #expect(OCRLine.join(lines, limit: 12).hasSuffix("[…more text on screen, truncated]"))
        #expect(OCRLine.join([], limit: 100) == "")
    }

    @Test func testBestDisplayPicksTheOneShowingMostOfTheWindow() {
        // Main 1440×900 at origin; external 1920×1080 to its right, top-aligned (AppKit coordinates).
        let frames = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: -180, width: 1920, height: 1080)]
        #expect(ScreenReader.bestDisplay(for: CGRect(x: 100, y: 100, width: 800, height: 600), frames: frames, primaryHeight: 900) == 0)
        #expect(ScreenReader.bestDisplay(for: CGRect(x: 1600, y: 50, width: 1200, height: 800), frames: frames, primaryHeight: 900) == 1)
        #expect(ScreenReader.bestDisplay(for: CGRect(x: 1300, y: 0, width: 400, height: 300), frames: frames, primaryHeight: 900) == 1)
        #expect(ScreenReader.bestDisplay(for: CGRect(x: 9000, y: 9000, width: 10, height: 10), frames: frames, primaryHeight: 900) == nil)
    }

    @Test func testEncodeDownscalesAndRespectsByteLimit() throws {
        let width = 2400, height = 1500
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // Noise so JPEG can't compress it to nothing.
        for i in 0..<4000 {
            context.setFillColor(CGColor(red: CGFloat(i % 7) / 7, green: CGFloat(i % 11) / 11, blue: CGFloat(i % 13) / 13, alpha: 1))
            context.fill(CGRect(x: (i * 37) % width, y: (i * 53) % height, width: 23, height: 17))
        }
        let image = try #require(context.makeImage())
        let plain = try #require(ScreenReader.encode(image, maxWidth: 1600, format: "jpeg", quality: 0.8, maxBytes: nil))
        #expect(plain.width == 1600)
        #expect(plain.height == 1000)
        #expect(plain.data.starts(with: [0xFF, 0xD8]))
        let capped = try #require(ScreenReader.encode(image, maxWidth: 1600, format: "jpeg", quality: 0.8, maxBytes: plain.data.count / 3))
        #expect(capped.data.count <= plain.data.count / 3)
        #expect(capped.width < 1600)
        let png = try #require(ScreenReader.encode(image, maxWidth: 800, format: "png", quality: 1, maxBytes: nil))
        #expect(png.data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func testWarmUpCoversEnglishAndPreferredLanguages() {
        #expect(ScreenReader.warmUpLanguages(preferredLanguages: ["ko-KR", "en-US"]) == ["en-US", "ko-KR"])
        #expect(ScreenReader.warmUpLanguages(preferredLanguages: ["zh-Hant-TW", "ja-JP", "fr-FR"]) == ["en-US", "zh-Hant", "ja-JP"])
        #expect(ScreenReader.warmUpLanguages(preferredLanguages: ["zh-CN"]) == ["en-US", "zh-Hans"])
        #expect(ScreenReader.warmUpLanguages(preferredLanguages: ["xx-YY"]) == ["en-US"])
    }

    @Test func testReadErrorsCarryNodeErrorCodes() {
        #expect(ScreenReadError.permissionDenied.code == "PERMISSION_DENIED")
        #expect(ScreenReadError.disabled.code == "DISABLED")
        let failure = ScreenNode.failure(.permissionDenied)
        #expect(failure["ok"]?.bool == false)
        #expect(failure["error"]?["code"]?.string == "PERMISSION_DENIED")
        #expect(failure["error"]?["message"]?.string?.contains("Screen Recording") == true)
    }
}
