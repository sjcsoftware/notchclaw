import Foundation
import Testing
@testable import NotchClaw

struct APISpendTests {
    private var seoul: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar
    }
    /// 2026-12-03 00:30 in Seoul, still December 2 in UTC.
    private let now = Date(timeIntervalSince1970: 1_796_225_400)

    private func usage(_ rows: [(String, String, Double)], missing: [String: Int] = [:]) -> JSON {
        ["aggregates": [
            "modelDaily": .array(rows.map { ["date": .string($0.0), "provider": .string($0.1), "model": "m", "cost": .double($0.2)] }),
            "byProvider": .array(missing.map { ["provider": .string($0.key), "totals": ["missingCostEntries": .int(Int64($0.value))]] }),
        ]]
    }

    private let claudeKeyCodexLogin: JSON = ["providers": [
        ["provider": "anthropic", "profiles": [], "apiKey": ["source": "env"]],
        ["provider": "openai", "profiles": [["profileId": "openai:me", "type": "oauth"]]],
    ]]

    @Test func testPeriodsFollowTheLocalCalendar() throws {
        let spend = try #require(APISpend.parse(usage: usage([
            ("2026-12-03", "anthropic", 1), ("2026-12-01", "anthropic", 2), ("2026-11-27", "anthropic", 4), ("2026-11-26", "anthropic", 8),
        ]), auth: claudeKeyCodexLogin))
        #expect(spend.total(.today, now: now, calendar: seoul) == 1)
        #expect(spend.total(.month, now: now, calendar: seoul) == 3)
        #expect(spend.total(.week, now: now, calendar: seoul) == 7)
    }

    @Test func testRequestCoversEveryPeriod() {
        let params = APISpend.requestParams(now: now, calendar: seoul)
        #expect(params["startDate"] == "2026-11-27")
        #expect(params["endDate"] == "2026-12-03")
        #expect(params["timeZone"] == "Asia/Seoul")
        #expect(params["utcOffset"] == "UTC+9:00")
        let late = now.addingTimeInterval(20 * 86400)
        #expect(APISpend.requestParams(now: late, calendar: seoul)["startDate"] == "2026-12-01")
    }

    @Test func testSubscriptionLoginsAreNotMoney() throws {
        let rows = usage([("2026-12-03", "anthropic", 1.5), ("2026-12-03", "openai", 99), ("2026-12-03", "claude-cli", 50)],
                         missing: ["openai": 3])
        let spend = try #require(APISpend.parse(usage: rows, auth: claudeKeyCodexLogin))
        #expect(spend.providers == ["anthropic"])
        #expect(spend.total(.today, now: now, calendar: seoul) == 1.5)
        #expect(!spend.isIncomplete)

        // Only logins: nothing to show.
        #expect(APISpend.parse(usage: rows, auth: ["providers": [["provider": "anthropic", "profiles": [["type": "token"]]]]]) == nil)
        // A login and a key: the login is used, unless the gateway says the key goes first.
        let both: JSON = ["provider": "anthropic", "profiles": [["profileId": "k", "type": "api_key"], ["profileId": "o", "type": "oauth"]]]
        #expect(APISpend.parse(usage: rows, auth: ["providers": [both]]) == nil)
        guard case .object(var ordered) = both else { return }
        ordered["effectiveProfileOrder"] = ["k", "o"]
        #expect(APISpend.parse(usage: rows, auth: ["providers": [.object(ordered)]])?.providers == ["anthropic"])
    }

    @Test func testUnknownBillingFallsBackToProviderNames() {
        let rows = usage([("2026-12-03", "Anthropic", 1), ("2026-12-03", "openai-codex", 9), ("2026-12-03", "ollama", 0)])
        #expect(APISpend.parse(usage: rows, auth: nil)?.providers == ["anthropic"])
        #expect(APISpend.parse(usage: ["ok": true], auth: nil) == nil)
        let openai = usage([("2026-12-03", "openai", 9)])
        #expect(APISpend.parse(usage: openai, auth: nil)?.providers == ["openai"])
        #expect(APISpend.parse(usage: openai, auth: nil, hasCodexLogin: true) == nil)
    }

    @Test func testMissingPricesAndBreakdown() throws {
        let rows = usage([("2026-12-03", "xai", 1), ("2026-12-03", "anthropic", 2), ("2026-12-02", "anthropic", 3)], missing: ["xai": 1])
        let spend = try #require(APISpend.parse(usage: rows, auth: nil))
        #expect(spend.isIncomplete)
        let breakdown = spend.byProvider(.month, now: now, calendar: seoul)
        #expect(breakdown.map(\.provider) == ["anthropic", "xai"])
        #expect(breakdown.map(\.cost) == [5, 1])
    }

    @Test func testFormatting() {
        #expect(APISpend.format(0) == "$0.00")
        #expect(APISpend.format(0.004) == "<$0.01")
        #expect(APISpend.format(4.206) == "$4.21")
        #expect(APISpend.format(1234.5) == "$1,234" || APISpend.format(1234.5) == "$1,235")
    }
}
