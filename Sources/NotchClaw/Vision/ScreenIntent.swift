import Foundation

/// Decides whether a message is about something on the user's screen, so NotchClaw can attach a
/// screenshot without being asked. Deliberately conservative: a false positive leaks a screenshot
/// the user didn't intend to share, a false negative just means the agent asks or looks itself.
enum ScreenIntent {
    static func refersToScreen(_ raw: String) -> Bool {
        let text = raw.trimmed.lowercased()
        guard !text.isEmpty, !text.hasPrefix("/") else { return false }
        // Pasted content ("summarize this: <long text>") is about the paste, not the screen.
        if hasInlinePayload(text) { return mentionsScreen(text) }
        return mentionsScreen(text) || deicticRequest(text) || bareTask(text)
            || cjkRequest(text)
    }

    // MARK: Rules

    /// Explicit references to the screen or display, in any supported language.
    private static func mentionsScreen(_ text: String) -> Bool {
        let phrases = [
            "on my screen", "on the screen", "on screen", "my screen", "the screen", "this screen",
            "my display", "my monitor", "screenshot of my", "what am i looking at", "what i'm looking at",
            "what im looking at", "what i am looking at", "what's in front of me", "what is in front of me",
            "화면", "스크린", "画面", "スクリーン", "屏幕", "螢幕",
        ]
        return phrases.contains { text.contains($0) }
    }

    /// "this page", "that error", "explain this", "what's this"…
    private static func deicticRequest(_ text: String) -> Bool {
        let nouns = [
            "page", "tab", "window", "site", "website", "webpage", "article", "document", "doc", "pdf", "email",
            "mail", "error", "warning", "alert", "dialog", "popup", "pop-up", "code", "function", "chart",
            "graph", "table", "slide", "image", "picture", "photo", "diagram", "equation", "formula",
            "paragraph", "sentence", "text", "word", "form", "spreadsheet", "sheet", "tweet", "post",
            "thread", "repo", "issue", "pull request", "menu", "button", "setting", "settings",
            "video", "receipt", "invoice", "contract", "recipe", "schedule", "calendar", "map",
            "problem", "exercise", "terminal output", "log", "logs", "stack trace", "message on",
        ]
        for determiner in ["this", "that", "these", "those"] {
            for noun in nouns where containsPhrase(text, "\(determiner) \(noun)") {
                return true
            }
        }
        // Verb + "this/these/here" (not "that"/"it", which usually point back at the chat).
        let verbs = [
            "summarize", "summarise", "sum up", "tl;dr", "tldr", "translate", "explain", "read",
            "describe", "proofread", "check", "review", "fix", "solve", "analyze", "analyse",
            "interpret", "transcribe", "extract", "simplify", "rewrite", "reply to", "respond to",
            "what's", "whats", "what is", "who is", "who's", "where is", "what does", "what do",
        ]
        for verb in verbs {
            for target in ["this", "these", "here"] where containsPhrase(text, "\(verb) \(target)") {
                return true
            }
        }
        return ["what's this", "whats this", "what is this", "what are these", "what's going on here"]
            .contains { containsPhrase(text, $0) }
    }

    /// Short task-only requests ("translate", "summarize please", "translate to English").
    private static func bareTask(_ text: String) -> Bool {
        guard text.count <= 48 else { return false }
        let chatReferences = ["you", "your", "our", "conversation", "chat", "above", "previous", "earlier", "last answer"]
        if chatReferences.contains(where: { containsPhrase(text, $0) }) { return false }
        let tasks = ["translate", "translation", "summarize", "summarise", "summary", "tl;dr", "tldr", "sum up"]
        return tasks.contains { text.contains($0) }
    }

    /// Korean, Japanese, and Chinese: a pointing word plus a task, or a short task on its own.
    private static func cjkRequest(_ text: String) -> Bool {
        let pointers = [
            "이거", "이것", "이건", "이게", "이걸", "여기", "이 페이지", "이 글", "이 문서", "이 에러", "이 오류",
            "이 메일", "이 코드", "이 문장", "이 표", "이 그래프", "これ", "この", "ここ", "这个", "這個", "这里", "這裡", "这些",
        ]
        let tasks = [
            "번역", "요약", "설명", "읽어", "뭐", "무슨", "알려", "해석", "정리", "풀어", "고쳐", "봐줘", "확인",
            "翻訳", "要約", "説明", "何", "読んで", "翻译", "翻譯", "总结", "總結", "解释", "解釋", "什么", "什麼",
        ]
        let hasPointer = pointers.contains { text.contains($0) }
        let hasTask = tasks.contains { text.contains($0) }
        if hasPointer && hasTask { return true }
        let shortTasks = ["번역", "요약", "翻訳", "要約", "翻译", "翻譯", "总结", "總結"]
        return text.count <= 20 && shortTasks.contains { text.contains($0) }
            && !["너", "우리", "대화", "위에", "앞에"].contains { text.contains($0) }
    }

    /// Long messages, quoted text, code, or a colon followed by content carry their own material.
    private static func hasInlinePayload(_ text: String) -> Bool {
        if text.count > 280 || text.contains("```") { return true }
        if text.filter({ $0 == "\n" }).count >= 2 { return true }
        if let colon = text.firstIndex(of: ":") {
            let after = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if after.count > 24 { return true }
        }
        let quotes: [Character] = ["\"", "“", "”", "「", "」", "'"]
        let quoted = text.filter { quotes.contains($0) }.count
        return quoted >= 2 && text.count > 30
    }

    /// Whole-word match for Latin phrases (so "this app" doesn't match "this apple").
    private static func containsPhrase(_ text: String, _ phrase: String) -> Bool {
        var searchStart = text.startIndex
        while let range = text.range(of: phrase, range: searchStart..<text.endIndex) {
            let beforeOK = range.lowerBound == text.startIndex || !text[text.index(before: range.lowerBound)].isLetter
            let afterOK = range.upperBound == text.endIndex || !text[range.upperBound].isLetter
            if beforeOK && afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }
}

/// Builds and strips the `<notchclaw-screen>` block that rides along with a shared screenshot.
enum ScreenContext {
    static let open = "<notchclaw-screen"
    static let close = "</notchclaw-screen>"

    /// Text sent ahead of the user's message when a screenshot is attached.
    static func block(for snapshot: ScreenSnapshot, ocrLimit: Int = 4000) -> String {
        var lines = [
            "\(open) app=\"\(attributeEscaped(snapshot.appDescription ?? "unknown"))\">",
            "The user's Mac screen, captured by NotchClaw when they sent this message, is attached as an image"
                + " (\(snapshot.width)×\(snapshot.height), display \(snapshot.displayIndex + 1) of \(snapshot.displayCount))."
                + " Frontmost app: \(snapshot.appDescription ?? "unknown"). NotchClaw's own notch is not in the picture.",
            "Use the image for layout and visuals and the OCR text for exact wording. Words like \"this\" or"
                + " \"here\" most likely mean what's on screen; if the message is clearly about the conversation"
                + " instead, ignore the screenshot.",
        ]
        let ocr = truncated(snapshot.text, to: ocrLimit)
        if !ocr.isEmpty {
            lines.append("<ocr>\n\(ocr)\n</ocr>")
        }
        lines.append(close)
        return lines.joined(separator: "\n")
    }

    /// The text block returned with a `screen.snapshot` that the agent asked for itself.
    static func toolText(for snapshot: ScreenSnapshot) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        var lines = [
            "NotchClaw screen capture at \(formatter.string(from: snapshot.capturedAt)).",
            "Display \(snapshot.displayIndex + 1) of \(snapshot.displayCount) (\(snapshot.displayName)), image \(snapshot.width)×\(snapshot.height).",
            "Frontmost app: \(snapshot.appDescription ?? "unknown"). NotchClaw's own notch is excluded.",
        ]
        if snapshot.text.isEmpty {
            lines.append("On-device OCR found no text.")
        } else {
            lines.append("On-device OCR text (top to bottom; may contain recognition errors):\n\(snapshot.text)")
        }
        return lines.joined(separator: "\n")
    }

    /// Removes a leading screen block. Returns the remaining text and the app it named, if any.
    static func strip(_ text: String) -> (text: String, sharedApp: String?)? {
        guard text.hasPrefix(open), let end = text.range(of: close) else { return nil }
        let header = text[..<(text.range(of: ">")?.lowerBound ?? text.startIndex)]
        var app: String?
        if let start = header.range(of: "app=\"") {
            let rest = header[start.upperBound...]
            if let quote = rest.firstIndex(of: "\"") { app = attributeUnescaped(String(rest[..<quote])) }
        }
        if app == "unknown" { app = nil }
        return (String(text[end.upperBound...]).trimmed, app)
    }

    private static func truncated(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n[…truncated]"
    }

    private static func attributeEscaped(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func attributeUnescaped(_ value: String) -> String {
        value.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
    }
}
